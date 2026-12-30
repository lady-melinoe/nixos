{
  config,
  lib,
  pkgs,
  melinoeLib,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.melinoe.knot;

  port = 53;
  loopback = "127.0.0.1";
  zoneDir = "/var/lib/knot/zones";

  advertised = cfg.anycast != null && cfg.zones != [ ];
  hasSecondaries = cfg.secondaries != [ ];
in
{
  options.melinoe.knot = {
    enable = mkOption {
      type = types.bool;
      default = false;
      description = "Serve the zones authoritatively from this node.";
    };
    zones = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Zones to serve, each read from <domain>.zone in /var/lib/knot/zones.";
    };
    anycast = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Address advertised into the mesh from vm-knot while a zone is being served, or null for none.";
    };
    secondaries = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Addresses of secondary servers, which are sent NOTIFY and may transfer the zones.";
    };
  };

  config = lib.mkMerge [
    {
      melinoe.firewall.forwards = lib.optional advertised {
        address = cfg.anycast;
        tcp = [ port ];
        udp = [ port ];
      };
    }
    (lib.mkIf cfg.enable {
      melinoe.firewall.openPorts = {
        tcp = [ port ];
        udp = [ port ];
      };

      systemd.tmpfiles.rules = [ "d ${zoneDir} 0755 knot knot -" ];

      services.knot = {
        enable = true;
        settings = {
          server.listen = map (address: "${address}@${toString port}") (
            [
              loopback
              config.melinoe.node.address
            ]
            ++ lib.optional (cfg.anycast != null) cfg.anycast
          );
          log.syslog.any = "info";
          remote = lib.mkIf hasSecondaries {
            secondary.address = map (address: "${address}@${toString port}") cfg.secondaries;
          };
          acl = lib.mkIf hasSecondaries {
            secondary-transfer = {
              address = cfg.secondaries;
              action = "transfer";
            };
          };
          template.default = {
            storage = "/var/lib/knot";
            file = "${zoneDir}/%s.zone";
            zonefile-load = "difference-no-serial";
            zonefile-sync = -1;
            journal-content = "all";
            serial-policy = "unixtime";
            dnssec-signing = true;
          }
          // lib.optionalAttrs hasSecondaries {
            notify = "secondary";
            acl = "secondary-transfer";
          };
          zone = lib.genAttrs cfg.zones (_: { });
        };
      };

      systemd.services.knot = melinoeLib.afterMeshAddress;

      systemd.services.melinoe-knot-anycast = lib.mkIf advertised (
        lib.recursiveUpdate
          (melinoeLib.anycastService pkgs [
            "--dns-server"
            loopback
            "--service"
            "vm-knot=${cfg.anycast}=${lib.concatStringsSep "," cfg.zones}"
          ])
          {
            description = "Advertise Knot's anycast address while it serves a zone";
            after = [
              "network-pre.target"
              "knot.service"
            ];
            serviceConfig.DynamicUser = true;
          }
      );
    })
  ];
}
