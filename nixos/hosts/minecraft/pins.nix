# Every file the game server runs except the JDK, each pinned by hash. The
# game, the loader and the mods must fit each other, so change them together
# (docs/minecraft.md, "Updating").
{ fetchurl }:
let
  maven =
    path: hash:
    fetchurl {
      url = "https://maven.fabricmc.net/${path}";
      inherit hash;
    };
  mod =
    path: sha512:
    fetchurl {
      url = "https://cdn.modrinth.com/data/${path}";
      inherit sha512;
    };
in
{
  # Minecraft 26.4.1, from Mojang's version manifest.
  server = fetchurl {
    url = "https://piston-data.mojang.com/v1/objects/20079a472e74225dc17f924ae69eb7710b372f58/server.jar";
    hash = "sha256-yp/2obJ+YD1KuzZg6wCIQBlnVHH4z+maT0ZZ0sef+pY=";
  };

  # The class path that https://meta.fabricmc.net/v2/versions/loader/26.4.1/0.20.1/server/json
  # lists, without the intermediary mappings, which this version does not use.
  # Fabric's own server launcher downloads these files at its first start.
  loader = [
    (maven "net/fabricmc/fabric-loader/0.20.1/fabric-loader-0.20.1.jar" "sha256-0MWgguB0EKr/neerGWqmtCNgAocPm6OtXBJg/M5REK0=")
    (maven "net/fabricmc/sponge-mixin/0.17.5+mixin.0.8.7/sponge-mixin-0.17.5+mixin.0.8.7.jar" "sha256-A/AGUCO/wwRdcb+5mHJFHZrVoIAKWg2sNKuMfVwTT10=")
    (maven "org/ow2/asm/asm/9.10.1/asm-9.10.1.jar" "sha256-7YJdEKsTmcjAy2aeaIzwyMgmKbTIOZtYNSto6SyhD8s=")
    (maven "org/ow2/asm/asm-analysis/9.10.1/asm-analysis-9.10.1.jar" "sha256-3t51ohMGtll07Nj4cRT/aXDwn7eUFXpMoJqyXIiMK/w=")
    (maven "org/ow2/asm/asm-commons/9.10.1/asm-commons-9.10.1.jar" "sha256-bQq++3y/ly6hbts37BSDU3JQUGOkX5dqt+qIntlJeJU=")
    (maven "org/ow2/asm/asm-tree/9.10.1/asm-tree-9.10.1.jar" "sha256-PfsNW2oQbNQLWyUOOZNfvy+Sf0R3VGpTaaOsYJzwUGs=")
    (maven "org/ow2/asm/asm-util/9.10.1/asm-util-9.10.1.jar" "sha256-G7mdCR+6JZfcbVEZPpu88NhEfn7Za9jwGYsYFS8JZVw=")
  ];

  mods = {
    # Only Chunky needs it.
    "fabric-api-0.170.1.jar" =
      mod "P7dR8mSH/versions/PBs6hru1/fabric-api-0.170.1%2B26.4.1.jar" "376b56e67cd1fba6d07580b5fe905e7a8ae9b624aa19ea5014cee05e077c72153f50a03b6c23dc8f3f28069c86418260149201a787eb21a7aed4c07852d0f5f4";
    "lithium-0.27.1.jar" =
      mod "gvQqBUqZ/versions/8yeb3Imo/lithium-fabric-0.27.1%2Bmc26.4.jar" "fa48f8b2626f7186eb8764dd29e946f489e0b158696e69e1626a204b0036d1d95964f50f774ab18097ed4b71ffeafd6b9d1b1fb8ca10eaa1eec10d1ca2b2599a";
    "ferrite-core-9.0.0.jar" =
      mod "uXXizFIs/versions/d5ddUdiB/ferritecore-9.0.0-fabric.jar" "d81fa97e11784c19d42f89c2f433831d007603dd7193cee45fa177e4a6a9c52b384b198586e04a0f7f63cd996fed713322578bde9a8db57e1188854ae5cbe584";
    "chunky-1.5.123.jar" =
      mod "fALzjamp/versions/bxJB76HB/Chunky-Fabric-1.5.123.jar" "adb09d4569c920da284b905524ea04b0934d46ef7f24cbe2cf8a6cf0dd9baf104d2ecbe20f1f3d1f691a9bf1fd37e92d2294b95aa9644c404296bfbd2e1ef470";
  };
}
