{
  config,
  lib,
  pkgs,
  inputs,
  melinoeLib,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.melinoe.melnode;
  net = config.melinoe.net;
  cluster = config.melinoe.cluster;

  interface = net.meshInterface;
  controlSocket = "/run/melnode/control.sock";

  package = pkgs.buildGoModule {
    pname = "melnode-cp";
    version = "0.1.0";
    src = ./melnode/src;
    subPackages = [ "cmd/melnode-cp" ];
    vendorHash = "sha256-+MDsXn7qvZmN9lIgFkFmO7XR0AHJhvPNVDLodsKRI9Y=";
    env.CGO_ENABLED = "0";
    meta.mainProgram = "melnode-cp";
  };
  kmod = config.boot.kernelPackages.callPackage (inputs.melinoe-vpn-kmod + "/nix/kmod.nix") { };

  # What melnode dials: an address, without the port (that is cfg.port), and with an interface as
  # zone when link-local. The IPv6 pattern only checks the shape, the control plane checks the address itself.
  ipv4Octet = "(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])";
  isIpLiteral =
    host:
    builtins.match "${ipv4Octet}\\.${ipv4Octet}\\.${ipv4Octet}\\.${ipv4Octet}" host != null
    || builtins.match "[0-9a-fA-F]*(:[0-9a-fA-F]*){2,7}(%[^%/[:space:]]+)?" host != null;

  endpointOf =
    name: peer:
    let
      endpoints = cluster.nodes.${name}.endpoint;
      shared = lib.filter (network: endpoints ? ${network}) net.externalNetworks;
    in
    if peer.endpoint != null then
      peer.endpoint
    else if shared != [ ] then
      let
        network = lib.head shared;
        host = endpoints.${network};
      in
      if melinoeLib.ip.isLinkLocal6 host && !lib.hasInfix "%" host then
        "${host}%${net.networkInterfaces.${network}}"
      else
        host
    else
      endpoints.default;

  formatEndpoint =
    host:
    if lib.hasInfix ":" host then "[${host}]:${toString cfg.port}" else "${host}:${toString cfg.port}";

  links = lib.sort (a: b: a.peerid < b.peerid) (
    lib.mapAttrsToList (
      name: peer:
      let
        endpoint = endpointOf name peer;
      in
      {
        peerid = cluster.nodes.${name}.id;
        peerPubkey = cluster.nodes.${name}.pubkey;
        inherit (peer) prependCount;
      }
      // lib.optionalAttrs (endpoint != null) { endpoint = formatEndpoint endpoint; }
    ) cfg.peers
  );

  routeMirror = pkgs.writers.writePython3Bin "melinoe-uplink-routes" {
    libraries = [ pkgs.python3Packages.pyroute2 ];
    doCheck = false;
  } (builtins.readFile ./melnode/route-mirror.py);

  mnctl = pkgs.writers.writePython3Bin "mnctl" { doCheck = false; } (
    builtins.readFile ./melnode/mnctl.py
  );

  controlPlaneConfig = (pkgs.formats.toml { }).generate "melnode-cp.toml" {
    localID = config.melinoe.node.id;
    localPort = cfg.port;
    localPrivkeyPath = cfg.privateKeyFile;
    inherit (cfg) mtu introspectIntervalMs;
    inherit interface;
    fwmark = net.uplinkMark;
    identityPrefix = "${config.melinoe.node.address}/32";
    inherit controlSocket;
    introspectListen = ":${toString cfg.introspectPort}";
    peerTableBase = net.outboundMarkBase;
    nftTable = "inet mangle";
    nftPeerMarkSet = "melinoe_peer_marks";
    nftPeerIdMap = "melinoe_peer_ids";
    advertise = lib.unique (
      net.publicPrefixes
      ++ cfg.extraRoutes
      ++ lib.concatMap (network: cluster.externalNetworks.${network}.routes) net.externalNetworks
      ++ map (vhost: "${vhost.vip}/32") (
        lib.filter (vhost: vhost.advertise && lib.elem vhost.via net.externalNetworks) (
          lib.attrValues cluster.vhosts
        )
      )
    );
    advertiseInterfacePrefix = "vm-";
    link = links;
  };

  service = {
    before = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Restart = "always";
      RestartSec = 1;
      AmbientCapabilities = [ "CAP_NET_ADMIN" ];
      CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
    };
  };

  moduleOptions =
    lib.optional cfg.inlineCrypto "inline_crypto=1"
    ++ lib.optional (cfg.workerSocket != null) "socket=${toString cfg.workerSocket}";
in
{
  options.melinoe.melnode = {
    enable = mkOption {
      type = types.bool;
      default = true;
      description = "Run the melnode mesh VPN (Noise tunnels, path-vector routing).";
    };

    port = mkOption {
      type = types.port;
      default = 60198;
      description = "UDP port every node listens on and every link dials.";
    };

    introspectPort = mkOption {
      type = types.port;
      default = 60198;
      description = "TCP port of the read-only introspection API, reachable from the other nodes.";
    };

    introspectIntervalMs = mkOption {
      type = types.ints.between 100 60000;
      default = 1000;
      description = "How often the introspection API's snapshot is rebuilt.";
    };

    mtu = mkOption {
      type = types.ints.between 576 65000;
      default = 8936;
      description = ''
        The device's MTU, and the most any link or path through this node carries. 8936 is a
        9000-byte IPv4 underlay less 64 of encapsulation (20 IP + 8 UDP + 32 WireGuard + 4 melnode).
        Each link carries what its underlay route allows and each path what its smallest link does;
        the kernel routes carry those, and the module answers anything larger for a link with ICMP.
      '';
    };

    inlineCrypto = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Have the kernel module encrypt and decrypt in the context that hands it a packet, instead
        of on its worker threads. Only for nodes with a single core (about +10% on Oracle's
        E2.1.Micro). Read when the module loads.
      '';
    };

    workerSocket = mkOption {
      type = types.nullOr types.ints.unsigned;
      default = null;
      example = 0;
      description = ''
        Keep the kernel module's worker threads on this physical CPU socket; null uses them all.
        Can speed up direct TCP on multi-socket nodes, but slows down forwarding. Conflicts with
        inlineCrypto. Read when the module loads, which fails if the node has no such socket.
      '';
    };

    privateKeyFile = mkOption {
      type = types.str;
      default = "/etc/melinoe/wg.privatekey";
    };

    extraRoutes = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Additional prefixes this node advertises into the mesh.";
    };

    peers = mkOption {
      default = { };
      description = "Links to dial, by node name. A bare number is the prependCount.";
      type = types.attrsOf (
        types.coercedTo types.ints.unsigned (prependCount: { inherit prependCount; }) (
          types.submodule {
            options = {
              endpoint = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Overrides the node's own endpoint. If neither this nor an endpoint the two nodes can use is set, the link is listen-only. A link-local IPv6 endpoint names its interface as a zone, e.g. fe80::2%eth1.";
              };
              prependCount = mkOption {
                type = types.ints.between 0 254;
                default = 0;
                description = "AS-path prepending on routes relayed over this link; raises its path length to make it less preferred. Paths hold 255 nodes, so 254 is the most that still leaves room for this node itself.";
              };
            };
          }
        )
      );
    };
  };

  config = lib.mkIf cfg.enable {
    boot.extraModulePackages = [ kmod ];
    boot.kernelModules = [ "melinoe-vpn" ];
    boot.extraModprobeConfig = lib.mkIf (
      moduleOptions != [ ]
    ) "options melinoe-vpn ${lib.concatStringsSep " " moduleOptions}";
    services.udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="net", KERNEL=="${interface}", RUN+="${pkgs.ethtool}/bin/ethtool -K $name rx-udp-gro-forwarding on"
      ACTION=="add", SUBSYSTEM=="net", KERNEL=="${interface}", RUN+="${pkgs.procps}/bin/sysctl -qw net.ipv4.conf.%k.accept_local=1"
    '';

    # Let applications on the far side of mel0 take socket buffers big enough for
    # 10G-class flows (iperf3 -w 16M, UDP_GRO receivers); 4 MiB overflowed at ~10 Gbit/s.
    boot.kernel.sysctl = {
      "net.core.rmem_max" = lib.mkDefault 33554432;
      "net.core.wmem_max" = lib.mkDefault 33554432;
      # UDP receivers that don't size their own buffer get ~100 ms at 300 Mbit/s, not ~5 ms:
      # iperf3's default ~208 KiB overflowed on a steal-starved Oracle node (25% loss; 2.7% at 4 MiB).
      "net.core.rmem_default" = lib.mkDefault 4194304;
      # A single flow over mel0 queues ~2 ms inside the tunnel under load; with the default
      # 4 MiB cap the sender spends ~a quarter of its time send-buffer limited (8 -> 9.9 Gbit/s).
      "net.ipv4.tcp_wmem" = lib.mkDefault "4096 16384 33554432";
    };

    assertions = [
      {
        assertion = !(cfg.inlineCrypto && cfg.workerSocket != null);
        message = "melinoe.melnode: inlineCrypto and workerSocket cannot both be set.";
      }
    ]
    ++ lib.concatLists (
      lib.mapAttrsToList (
        name: peer:
        let
          known = cluster.nodes ? ${name};
          endpoint = if known then endpointOf name peer else null;
        in
        [
          {
            assertion = known;
            message = "melinoe.melnode.peers: ${name} is not in melinoe.cluster.nodes.";
          }
          {
            assertion = name != config.networking.hostName;
            message = "melinoe.melnode.peers: ${name} lists itself as a peer.";
          }
          {
            assertion = endpoint == null || isIpLiteral endpoint;
            message = "melinoe.melnode.peers: the endpoint for ${name} (${toString endpoint}) must be an IPv4 or IPv6 address, without a port: melnode does not resolve hostnames, and always dials ${toString cfg.port}.";
          }
          {
            assertion =
              endpoint == null
              || !isIpLiteral endpoint
              || lib.hasInfix "%" endpoint == melinoeLib.ip.isLinkLocal6 endpoint;
            message = "melinoe.melnode.peers: the endpoint for ${name} (${toString endpoint}): a link-local IPv6 address needs its interface as a zone (fe80::2%eth1), and no other address takes one.";
          }
        ]
      ) cfg.peers
    );

    melinoe.firewall = {
      openPorts.udp = [ cfg.port ];
      nodePorts.tcp = [ cfg.introspectPort ];
    };

    environment.systemPackages = [ mnctl ];

    systemd.services = {
      melinoe-uplink-routes = lib.mkMerge [
        service
        {
          description = "Mirror non-mesh routes from the main table into the uplink fwmark table";
          after = [ "network-pre.target" ];
          wants = [ "network-pre.target" ];
          serviceConfig.ExecStart = "${routeMirror}/bin/melinoe-uplink-routes --to-table ${toString net.uplinkMark} --exclude-prefix ${interface}";
        }
      ];

      melnode-cp = lib.mkMerge [
        service
        {
          description = "melnode control plane (liveness, path-vector routing, per-node policy routing, prefix advertisement)";
          after = [
            "network.target"
            "melinoe-inet-setup.service"
            "melinoe-uplink-routes.service"
            "nftables.service"
          ];
          wants = [
            "network.target"
            "melinoe-inet-setup.service"
            "melinoe-uplink-routes.service"
            "nftables.service"
          ];
          stopIfChanged = false;
          serviceConfig = {
            Type = "notify";
            ExecStart = "${package}/bin/melnode-cp -config ${controlPlaneConfig}";
            RuntimeDirectory = "melnode";
            ExecStartPost = "+${pkgs.writeShellScript "melnode-search-domain" ''
              echo "search intra.melinoe.xyz" | ${lib.getExe config.networking.resolvconf.package} -m 0 -a ${interface}
            ''}";
            ExecStopPost = "+${lib.getExe config.networking.resolvconf.package} -f -d ${interface}";
          };
        }
      ];
    };
  };
}
