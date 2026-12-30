{ lib }:
let
  inherit (lib) mkOption types;
in
{
  ip = import ./ip.nix { inherit lib; };

  nixFilesIn =
    dir:
    lib.filter (file: lib.hasSuffix ".nix" file && file != dir + "/default.nix") (
      lib.filesystem.listFilesRecursive dir
    );

  namedFilesIn =
    dir:
    lib.mapAttrs' (file: _: lib.nameValuePair (lib.removeSuffix ".nix" file) (dir + "/${file}")) (
      lib.filterAttrs (file: type: type == "regular" && lib.hasSuffix ".nix" file) (builtins.readDir dir)
    );

  mkAccessRuleOption =
    description:
    mkOption {
      inherit description;
      default = { };
      type = types.submodule {
        options = {
          tcp = mkOption {
            type = types.listOf types.port;
            default = [ ];
          };
          udp = mkOption {
            type = types.listOf types.port;
            default = [ ];
          };
          ipProtocols = mkOption {
            type = types.listOf types.ints.u8;
            default = [ ];
            description = "IP protocol numbers, e.g. 4 for IPIP.";
          };
        };
      };
    };

  anycastService =
    pkgs: args:
    let
      anycast = pkgs.writers.writePython3Bin "melinoe-anycast" {
        libraries = [ pkgs.python3Packages.pyroute2 ];
        doCheck = false;
      } (builtins.readFile ./anycast.py);
    in
    {
      wants = [ "network-pre.target" ];
      wantedBy = [ "multi-user.target" ];
      startLimitIntervalSec = 0;
      serviceConfig = {
        ExecStart = lib.escapeShellArgs ([ "${anycast}/bin/melinoe-anycast" ] ++ args);
        AmbientCapabilities = [ "CAP_NET_ADMIN" ];
        CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
        Restart = "always";
        RestartSec = 1;
      };
    };

  afterMeshAddress =
    let
      units = [
        "systemd-networkd-wait-online@lo.service"
        "melnode-cp.service"
      ];
    in
    {
      after = units;
      wants = units;
    };
}
