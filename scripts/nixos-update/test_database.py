"""Runs nixos/hosts/vaultwarden/database.sh with small databases and programs that only name their migrations."""

import os
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import time
import unittest

SCRIPT = Path(__file__).parents[2] / "nixos/hosts/vaultwarden/database.sh"
FIRST = ["2024-03-13_first", "2026-05-05-120000_second"]
MIGRATIONS = {"1": FIRST, "1-rebuilt": FIRST, "2": [*FIRST, "2026-12-08-120000_third"],
              "backdated": [*FIRST, "2026-03-29-120000_third"], "2027-typo": [*FIRST, "2027-01-05_170000_third"]}


class Database(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.data, self.copies = self.tmp / "data", self.tmp / "copies"
        self.data.mkdir()
        self.copies.mkdir()
        self.db = self.data / "db.sqlite3"
        for version, names in MIGRATIONS.items():
            program = self.tmp / version / "bin" / "vaultwarden"
            program.parent.mkdir(parents=True)
            program.write_bytes(b"\xff\0text 12" + b"up.sql".join(n.encode() for n in names) + b"\0")

    def sql(self, query, path=None):
        database = sqlite3.connect(path or self.db)
        with database:
            rows = database.execute(query).fetchall()
        database.close()
        return rows

    def guard(self, version, *args, **env):
        env = os.environ | {"DATA_DIR": str(self.data), "COPIES_DIR": str(self.copies),
                            "PROGRAM": str(self.tmp / version / "bin" / "vaultwarden")} | env
        return subprocess.run(["bash", str(SCRIPT), *args], env=env, text=True, capture_output=True).returncode

    def start(self, version, item=None):
        """The guard, then what Vaultwarden does: migrate, and save an item."""
        result = self.guard(version)
        if result == 0:
            self.sql("CREATE TABLE IF NOT EXISTS __diesel_schema_migrations (version TEXT PRIMARY KEY)")
            self.sql("CREATE TABLE IF NOT EXISTS items (name TEXT)")
            self.sql("CREATE TABLE IF NOT EXISTS ciphers (uuid TEXT)")
            for name in MIGRATIONS[version]:
                name = name.split("_")[0].replace("-", "")
                self.sql(f"INSERT OR IGNORE INTO __diesel_schema_migrations VALUES ('{name}')")
            if item:
                self.sql(f"INSERT INTO items VALUES ('{item}')")
        return result

    def items(self, path=None):
        return [name for name, in self.sql("SELECT name FROM items ORDER BY rowid", path)]

    def copied(self):
        return [self.items(path) for path in sorted(self.copies.glob("*.sqlite3"))]

    def test_each_new_version_gets_a_copy_and_a_restart_gets_none(self):
        for version in ("1", "1", "1-rebuilt", "2", "2"):
            self.assertEqual(self.start(version, version), 0)
        self.assertEqual(self.items(), ["1", "1", "1-rebuilt", "2", "2"])
        self.assertEqual(self.copied(), [["1"], ["1", "1"], ["1", "1", "1-rebuilt"]])

    def test_an_older_version_does_not_start_and_changes_nothing(self):
        self.start("1", "old")
        self.start("2", "new")
        before = {p: p.read_bytes() for p in self.tmp.rglob("*") if p.is_file()}
        for _ in range(3):
            self.assertNotEqual(self.guard("1"), 0)
        self.assertEqual(before, {p: p.read_bytes() for p in self.tmp.rglob("*") if p.is_file()})
        self.assertEqual(self.start("2", "newer"), 0)
        self.assertEqual(self.items(), ["old", "new", "newer"])

    def test_every_migration_counts(self):
        for version in ("backdated", "2027-typo"):
            with self.subTest(version=version):
                self.db.unlink(missing_ok=True)
                for path in self.copies.iterdir():
                    path.unlink()
                self.assertEqual(self.start(version, "new"), 0)
                self.assertEqual(self.start(version), 0)
                self.assertNotEqual(self.guard("1"), 0)

    def test_check_only_answers(self):
        self.start("1", "old")
        self.start("2", "new")
        files = sorted(self.tmp.rglob("*"))
        self.assertEqual(self.guard("2", "check"), 0)
        self.assertNotEqual(self.guard("1", "check"), 0)
        self.assertEqual(files, sorted(self.tmp.rglob("*")))

    def test_a_copy_put_back_by_hand(self):
        self.start("1", "old")
        self.start("2", "new")
        self.db.rename(self.tmp / "newer")
        copy = sorted(self.copies.glob("*.sqlite3"))[-1]
        self.db.write_bytes(copy.read_bytes())
        self.assertEqual(self.start("1", "later"), 0)
        self.assertEqual(self.start("2"), 0)
        self.assertEqual(self.items(), ["old", "later"])
        self.assertEqual(self.items(self.tmp / "newer"), ["old", "new"])

    def test_a_missing_or_damaged_database_is_refused(self):
        self.assertEqual(self.guard("1"), 0)
        self.assertEqual(self.guard("1"), 0)
        self.start("1", "old")
        self.assertEqual(self.start("1"), 0)
        good = self.db.read_bytes()
        for content in (None, b"", b"no database" * 1000):
            self.db.unlink(missing_ok=True)
            if content is not None:
                self.db.write_bytes(content)
            for version in ("1", "2"):
                with self.subTest(content=content and content[:5], version=version):
                    self.assertNotEqual(self.guard(version), 0)
        self.db.write_bytes(good)
        self.sql("DROP TABLE ciphers")
        self.assertNotEqual(self.guard("1"), 0)
        self.assertNotEqual(self.guard("1", "check"), 0)
        self.db.write_bytes(good)
        page, = self.sql("SELECT rootpage FROM sqlite_schema WHERE name = 'ciphers'")[0]
        size, = self.sql("PRAGMA page_size")[0]
        self.db.write_bytes(good[:(page - 1) * size] + b"\x55" * size + good[page * size:])
        self.assertNotEqual(self.guard("1"), 0)
        self.assertNotEqual(self.guard("1", "check"), 0)
        self.db.write_bytes(good)
        self.assertEqual(self.guard("2"), 0)

    def test_a_copy_that_fails_stops_the_start(self):
        self.start("1", "old")
        fake = self.tmp / "fake"
        fake.mkdir()
        (fake / "mv").write_text("#!/bin/sh\nexit 1\n")
        (fake / "mv").chmod(0o755)
        self.assertNotEqual(self.guard("2", PATH=f"{fake}:{os.environ['PATH']}"), 0)
        self.assertEqual(self.guard("2"), 0)
        self.assertEqual(self.items(), ["old"])

    def test_changes_in_the_write_ahead_log_are_kept(self):
        self.start("1", "old")
        database = sqlite3.connect(self.db)
        self.addCleanup(database.close)
        database.execute("PRAGMA journal_mode = WAL")
        database.execute("INSERT INTO items VALUES ('log')")
        database.commit()
        self.assertEqual(self.guard("2"), 0)
        self.assertEqual(self.copied()[-1], ["old", "log"])

    def test_old_copies_go(self):
        self.start("1", "old")
        self.start("2", "new")
        for name, days in (("a.sqlite3", 31), ("b.sqlite3.new", 31), ("c.sqlite3", 29)):
            (self.copies / name).write_text("x")
            os.utime(self.copies / name, (time.time() - days * 86400,) * 2)
        self.assertEqual(self.guard("2"), 0)
        self.assertEqual({p.name for p in self.copies.glob("?.*")}, {"c.sqlite3"})


if __name__ == "__main__":
    unittest.main()
