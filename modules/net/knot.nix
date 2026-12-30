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
  zoneList = "${zoneDir}/zones.conf";
  catalog = "catalog.invalid.";
  controlSocket = "/run/knot/knot.sock";

  advertised = cfg.anycast != null && cfg.primary != null;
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

  common = {
    storage = "/var/lib/knot";
    zonefile-sync = -1;
    journal-content = "all";
  };

  primarySettings =
    let
      transfer = lib.optionalAttrs hasDownstream {
        notify = lib.attrNames downstream;
        acl = "transfer";
      };
    in
    {
      remote = lib.mapAttrs (_: remote: {
        address = "${remote.address}@${toString remote.port}";
      }) downstream;
      acl = lib.mkIf hasDownstream {
        transfer = {
          address = lib.mapAttrsToList (_: remote: remote.address) downstream;
          action = "transfer";
        };
      };
      template.default = common;
      template.member =
        common
        // {
          file = "${zoneDir}/%s.zone";
          zonefile-load = "difference-no-serial";
          serial-policy = "unixtime";
          dnssec-signing = true;
          catalog-role = "member";
          catalog-zone = catalog;
        }
        // transfer;
      zone.${catalog} = {
        catalog-role = "generate";
      }
      // transfer;
      include = zoneList;
    };

  replicaSettings =
    let
      pull = common // {
        master = "primary";
        acl = "primary-notify";
        zonefile-load = "none";
      };
    in
    {
      remote.primary.address = "${nodeAddress cfg.primary}@${toString transferPort}";
      acl.primary-notify = {
        address = nodeAddress cfg.primary;
        action = "notify";
      };
      template.default = pull;
      template.member = pull;
      zone.${catalog} = {
        catalog-role = "interpret";
        catalog-template = "member";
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

      systemd.tmpfiles.rules = lib.mkIf isPrimary [
        "d ${zoneDir} 0755 knot knot -"
        "f ${zoneList} 0644 knot knot -"
      ];

      services.knot = {
        enable = true;
        checkConfig = !isPrimary;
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
            "--knotc"
            "${config.services.knot.package}/bin/knotc"
            "--knot-socket"
            controlSocket
            "--service"
            "vm-knot=${cfg.anycast}=${catalog}"
          ])
          {
            description = "Advertise Knot's anycast address while it serves a zone";
            after = [
              "network-pre.target"
              "knot.service"
            ];
            serviceConfig = {
              User = "knot";
              Group = "knot";
            };
          }
      );
    })
  ];
}
