{
  description = "servacho's management planes: the root plane and every organisation's plane";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    runnerPkgs.url = "github:NixOS/nixpkgs/048a61b1bf7f1d58f3103da0f7f4b2da8e5c261c";
    # The Minecraft server's JDK only, from the branch nixos-26.11. An input of
    # its own, because the server faces the internet and must get a patched JDK
    # before the other hosts move.
    minecraftPkgs.url = "github:NixOS/nixpkgs/2b3e32f383b898dd2d63f0133062d3f176925674";
    # The NixOS modules and installer shared with the organisations'
    # infrastructure repositories.
    reusables = {
      url = "github:angel-penchev/infrastructure-reusables/v0.13.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      runnerPkgs,
      minecraftPkgs,
      reusables,
    }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      inherit (nixpkgs) lib;

      managementPlaneModule = { config, ... }: {
        # Report free blocks to Proxmox from 128 KiB up. Order 5 gives 32
        # pages of 4 KiB each. Few free blocks reach 2 MiB after a build.
        boot.kernelParams = [ "page_reporting.page_reporting_order=5" ];

        services.github-runners."${config.servacho.managementPlane.runner.name}" = {
          package = runnerPkgs.legacyPackages.${system}.github-runner;

          # A runner that stops between jobs leaves its registration on GitHub.
          # Without this option, GitHub refuses the next registration because the
          # name is in use, and the unit fails until someone removes the old one.
          replace = true;
        };
      };

      # An organisation's plane, installed onto an empty VM disk by
      # tofu/organisation/plane.tf: the disk layout comes with
      # proxmox-guest, so no generated hardware-configuration.nix is needed.
      mkInstalledPlane =
        host:
        lib.nixosSystem {
          inherit system;
          modules = [
            reusables.nixosModules.base
            reusables.nixosModules.management-plane
            managementPlaneModule
            reusables.nixosModules.proxmox-guest
            reusables.nixosModules.wan-dns
            host
          ];
        };

      # Two files of the management plane are not in git until someone puts
      # them there (docs/management-plane-nixos.md): the hardware description
      # nixos-generate-config wrote on the VM, and the public half of the key
      # OpenTofu deploys with. A flake only sees tracked files, so a missing
      # one is reported by name instead of as a bare "path does not exist".
      managementPlaneDir = ./hosts/servacho-managment-plane;
      managementPlaneFiles = [
        "hardware-configuration.nix"
        "deploy-key.pub"
      ];
      managementPlaneMissing = builtins.filter (
        f: !builtins.pathExists (managementPlaneDir + "/${f}")
      ) managementPlaneFiles;
      managementPlaneHardware =
        if managementPlaneMissing == [ ] then
          managementPlaneDir + "/hardware-configuration.nix"
        else
          {
            assertions = [
              {
                assertion = false;
                message = ''
                  servacho-management-plane: missing ${lib.concatStringsSep " and " managementPlaneMissing}
                  in nixos/hosts/servacho-managment-plane/. Copy them in and commit them;
                  docs/management-plane-nixos.md says where they come from.
                '';
              }
            ];
          };

      # The root plane (192.168.5.15) deploys the hosts below over SSH, so
      # each one must keep that address in servacho.ssh.sources:
      # infrastructure-reusables checks servacho.ssh.requiredSources. A new
      # host gets the check without an edit here. The check leaves out two hosts. The root plane deploys
      # itself over loopback, which no SSH source list closes. The installer
      # does not use base, so it has no servacho.ssh option.
      withDeployerCheck =
        name: host:
        if
          lib.elem name [
            "servacho-management-plane"
            "installer"
          ]
        then
          host
        else
          host.extendModules { modules = [ { servacho.ssh.requiredSources = [ "192.168.5.15" ]; } ]; };
    in
    {
      nixosConfigurations = lib.mapAttrs withDeployerCheck {
        # The root plane, switched to in place by tofu/root-plane/.
        servacho-management-plane = lib.nixosSystem {
          inherit system;
          modules = [
            reusables.nixosModules.base
            reusables.nixosModules.management-plane
            managementPlaneModule
            reusables.nixosModules.wan-dns
            ./hosts/servacho-managment-plane/configuration.nix
            managementPlaneHardware
          ];
        };

        # The organisations' planes, installed and deployed by
        # tofu/organisation/plane.tf.
        qoax-community-management-plane = mkInstalledPlane ./hosts/qoax-community-management-plane/configuration.nix;
        sugaming-management-plane = mkInstalledPlane ./hosts/sugaming-management-plane.nix;

        # The operating systems class's machine, installed and deployed by
        # tofu/os_tues.tf (docs/os-tues.md).
        os-tues = lib.nixosSystem {
          inherit system;
          modules = [
            reusables.nixosModules.base
            reusables.nixosModules.proxmox-guest
            ./hosts/os-tues/configuration.nix
          ];
        };

        # The VM that routes 80 and 443 to the tenants by name, installed and
        # deployed by tofu/ingress.tf (docs/ingress.md).
        ingress = lib.nixosSystem {
          inherit system;
          modules = [
            reusables.nixosModules.base
            reusables.nixosModules.proxmox-guest
            ./hosts/ingress/configuration.nix
          ];
        };

        # The owner's password vault, Vaultwarden for bitwarden.penchev.dev,
        # installed and deployed by tofu/vaultwarden.tf (docs/vaultwarden.md).
        vaultwarden = lib.nixosSystem {
          inherit system;
          modules = [
            reusables.nixosModules.base
            reusables.nixosModules.proxmox-guest
            ./hosts/vaultwarden/configuration.nix
          ];
        };

        # The Minecraft server at mc.penchev.dev, installed and deployed by
        # tofu/minecraft.tf (docs/minecraft.md).
        minecraft = lib.nixosSystem {
          inherit system;
          specialArgs.gameJdk = minecraftPkgs.legacyPackages.${system}.jdk25_headless;
          modules = [
            reusables.nixosModules.base
            reusables.nixosModules.proxmox-guest
            ./hosts/minecraft/configuration.nix
          ];
        };

        # The ISO an organisation's plane boots before it has a system of its own.
        installer = lib.nixosSystem {
          inherit system;
          modules = [
            reusables.nixosModules.installer
            ./images/installer.nix
          ];
        };
      };

      packages.${system} = {
        # nix build .#installer-iso -> result/iso/servacho-installer.iso
        installer-iso = self.nixosConfigurations.installer.config.system.build.isoImage;
        # The CLI OpenTofu and the workflows use against the planes' OpenBao,
        # from the same nixpkgs as the planes themselves.
        openbao = pkgs.openbao;
        # For scripts/organisation-iso-storage.sh: the runner has no curl.
        curl = pkgs.curl;
      };

      # `nix flake check` builds the systems (a binary-cache download), not the
      # ISO, which is enough to catch a broken host.
      checks.${system} = {
        servacho-management-plane =
          self.nixosConfigurations.servacho-management-plane.config.system.build.toplevel;
        qoax-community-management-plane =
          self.nixosConfigurations.qoax-community-management-plane.config.system.build.toplevel;
        sugaming-management-plane =
          self.nixosConfigurations.sugaming-management-plane.config.system.build.toplevel;
        os-tues = self.nixosConfigurations.os-tues.config.system.build.toplevel;
        # LazyVim starting offline, in the build sandbox (hosts/os-tues/lazyvim.nix).
        os-tues-lazyvim = self.nixosConfigurations.os-tues.config.system.build.lazyvimCheck;
        ingress = self.nixosConfigurations.ingress.config.system.build.toplevel;
        # The tenant file's checks and haproxy -c; the assertions on
        # rejectedFiles run only in checks.ingress (hosts/ingress/haproxy.nix).
        ingress-haproxy = self.nixosConfigurations.ingress.config.system.build.haproxyCheck;
        vaultwarden = self.nixosConfigurations.vaultwarden.config.system.build.toplevel;
        minecraft = self.nixosConfigurations.minecraft.config.system.build.toplevel;
        installer = self.nixosConfigurations.installer.config.system.build.toplevel;
      };

      formatter.${system} = pkgs.nixfmt-tree;
    };
}
