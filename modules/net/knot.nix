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
  cluster = config.melinoe.cluster;
  self = config.networking.hostName;

  port = 53;
  transferPort = 5300;
  loopback = "127.0.0.1";
  zoneDir = "/var/lib/knot/zones";

  advertised = cfg.anycast != null && cfg.zones != [ ];
  isPrimary = cfg.primary == self;

  nodeAddress = name: melinoeLib.ip.nodeAddress cluster.networks.nodes cluster.nodes.${name}.id;

  downstream =
    lib.genAttrs cfg.replicas (name: {
      address = nodeAddress name;
      port = transferPort;
    })
    // lib.listToAttrs (
      lib.imap0 (
        index: address: lib.nameValuePair "secondary-${toString index}" { inherit address port; }
      ) cfg.secondaries
    );
  hasDownstream = downstream != { };

  primarySettings = {
    remote = lib.mapAttrs (_: remote: {
      address = "${remote.address}@${toString remote.port}";
    }) downstream;
    acl = lib.mkIf hasDownstream {
      transfer = {
        address = lib.mapAttrsToList (_: remote: remote.address) downstream;
        action = "transfer";
      };
    };
    template.default = {
      file = "${zoneDir}/%s.zone";
      zonefile-load = "difference-no-serial";
      serial-policy = "unixtime";
      dnssec-signing = true;
    }
    // lib.optionalAttrs hasDownstream {
      notify = lib.attrNames downstream;
      acl = "transfer";
    };
  };

  replicaSettings = {
    remote.primary.address = "${nodeAddress cfg.primary}@${toString transferPort}";
    acl.primary-notify = {
      address = nodeAddress cfg.primary;
      action = "notify";
    };
    template.default = {
      master = "primary";
      acl = "primary-notify";
      zonefile-load = "none";
    };
  };
in
{
  options.melinoe.knot = {
    enable = mkOption {
      type = types.bool;
      default = self == cfg.primary || lib.elem self cfg.replicas;
      defaultText = lib.literalExpression "whether this node is the primary or a replica";
      description = "Serve the zones authoritatively from this node.";
    };
    primary = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Node that loads and signs the zones.";
    };
    replicas = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Nodes that transfer the signed zones from the primary.";
    };
    zones = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Zones to serve. The primary reads each from <domain>.zone in /var/lib/knot/zones.";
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
      assertions = [
        {
          assertion = cfg.primary != null;
          message = "melinoe.knot.primary must be set where Knot is enabled.";
        }
      ];

      melinoe.firewall.openPorts = {
        tcp = [ port ];
        udp = [ port ];
      };
      melinoe.firewall.meshPorts = {
        tcp = [ transferPort ];
        udp = [ transferPort ];
      };

      systemd.tmpfiles.rules = lib.mkIf isPrimary [ "d ${zoneDir} 0755 knot knot -" ];

      services.knot = {
        enable = true;
        settings = lib.mkMerge [
          {
            server.listen =
              map (address: "${address}@${toString port}") (
                [
                  loopback
                  config.melinoe.node.address
                ]
                ++ lib.optional (cfg.anycast != null) cfg.anycast
              )
              ++ [ "${config.melinoe.node.address}@${toString transferPort}" ];
            log.syslog.any = "info";
            template.default = {
              storage = "/var/lib/knot";
              zonefile-sync = -1;
              journal-content = "all";
            };
            zone = lib.genAttrs cfg.zones (_: { });
          }
          (if isPrimary then primarySettings else replicaSettings)
        ];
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
