# minecraft: a Fabric server for the owner and friends at mc.penchev.dev
# (docs/minecraft.md). The gateway forwards TCP 25565 to it. Every three hours
# a consistent copy of the world goes to Cloudflare R2.
{
  lib,
  pkgs,
  ...
}:
let
  # The one copy of the VM's address, which tofu/minecraft.tf reads too.
  vm = lib.importJSON ./vm.json;
  pins = import ./pins.nix { inherit (pkgs) fetchurl; };

  port = 25565;
  dataDir = "/var/lib/minecraft";
  stagingDir = "/var/backup/minecraft";
  # The R2 keys and the restic password. tofu/minecraft.tf writes them from
  # the root OpenBao at install only, so they never enter the Nix store.
  secrets = "/var/lib/secrets/minecraft";
  console = "/run/minecraft.stdin";

  jvmFlags = [
    # The heap is fixed and touched at start, so a shortage of memory shows
    # there and not during play. The JVM can need 1.6 GiB more outside it, which
    # MemoryMax permits.
    "-Xms3584M"
    "-Xmx3584M"
    "-XX:+AlwaysPreTouch"
    "-XX:MaxDirectMemorySize=512M"
    "-XX:+UseG1GC"
    # One tick. The default of 200 ms makes the game stutter.
    "-XX:MaxGCPauseMillis=50"
    "-XX:+UseCompactObjectHeaders"
    "-XX:+ExitOnOutOfMemoryError"
    # Fabric's profile for 26.4.1 sets this too. The JDK's vectorised Base64
    # decoder had a heap overflow (CVE-2026-114938).
    "-XX:-UseBASE64Intrinsics"
    "-Xlog:gc*,safepoint:file=${dataDir}/logs/gc.log:time,uptime:filecount=5,filesize=5M"
    "--enable-native-access=ALL-UNNAMED"
  ];

  # Every setting that is not here keeps the game's default.
  properties = (pkgs.formats.keyValue { }).generate "server.properties" {
    motd = "mc.penchev.dev";
    server-port = port;
    difficulty = "normal";
    max-players = 10;
    # With the default of 16, the first operator would close the spawn to all
    # other players.
    spawn-protection = 0;
    view-distance = 10;
    simulation-distance = 10;
    pause-when-empty-seconds = 60;

    online-mode = true;
    white-list = true;
    enforce-whitelist = true;
    enforce-secure-profile = true;
    hide-online-players = true;
    enable-legacy-status = false;
    accepts-transfers = false;
    # The console is the FIFO below. None of these may listen on a port.
    enable-query = false;
    enable-rcon = false;
    management-server-enabled = false;
    # Each backup writes to the console.
    broadcast-console-to-ops = false;
  };

  minecraftConsole = pkgs.writeShellApplication {
    name = "minecraft-console";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      # Without this check, root would make a plain file at the path while the
      # server is off.
      if [ ! -p ${console} ]; then
        echo "The server is off, so it has no console." >&2
        exit 1
      fi
      # The open of a FIFO that nobody reads does not return.
      # shellcheck disable=SC2016
      timeout 10 ${pkgs.runtimeShell} -c 'printf "%s\n" "$1" > ${console}' sh "$*"
    '';
  };

  stage = pkgs.writeShellApplication {
    name = "minecraft-stage";
    runtimeInputs = [
      minecraftConsole
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnused
      pkgs.jq
      pkgs.rsync
      pkgs.systemd
    ];
    runtimeEnv = {
      DATA_DIR = dataDir;
      STAGING_DIR = stagingDir;
    };
    text = builtins.readFile ./stage.sh;
  };

  # No MemoryDenyWriteExecute, because the JIT compiler needs such memory.
  sandbox = {
    AmbientCapabilities = "";
    CapabilityBoundingSet = "";
    LockPersonality = true;
    NoNewPrivileges = true;
    PrivateDevices = true;
    PrivateTmp = true;
    ProtectClock = true;
    ProtectControlGroups = true;
    ProtectHome = true;
    ProtectHostname = true;
    ProtectKernelLogs = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    ProtectProc = "invisible";
    ProtectSystem = "strict";
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = [ "@system-service" ];
    UMask = "0077";
  };

  # The game's tick has priority over the backup.
  background = {
    CPUWeight = 20;
    IOWeight = 20;
    OOMScoreAdjust = 1000;
  };
  resticUnit = {
    environment.GOMEMLIMIT = "384MiB";
    serviceConfig = background // {
      MemoryMax = "512M";
    };
  };
in
{
  networking.hostName = "minecraft";
  servacho.network = {
    inherit (vm) address gateway;
    prefixLength = vm.prefix_length;
    match.Type = "ether";
  };

  # The root plane, which deploys the VM, and the administrators' networks.
  servacho.ssh.sources = [ "192.168.5.15" ] ++ import ../../admin-sources.nix;

  # Every destination the host needs is public: its resolvers, the NixOS NTP
  # pool (Dmz -> Gateway allows no NTP), Mojang's session servers and R2.
  # Traffic inside VLAN 4 does not pass the gateway, so this filter alone
  # keeps the host off its neighbours.
  servacho.egress.enable = true;

  networking.firewall.allowedTCPPorts = [ port ];
  # The server starts a thread and a request to Mojang for each login before
  # it reads the allow list. The limits are per address: with a limit for all
  # addresses together, one attacker could keep the players out.
  networking.nftables.tables.minecraft = {
    family = "inet";
    content = ''
      set open4 { type ipv4_addr; flags dynamic; size 65535; }
      set new4 { type ipv4_addr; flags dynamic, timeout; timeout 5m; size 65535; }

      chain input {
        type filter hook input priority filter - 1; policy accept;
        # The limits match IPv4 only. The gateway forwards no IPv6, so only a
        # neighbour in VLAN 4 can use it.
        tcp dport ${toString port} meta nfproto ipv6 drop
        tcp dport ${toString port} ct state new jump limits
      }

      chain limits {
        add @open4 { ip saddr ct count over 10 } counter drop
        update @new4 { ip saddr limit rate over 30/minute burst 30 packets } counter drop
      }
    '';
  };

  zramSwap = {
    enable = true;
    memoryPercent = 25;
  };

  users.users.minecraft = {
    isSystemUser = true;
    group = "minecraft";
    home = dataDir;
  };
  users.groups.minecraft = { };

  systemd.sockets.minecraft = {
    bindsTo = [ "minecraft.service" ];
    socketConfig = {
      ListenFIFO = console;
      SocketMode = "0600";
      SocketUser = "minecraft";
      SocketGroup = "minecraft";
      RemoveOnStop = true;
      FlushPending = true;
    };
  };

  systemd.services.minecraft = {
    description = "Minecraft server";
    wantedBy = [ "multi-user.target" ];
    # Not requires: the socket stops with the server, and with requires that stop
    # cancels the restart after a crash.
    wants = [
      "minecraft.socket"
      "network-online.target"
    ];
    after = [
      "minecraft.socket"
      "network-online.target"
    ];

    # A deploy restarts this unit in one step. With a stop and a start, it could
    # stop the socket first, and ExecStop has no console then.
    stopIfChanged = false;

    # Copies, because the server writes to server.properties.
    preStart = ''
      mkdir -p logs
      install -m 0600 ${properties} server.properties
      echo 'eula=true' > eula.txt
    '';

    serviceConfig = sandbox // {
      ExecStart = lib.escapeShellArgs (
        [ (lib.getExe' pkgs.jdk25_headless "java") ]
        ++ jvmFlags
        ++ [
          "-Dfabric.gameJarPath=${pins.server}"
          "-Dfabric.modsFolder=${pkgs.linkFarm "minecraft-mods" pins.mods}"
          "-DbundlerRepoDir=/var/cache/minecraft"
          "-cp"
          (lib.concatStringsSep ":" pins.loader)
          "net.fabricmc.loader.impl.launch.knot.KnotServer"
          "nogui"
        ]
      );
      # "stop" saves the world. systemd sends SIGTERM when ExecStop returns, so
      # it waits for the server to end.
      ExecStop = pkgs.writeShellScript "minecraft-stop" ''
        [ -n "''${MAINPID:-}" ] || exit 0
        ${lib.getExe minecraftConsole} stop || exit 0
        ${pkgs.coreutils}/bin/tail --pid="$MAINPID" -f /dev/null
      '';
      TimeoutStopSec = 180;
      Restart = "always";
      RestartSec = 10;
      # The JVM's exit code after a SIGTERM.
      SuccessExitStatus = [ 143 ];

      User = "minecraft";
      Group = "minecraft";
      StateDirectory = "minecraft";
      StateDirectoryMode = "0700";
      CacheDirectory = "minecraft";
      WorkingDirectory = dataDir;
      StandardInput = "socket";
      StandardOutput = "journal";
      StandardError = "journal";
      # At the limit, the kernel stops the server and systemd starts it again.
      # With swap it would first move the heap there. The JVM reads its whole
      # heap in a collection, so that would stop the game.
      MemoryMax = "5300M";
      MemorySwapMax = 0;
      # If the VM has no memory left, a background job ends, not the game.
      OOMScoreAdjust = -500;

      InaccessiblePaths = [
        "-/var/lib/secrets"
        "-/var/backup"
      ];
      PrivateUsers = true;
      RestrictAddressFamilies = [
        "AF_UNIX"
        "AF_INET"
        "AF_INET6"
      ];
    };
  };

  systemd.tmpfiles.rules = [
    # The game never deletes its old logs, which hold the players' addresses.
    "e ${dataDir}/logs - - - 30d"
    "d ${stagingDir} 0700 minecraft minecraft"
  ];

  systemd.services.minecraft-stage = {
    description = "Consistent copy of the Minecraft world";
    # A start or a stop of the server that is in progress ends first.
    after = [ "minecraft.service" ];
    # A restart by a deploy would cancel the restic run that waits for it.
    restartIfChanged = false;
    # The home directory belongs to the game, and rsync and jq run commands from
    # the files .popt and .jq in it.
    environment.HOME = "/var/empty";
    serviceConfig =
      background
      // sandbox
      // {
        Type = "oneshot";
        # Not root: the game can put a link to a secret in place of its files.
        User = "minecraft";
        Group = "minecraft";
        SupplementaryGroups = [ "systemd-journal" ];
        ReadWritePaths = [
          stagingDir
          "-${console}"
        ];
        InaccessiblePaths = [ "-/var/lib/secrets" ];
        RestrictAddressFamilies = [ "AF_UNIX" ];
        ExecStart = lib.getExe stage;
        # It also runs after a failure or a timeout, so saving never stays off.
        ExecStopPost = "-${lib.getExe minecraftConsole} save-on";
        TimeoutStartSec = "15min";
      };
  };

  services.restic.backups.minecraft = {
    repository = "s3:https://f31a5f45e3acc00ea97cbb7a2d52368a.eu.r2.cloudflarestorage.com/penchev-minecraft-backup";
    extraOptions = [ "s3.region=auto" ];
    passwordFile = "${secrets}/restic-password";
    # AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY, for R2.
    environmentFile = "${secrets}/restic-env";
    # The repository exists. With init, a wrong repository address would
    # make a new, empty repository instead of a failed backup.
    initialize = false;
    paths = [ stagingDir ];
    # A prune that loses power leaves its lock in R2, and each later backup
    # would fail. This removes only the locks of processes that ended.
    backupPrepareCommand = "/run/current-system/sw/bin/restic-minecraft unlock";
    timerConfig = {
      OnCalendar = "00/3:20";
      RandomizedDelaySec = "10m";
      Persistent = true;
    };
    # Rules by age, not by count. After a reinstall, the snapshots of an empty
    # world are the newest ones, and rules by count would let them push the
    # good ones out.
    pruneOpts = [
      "--keep-within 14d"
      "--keep-within-daily 90d"
      "--keep-within-monthly 2y"
    ];
  };
  # If the copy fails, restic does not run, so a snapshot never holds an older
  # copy under a new date.
  systemd.services.restic-backups-minecraft = lib.recursiveUpdate resticUnit {
    requires = [ "minecraft-stage.service" ];
    after = [ "minecraft-stage.service" ];
  };

  # Reads a thirteenth of the repository each week, so all of it in a quarter.
  systemd.services.minecraft-backup-check = lib.recursiveUpdate resticUnit {
    description = "Check of the Minecraft backup repository";
    startAt = "Mon 05:00";
    after = [ "restic-backups-minecraft.service" ];
    path = [ "/run/current-system/sw" ];
    script = ''
      restic-minecraft check --read-data-subset=$((10#$(date +%V) % 13 + 1))/13
    '';
    serviceConfig.Type = "oneshot";
  };

  environment.systemPackages = [ minecraftConsole ];

  users.users.root.openssh.authorizedKeys.keyFiles = [
    ../servacho-managment-plane/deploy-key.pub
    ../../keys/servacho.pub
  ];

  system.stateVersion = "26.05";
}
