{
  config,
  lib,
  pkgs,
  melinoeLib,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.melinoe.uplinks;
  net = config.melinoe.net;
  enabled = cfg != [ ];

  mark = toString net.uplinkMark;
  markHex = "0x${lib.toLower (lib.toHexString net.uplinkMark)}";

  externalNetworks = config.melinoe.cluster.externalNetworks;
  endpoints = config.melinoe.cluster.nodes.${config.networking.hostName}.endpoint;

  natPublicAddresses = map (uplink: "${uplink.publicIp}/32") (
    lib.filter (
      uplink:
      uplink.publicIp != null
      && (uplink.cidr == null || uplink.publicIp != lib.head (lib.splitString "/" uplink.cidr))
    ) cfg
  );

  uplinkNames = lib.imap0 (
    idx: uplink:
    if lib.length uplink.interfaces > 1 then "bond${toString idx}" else lib.head uplink.interfaces
  ) cfg;

  mkUnits =
    idx: uplink:
    let
      name = lib.elemAt uplinkNames idx;
      bonded = lib.length uplink.interfaces > 1;
      primary = idx == 0 && uplink.gateway != null;
      jumbo = uplink.mtu != null && uplink.mtu > 1500;
    in
    {
      netdevs = lib.optionalAttrs bonded {
        "10-${name}" = {
          netdevConfig = {
            Name = name;
            Kind = "bond";
          };
          bondConfig = {
            Mode = "802.3ad";
          }
          // lib.optionalAttrs (uplink.lacpRate != null) { LACPTransmitRate = uplink.lacpRate; };
        };
      };

      networks = {
        "10-${name}" = {
          matchConfig.Name = name;
          address = lib.optional (!uplink.dhcp) uplink.cidr;
          gateway = lib.optional (primary && !jumbo) uplink.gateway;
          # Past the gateway is the internet, at 1500; the network's own
          # routed prefixes behind the gateway keep the jumbo link MTU.
          routes =
            lib.optional (primary && jumbo) {
              Gateway = uplink.gateway;
              MTUBytes = 1500;
            }
            ++
              map
                (prefix: {
                  Destination = prefix;
                  Gateway = uplink.gateway;
                })
                (
                  lib.optionals (primary && uplink.network != null) (
                    lib.optionals jumbo externalNetworks.${uplink.network}.routes
                    ++ externalNetworks.${uplink.network}.localRoutes
                  )
                );
          dhcpV4Config = lib.mkIf uplink.dhcp {
            UseDNS = false;
            UseDomains = false;
          };
          linkConfig = {
            RequiredForOnline = if primary then "yes" else "no";
          }
          // lib.optionalAttrs jumbo { MTUBytes = toString uplink.mtu; };
          networkConfig = {
            IPv6AcceptRA = false;
            IPv4ReversePathFilter = "no";
          }
          // (
            if uplink.dhcp then
              { DHCP = "ipv4"; }
            else
              {
                ConfigureWithoutCarrier = true;
                IgnoreCarrierLoss = true;
              }
          );
        };
      }
      // lib.optionalAttrs bonded (
        lib.listToAttrs (
          map (
            member:
            lib.nameValuePair "10-${member}" {
              matchConfig.Name = member;
              networkConfig = {
                Bond = name;
                IPv4ReversePathFilter = "no";
              };
              linkConfig.RequiredForOnline = "no";
            }
          ) uplink.interfaces
        )
      );
    };

  units = lib.imap0 mkUnits cfg;

  assertionsFor =
    uplink:
    let
      prefix = "melinoe.uplinks (${lib.concatStringsSep "+" uplink.interfaces}):";
      bonded = lib.length uplink.interfaces > 1;
    in
    [
      {
        assertion = !bonded || uplink.bondMode != null;
        message = "${prefix} bondMode must be set when there are several interfaces.";
      }
      {
        assertion = uplink.lacpRate == null || bonded;
        message = "${prefix} lacpRate is only valid when there are several interfaces.";
      }
      {
        assertion = uplink.dhcp || uplink.address != null;
        message = "${prefix} address must be set unless dhcp is enabled.";
      }
      {
        assertion = !uplink.dhcp || (uplink.address == null && uplink.gateway == null);
        message = "${prefix} address and gateway come from DHCP when dhcp is enabled.";
      }
      {
        assertion = !(uplink.wifi && bonded);
        message = "${prefix} wifi uplinks can't be bonded.";
      }
      {
        assertion = uplink.address == null || lib.hasInfix "/" uplink.address || uplink.network != null;
        message = "${prefix} address needs a prefix length unless network is set.";
      }
      {
        assertion =
          uplink.network == null
          || uplink.address == null
          || melinoeLib.ip.inSubnet externalNetworks.${uplink.network}.subnet (
            lib.head (lib.splitString "/" uplink.address)
          );
        message = "${prefix} address ${toString uplink.address} is outside ${toString uplink.network}'s subnet.";
      }
    ];
in
{
  options.melinoe = {
    uplinks = mkOption {
      default = [ ];
      description = "Internet uplinks. The first one is the primary, if it has a gateway.";
      type = types.listOf (
        types.submodule (
          { config, ... }:
          {
            options = {
              interfaces = mkOption {
                type = types.listOf types.str;
                description = "Several interfaces are bonded together.";
              };
              dhcp = mkOption {
                type = types.bool;
                default = false;
              };
              network = mkOption {
                type = types.nullOr (types.enum (lib.attrNames externalNetworks));
                default = null;
                description = "External network this uplink is attached to; supplies the prefix length, gateway and routes.";
              };
              address = mkOption {
                type = types.nullOr types.str;
                default =
                  if
                    config.network != null
                    && !config.dhcp
                    && endpoints ? ${config.network}
                    && !melinoeLib.ip.isLinkLocal6 endpoints.${config.network}
                  then
                    endpoints.${config.network}
                  else
                    null;
                defaultText = lib.literalExpression "melinoe.cluster.nodes.<this node>.endpoint.<network>";
                description = "Address, with prefix length unless network is set.";
              };
              cidr = mkOption {
                type = types.nullOr types.str;
                readOnly = true;
                default =
                  if config.address == null || lib.hasInfix "/" config.address || config.network == null then
                    config.address
                  else
                    "${config.address}/${
                      toString (melinoeLib.ip.prefixLength externalNetworks.${config.network}.subnet)
                    }";
                description = "address with its prefix length.";
              };
              gateway = mkOption {
                type = types.nullOr types.str;
                default =
                  if config.network != null && !config.dhcp then externalNetworks.${config.network}.gateway else null;
                defaultText = lib.literalExpression "melinoe.cluster.externalNetworks.<network>.gateway";
              };
              mtu = mkOption {
                type = types.nullOr (types.ints.between 1280 65535);
                default = if config.network != null then externalNetworks.${config.network}.mtu else null;
                defaultText = lib.literalExpression "melinoe.cluster.externalNetworks.<network>.mtu";
                description = "The interface's MTU, if larger than 1500: only the attached subnet gets it, the default route keeps 1500.";
              };
              publicIp = mkOption {
                type = types.nullOr types.str;
                default = endpoints.default;
                description = "Public address, if different from address (defaults to the node's endpoint).";
              };
              wifi = mkOption {
                type = types.bool;
                default = false;
                description = "The interface is a wifi device managed by iwd.";
              };
              bondMode = mkOption {
                type = types.nullOr (types.enum [ "lacp" ]);
                default = null;
              };
              lacpRate = mkOption {
                type = types.nullOr types.str;
                default = null;
              };
            };
          }
        )
      );
    };

    net = {
      uplinkNames = mkOption {
        type = types.listOf types.str;
        readOnly = true;
        default = uplinkNames;
        description = "Interface each uplink ends up on: its own, or bond<index> when bonded.";
      };
      networkInterfaces = mkOption {
        type = types.attrsOf types.str;
        readOnly = true;
        default =
          lib.foldr (pair: acc: if pair.network == null then acc else acc // { ${pair.network} = pair.name; })
            { }
            (
              lib.zipListsWith (uplink: name: {
                inherit (uplink) network;
                inherit name;
              }) cfg uplinkNames
            );
        description = "Interface each external network is on: that of the first uplink on it.";
      };
      externalNetworks = mkOption {
        type = types.listOf types.str;
        readOnly = true;
        default = lib.unique (lib.filter (network: network != null) (map (uplink: uplink.network) cfg));
        description = "External networks this node has an uplink on.";
      };
      publicPrefixes = mkOption {
        type = types.listOf types.str;
        readOnly = true;
        default = map (uplink: "${uplink.publicIp}/32") (lib.filter (uplink: uplink.publicIp != null) cfg);
      };
    };
  };

  config = {
    assertions = lib.concatMap assertionsFor cfg;

    networking.wireless.iwd = lib.mkIf (lib.any (uplink: uplink.wifi) cfg) {
      enable = true;
      settings = {
        General.EnableNetworkConfiguration = false;
        DriverQuirks.DefaultInterface = "*";
      };
    };

    networking.useDHCP = lib.mkIf enabled false;

    systemd.network = lib.mkMerge [
      {
        networks."10-lo" = {
          matchConfig.Name = "lo";
          address = [ "${config.melinoe.node.address}/32" ] ++ natPublicAddresses;
          networkConfig.KeepConfiguration = "static";
        };
      }
      (lib.mkIf enabled {
        enable = true;
        wait-online.timeout = 30;
        config.networkConfig = {
          ManageForeignRoutes = false;
          ManageForeignRoutingPolicyRules = false;
        };
        netdevs = lib.mkMerge (map (u: u.netdevs) units);
        networks = lib.mkMerge (map (u: u.networks) units);
      })
    ];

    # The kernel uses max(all, <iface>), so "all" stays 0 and each interface
    # decides: new interfaces default to loose (2), uplinks and the melnode
    # device are switched off (networkd / melnode helper), vm-* are strict (udev).
    boot.kernel.sysctl = lib.mkIf enabled {
      "net.ipv4.conf.all.rp_filter" = 0;
      "net.ipv4.conf.default.rp_filter" = 2;
    };

    services.udev.extraRules = lib.mkIf enabled (
      ''
        ACTION=="add", SUBSYSTEM=="net", KERNEL=="vm-*", RUN+="${pkgs.procps}/bin/sysctl -qw net.ipv4.conf.%k.rp_filter=1"
        ACTION=="add", SUBSYSTEM=="net", DRIVERS=="igb", RUN+="${pkgs.ethtool}/bin/ethtool -G $name rx 4096"
      ''
      + lib.concatMapStrings (name: ''
        ACTION=="add", SUBSYSTEM=="net", KERNEL=="${name}", RUN+="${pkgs.ethtool}/bin/ethtool -K $name rx-udp-gro-forwarding on"
      '') (lib.concatMap (uplink: lib.optionals (!uplink.wifi) uplink.interfaces) cfg)
    );

    systemd.services.melinoe-inet-setup = lib.mkIf enabled {
      description = "Configure policy routing around the uplink interfaces";
      after = [ "network-pre.target" ];
      wants = [ "network-pre.target" ];
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs.iproute2 ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = pkgs.writeShellScript "melinoe-inet-setup" ''
          ip rule del pref 0 fwmark ${mark} lookup ${mark} >/dev/null 2>&1 || true
          ip rule add pref 0 fwmark ${mark} lookup ${mark}
          ip rule del pref 1 from all lookup local >/dev/null 2>&1 || true
          ip rule add pref 1 from all lookup local
          ip rule del pref 0 from all lookup local >/dev/null 2>&1 || true
          ip rule del pref 2 fwmark ${markHex} unreachable >/dev/null 2>&1 || true
          ip rule add pref 2 fwmark ${markHex} unreachable
          ip route replace unreachable ${config.melinoe.cluster.networks.mesh}
        '';
      };
    };
  };
}
