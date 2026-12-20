let
  flake = builtins.getFlake ("path:" + builtins.getEnv "RUNNER_FLAKE");
  hosts = flake.nixosConfigurations;
  plane = name:
    let
      config = hosts.${name}.config;
      service = config.systemd.services.github-runner-management-runner;
      runner = config.services.github-runners.management-runner;
    in
    assert runner.enable && runner.ephemeral && !service.restartIfChanged;
    assert service.serviceConfig.Restart == "always";
    assert service.serviceConfig.ExecStart == "${runner.package}/bin/Runner.Listener run --startuptype service";
    {
      inherit (runner.package) version;
      binary = runner.package.outPath;
      units = builtins.mapAttrs (_: unit: unit.unit.drvPath) config.systemd.units;
    };
in
{
  planes = builtins.listToAttrs (map (name: { inherit name; value = plane name; }) [
    "servacho-management-plane"
    "qoax-community-management-plane"
    "sugaming-management-plane"
  ]);
  systems = builtins.mapAttrs (_: drv: drv.outPath) flake.checks.x86_64-linux;
}
