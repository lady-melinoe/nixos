{
  config,
  inputs,
  lib,
  pkgs,
  melinoeLib,
  ...
}:
let
  cfg = config.melinoe.incus;
  inherit (inputs.nixpkgs-incus.legacyPackages.${pkgs.stdenv.hostPlatform.system}) incus;
in
{
  options.melinoe.incus.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Run Incus and host containers and VMs. Without it the node still joins the mesh and routes to everyone else's.";
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = lib.versionOlder pkgs.incus.version incus.version;
          message = "nixpkgs now has Incus ${pkgs.incus.version}, so the nixpkgs-incus pin (${incus.version}) is no longer needed. Remove the nixpkgs-incus input from flake.nix and use pkgs.incus in modules/incus.nix.";
        }
      ];

      programs.bash.shellAliases = {
        icl = "incus cluster list -c nursm";
        ie = "incus exec";
        il = "incus list '-cdevices:uplink.ipv4.address:v4ADDR,nstL,devices:uplink.ipv4.routes:ADDITIONAL ROUTES'";
        imv = "incus move --refresh --stateless";
      };
    }

    (lib.mkIf (!cfg.enable) {
      environment.systemPackages = [ incus.client ];
    })

    (lib.mkIf cfg.enable {
      virtualisation.incus = {
        enable = true;
        package = incus;
        softDaemonRestart = true;
      };
      systemd.services.incus = melinoeLib.afterMeshAddress // {
        serviceConfig = {
          IOAccounting = true;
          ExecStartPost = lib.mkBefore [
            "-+${pkgs.runtimeShell} -c 'echo promote-to-rt > /sys/fs/cgroup/system.slice/incus.service/io.prio.class'"
          ];
        };
      };
      melinoe.firewall = {
        nodePorts.tcp = [ 8008 ];
        openPorts.tcp = [ 8069 ];
      };
      users.users.melinoe.extraGroups = [ "incus-admin" ];
    })
  ];
}
