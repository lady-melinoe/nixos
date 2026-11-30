{ config, lib, ... }:
let
  inherit (lib) mkOption types;
  cfg = config.melinoe.lldp;
  wired = lib.filter (uplink: !uplink.wifi) config.melinoe.uplinks;
in
{
  options.melinoe.lldp = {
    enable = lib.mkEnableOption "lldpd on the wired uplink interfaces";
    interfaces = mkOption {
      type = types.listOf types.str;
      default = lib.concatMap (uplink: uplink.interfaces) wired;
      description = "Interfaces lldpd sends and listens on. Bond members, not the bond.";
    };
    managementAddresses = mkOption {
      type = types.listOf types.str;
      default = map (uplink: lib.head (lib.splitString "/" uplink.address)) (
        lib.filter (uplink: uplink.address != null) wired
      );
      description = "Addresses advertised as the management address.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.interfaces != [ ];
        message = "melinoe.lldp: no wired interfaces to run on.";
      }
    ];

    services.lldpd = {
      enable = true;
      extraArgs = [
        "-I ${lib.concatStringsSep "," cfg.interfaces}"
      ]
      ++ lib.optional (
        cfg.managementAddresses != [ ]
      ) "-m ${lib.concatStringsSep "," cfg.managementAddresses}";
    };
  };
}
