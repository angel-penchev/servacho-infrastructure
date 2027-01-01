"""Runs nixos/hosts/vaultwarden/database.sh with small databases and programs that only name their migrations."""

import os
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import time
import unittest

SCRIPT = Path(__file__).parents[2] / "nixos/hosts/vaultwarden/database.sh"
MIGRATIONS = {"1": ["2026-05-05-120000"], "2": ["2026-05-05-120000", "2026-12-08-120000"]}


class Database(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.data, self.copies = self.tmp / "data", self.tmp / "copies"
        self.data.mkdir()
        self.copies.mkdir()
        for version, names in MIGRATIONS.items():
            program = self.tmp / version / "bin" / "vaultwarden"
            program.parent.mkdir(parents=True)
            program.write_bytes(b"\0".join(n.encode() for n in names))

    def sql(self, query, path=None):
        database = sqlite3.connect(path or self.data / "db.sqlite3")
        with database:
            rows = database.execute(query).fetchall()
        database.close()
        return rows

    def guard(self, version):
        env = os.environ | {"DATA_DIR": str(self.data), "COPIES_DIR": str(self.copies),
                            "PROGRAM": str(self.tmp / version / "bin" / "vaultwarden")}
        return subprocess.run(["bash", str(SCRIPT)], env=env, text=True, capture_output=True).returncode

    def start(self, version, item=None):
        """The guard, then what Vaultwarden does: migrate, and save an item."""
        result = self.guard(version)
        if result == 0:
            self.sql("CREATE TABLE IF NOT EXISTS __diesel_schema_migrations (version TEXT PRIMARY KEY)")
            self.sql("CREATE TABLE IF NOT EXISTS items (name TEXT)")
            for name in MIGRATIONS[version]:
                self.sql(f"INSERT OR IGNORE INTO __diesel_schema_migrations VALUES ('{name.replace('-', '')}')")
            if item:
                self.sql(f"INSERT INTO items VALUES ('{item}')")
        return result

    def items(self, path=None):
        return [name for name, in self.sql("SELECT name FROM items ORDER BY rowid", path)]

    def test_an_update_and_a_restart_keep_the_data(self):
        for version in ("1", "1", "2", "2"):
            self.assertEqual(self.start(version, version), 0)
        self.assertEqual(self.items(), ["1", "1", "2", "2"])
        self.assertEqual(self.items(self.copies / "1.sqlite3"), ["1", "1"])

    def test_the_older_version_gets_its_own_database_back(self):
        self.start("1", "old")
        self.start("2", "new")
        self.assertEqual(self.start("1"), 0)
        self.assertEqual(self.items(), ["old"])
        self.assertEqual(self.items(self.copies / "2.sqlite3"), ["old", "new"])
        self.assertEqual(self.start("1", "later"), 0)
        self.assertEqual(self.start("2"), 0)
        self.assertEqual(self.items(), ["old", "later"])

    def test_a_first_start_with_an_older_database(self):
        self.start("1", "old")
        (self.copies / "last").unlink()
        self.assertEqual(self.start("2"), 0)
        self.assertEqual(self.items(self.copies / "unknown.sqlite3"), ["old"])

    def test_an_old_copy_needs_a_person(self):
        self.start("1", "old")
        self.start("2", "new")
        two_days_ago = time.time() - 2 * 86400
        os.utime(self.copies / "1.sqlite3", (two_days_ago, two_days_ago))
        for _ in range(2):
            self.assertNotEqual(self.start("1"), 0)
            self.assertEqual(self.items(), ["old", "new"])
        self.assertEqual(self.start("2"), 0)
        self.assertEqual(self.items(), ["old", "new"])

    def test_no_copy_needs_a_person(self):
        self.start("2", "new")
        self.assertNotEqual(self.start("1"), 0)
        self.assertEqual(self.items(), ["new"])

    def test_a_missing_or_damaged_database_is_refused(self):
        self.start("1", "old")
        (self.data / "db.sqlite3").rename(self.tmp / "gone")
        self.assertNotEqual(self.guard("1"), 0)
        self.assertNotEqual(self.guard("2"), 0)
        (self.data / "db.sqlite3").write_bytes(b"no database" * 1000)
        self.assertNotEqual(self.guard("1"), 0)
        self.assertNotEqual(self.guard("2"), 0)

    def test_changes_in_the_write_ahead_log_are_kept(self):
        self.start("1", "old")
        database = sqlite3.connect(self.data / "db.sqlite3")
        self.addCleanup(database.close)
        database.execute("PRAGMA journal_mode = WAL")
        database.execute("INSERT INTO items VALUES ('log')")
        database.commit()
        self.assertEqual(self.guard("2"), 0)
        self.assertEqual(self.items(self.copies / "1.sqlite3"), ["old", "log"])


if __name__ == "__main__":
    unittest.main()
