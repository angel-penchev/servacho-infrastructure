# vaultwarden: the owner's password vault, Vaultwarden behind nginx for
# bitwarden.penchev.dev (docs/vaultwarden.md).
#
# The ingress VM passes 443 through by SNI and 80 by Host, each with a PROXY
# v2 header. nginx ends TLS here and sends the requests to Vaultwarden on
# loopback. A nightly restic run copies a consistent backup to Cloudflare R2.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # The one copy of the VM's address, which tofu/vaultwarden.tf reads too.
  vm = lib.importJSON ./vm.json;
  # The only source of TCP 80 and 443, and of the PROXY header nginx trusts.
  # That holds while no other VM on VLAN 4 is compromised: with the Proxmox
  # firewall off, root on such a VM can take this address by ARP spoofing
  # (docs/vaultwarden.md, Known gaps).
  ingress = (lib.importJSON ../ingress/vm.json).address;
  # The root plane, which deploys the VM, and the administrators' networks.
  sshSources = [ "192.168.5.15" ] ++ import ../../admin-sources.nix;

  domain = "bitwarden.penchev.dev";
  dataDir = "/var/lib/vaultwarden";
  # The R2 keys and the restic password. tofu/vaultwarden.tf writes them from
  # the root OpenBao at install only, so they never enter the Nix store.
  secrets = "/var/lib/secrets/vaultwarden";
  # Outside /var/lib/vaultwarden, as the module requires. It holds an sqlite
  # .backup of the database and a copy of every other file in the data
  # directory, so restic never reads the live database or its WAL.
  backupDir = "/var/backup/vaultwarden";
  # Copies of the database from before each new version (database.sh).
  copiesDir = "/var/lib/vaultwarden-copies";
  # Where lego keeps the ACME account. A CAA accounturi record can pin this
  # account, so a restore must bring it back, or no certificate is issued.
  acmeAccounts = "/var/lib/acme/.lego/accounts";
in
{
  networking.hostName = "vaultwarden";
  servacho.network = {
    inherit (vm) address gateway;
    prefixLength = vm.prefix_length;
    match.Type = "ether";
  };

  servacho.ssh.sources = sshSources;

  # Every destination the host needs is public: its resolvers, the NixOS NTP
  # pool (Dmz -> Gateway allows no NTP), Let's Encrypt and R2. Traffic inside
  # VLAN 4 does not pass the gateway, so this filter alone keeps the host off
  # its neighbours.
  servacho.egress.enable = true;

  networking.firewall.extraInputRules = ''
    ip saddr ${ingress} tcp dport { 80, 443 } accept
  '';

  services.vaultwarden = {
    enable = true;
    # Gives DOMAIN, Vaultwarden on 127.0.0.1:8222 with WebSockets, and the
    # nginx virtual host.
    inherit domain backupDir;
    configureNginx = true;
    config.SIGNUPS_ALLOWED = false;
  };
  # Values in config.json, which the admin page writes, take priority over
  # the settings above. Only a restore can bring one here, for example from
  # the droplet, with sign-ups or an admin token on. Vaultwarden does not
  # start until the file is examined and deleted (docs/vaultwarden.md).
  systemd.services.vaultwarden.serviceConfig.ExecStartPre = [
    "${pkgs.writeShellScript "vaultwarden-refuse-config-json" ''
      if [ -e ${dataDir}/config.json ]; then
        echo "${dataDir}/config.json overrides the NixOS settings. Examine it, then delete it." >&2
        exit 1
      fi
    ''}"
    "${pkgs.runtimeShell} ${./database.sh}"
  ];
  systemd.services.vaultwarden.path = [ pkgs.sqlite ];
  systemd.services.vaultwarden.environment = {
    DATA_DIR = dataDir;
    COPIES_DIR = copiesDir;
    PROGRAM = config.systemd.services.vaultwarden.serviceConfig.ExecStart;
  };
  systemd.services.vaultwarden.serviceConfig.StateDirectory = lib.mkForce [
    (baseNameOf dataDir)
    (baseNameOf copiesDir)
  ];

  services.nginx = {
    recommendedTlsSettings = true;
    # Sends X-Real-IP from $remote_addr, which real_ip below sets to the
    # visitor's address. Vaultwarden reads X-Real-IP by default.
    recommendedProxySettings = true;
    recommendedOptimisation = true;

    # proxy_protocol goes in extraParameters, not proxyProtocol: with every
    # listener on proxyProtocol, the module's enableACME assertion finds no
    # HTTP listener for the challenges. IPv4 only, as the firewall admits only
    # the ingress VM.
    defaultListen = [
      {
        addr = "0.0.0.0";
        port = 80;
        ssl = false;
        extraParameters = [ "proxy_protocol" ];
      }
      {
        addr = "0.0.0.0";
        port = 443;
        ssl = true;
        extraParameters = [ "proxy_protocol" ];
      }
    ];
    commonHttpConfig = ''
      set_real_ip_from ${ingress};
      real_ip_header proxy_protocol;
    '';

    virtualHosts.${domain} = {
      enableACME = true;
      # Bitwarden clients upload attachments of up to 500 MB, and the
      # encryption adds to that. Vaultwarden's proxy examples use 525M.
      extraConfig = ''
        client_max_body_size 525M;
      '';
      # The admin page stays closed to the internet, even with an admin token
      # in a config.json.
      locations."/admin".return = "404";
    };

    # A name this host does not serve gets 421, so that a browser retries on
    # a new connection (docs/ingress.md, "A tenant's certificates").
    virtualHosts."_" = {
      default = true;
      rejectSSL = true;
      locations."/".return = "421";
    };
  };

  security.acme.acceptTerms = true;
  # Exit 10 means that an order failed and lego has no certificate to renew.
  # The certificate in use stays, self-signed or real. That is the normal result
  # on a new VM until its ACME account is restored, and it must not fail a
  # deploy. .github/workflows/certificates.yaml sees a certificate that gets old.
  #
  # A failed renewal exits 11. With the module's restart, the unit would then
  # never count as failed. The daily timer tries again.
  systemd.services."acme-order-renew-${domain}".serviceConfig = {
    SuccessExitStatus = [ 10 ];
    Restart = lib.mkForce "no";
  };

  # The module's script ignores an error of sqlite. restic would then store the
  # older copy under a new date, or an empty database. So the older copy goes
  # aside, and comes back if the new one is not good.
  systemd.services.backup-vaultwarden.serviceConfig = {
    ExecStartPre = pkgs.writeShellScript "vaultwarden-before-backup" ''
      cd ${backupDir}
      rm -f db.sqlite3-journal
      # With an older copy aside, db.sqlite3 is from a run that did not end.
      if [ -e db.sqlite3.old ]; then
        rm -f db.sqlite3
      elif [ -e db.sqlite3 ]; then
        mv db.sqlite3 db.sqlite3.old
      fi
    '';
    ExecStartPost = pkgs.writeShellScript "vaultwarden-check-backup" ''
      cd ${backupDir}
      # A new VM has no database yet, and no note of the last version.
      if [ ! -e ${dataDir}/db.sqlite3 ] && [ ! -e db.sqlite3.old ] && [ ! -e ${copiesDir}/last ]; then
        exit 0
      fi
      if [ -s ${dataDir}/db.sqlite3 ] && [ -s db.sqlite3 ] &&
        [ "$(sqlite3 db.sqlite3 'PRAGMA quick_check')" = ok ] &&
        sqlite3 db.sqlite3 'SELECT count(*) FROM ciphers' >/dev/null; then
        rm -f db.sqlite3.old
        exit 0
      fi
      echo "The copy of the database is not good." >&2
      rm -f db.sqlite3-journal
      [ ! -e db.sqlite3.old ] || mv -f db.sqlite3.old db.sqlite3
      exit 1
    '';
  };

  services.restic.backups.vaultwarden = {
    repository = "s3:https://f31a5f45e3acc00ea97cbb7a2d52368a.eu.r2.cloudflarestorage.com/penchev-vaultwarden-backup";
    extraOptions = [ "s3.region=auto" ];
    passwordFile = "${secrets}/restic-password";
    # AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY, for R2.
    environmentFile = "${secrets}/restic-env";
    # The repository exists. With init, a wrong repository address would
    # make a new, empty repository instead of a failed backup.
    initialize = false;
    paths = [
      backupDir
      acmeAccounts
    ];
    # A prune that loses power leaves its lock in R2, and each later backup
    # would fail. This removes only the locks of processes that ended.
    backupPrepareCommand = "/run/current-system/sw/bin/restic-vaultwarden unlock";
    # Vaultwarden fetches the icons again, and tmp holds only uploads in
    # progress.
    exclude = [
      "${backupDir}/icon_cache"
      "${backupDir}/tmp"
    ];
    timerConfig = {
      # Before the night's updates (docs/nixos-updates.md).
      OnCalendar = "20:00";
      RandomizedDelaySec = "30m";
      Persistent = true;
    };
    # Every snapshot of the last 90 days, then the newest of each month.
    # After a reinstall, the new VM's snapshots of an empty vault are the
    # newest of their week and month. The 90 days give time to see that
    # before prune removes the last good snapshots.
    pruneOpts = [
      "--keep-within 90d"
      "--keep-monthly 24"
    ];
    checkOpts = [ "--read-data-subset=10%" ];
  };
  # Each run takes a fresh sqlite .backup first. If that copy fails, restic
  # does not run, so a snapshot never holds an older copy under a new date.
  systemd.services.restic-backups-vaultwarden = {
    requires = [ "backup-vaultwarden.service" ];
    after = [ "backup-vaultwarden.service" ];
  };

  # For the restore and its check (docs/vaultwarden.md).
  environment.systemPackages = [ pkgs.sqlite ];

  users.users.root.openssh.authorizedKeys.keyFiles = [
    ../servacho-managment-plane/deploy-key.pub
    ../../keys/servacho.pub
  ];

  system.stateVersion = "26.05";
}
