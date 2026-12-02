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

  # The one network device: every route to another node goes through it.
  interface = net.meshInterface;
  controlSocket = "/run/melnode/control.sock";

  # The control plane (userspace), and the data plane: the melinoe-vpn kernel module, which the
  # control plane drives over its generic netlink family.
  package = pkgs.buildGoModule {
    pname = "melnode-cp";
    version = "0.1.0";
    src = ./melnode/src;
    subPackages = [ "cmd/melnode-cp" ];
    vendorHash = "sha256-ZHRfud5yvRGBDgD2sW2r1ZkBf50Sb9rOzsr1jgki+QQ=";
    env.CGO_ENABLED = "0";
    meta.mainProgram = "melnode-cp";
  };
  kmod = config.boot.kernelPackages.callPackage (inputs.melinoe-vpn-kmod + "/nix/kmod.nix") { };

  toolPath = [
    pkgs.iproute2
    pkgs.nftables
  ];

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

  helper = pkgs.writers.writePython3Bin "melnode-helper" { doCheck = false; } (
    builtins.readFile ./melnode/helper.py
  );

  routeMirror = pkgs.writers.writePython3Bin "melinoe-uplink-routes" {
    libraries = [ pkgs.python3Packages.pyroute2 ];
    doCheck = false;
  } (builtins.readFile ./melnode/route-mirror.py);

  mnctl = pkgs.writers.writePython3Bin "mnctl" { doCheck = false; } (
    builtins.readFile ./melnode/mnctl.py
  );

  helperConfig = pkgs.writeText "melnode-helper.json" (
    builtins.toJSON {
      node_id = config.melinoe.node.id;
      table_base = net.outboundMarkBase;
      inherit interface;
      control_socket = controlSocket;
      pub_ips = net.publicPrefixes;
      extra_routes = lib.unique (
        cfg.extraRoutes
        ++ lib.concatMap (network: cluster.externalNetworks.${network}.routes) net.externalNetworks
        ++ map (vhost: "${vhost.vip}/32") (
          lib.filter (vhost: vhost.advertise && lib.elem vhost.via net.externalNetworks) (
            lib.attrValues cluster.vhosts
          )
        )
      );
      vm_iface_prefix = "vm-";
    }
  );

  helperCmd = "${helper}/bin/melnode-helper --config ${helperConfig}";

  hook =
    kind:
    pkgs.writeShellScript "melnode-peer-${kind}-hook" ''
      exec ${helperCmd} hook-${kind} "$@"
    '';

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
    peerCreateHookBin = "${hook "create"}";
    peerDestroyHookBin = "${hook "destroy"}";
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

  afterInetSetup = {
    after = [
      "network.target"
      "melinoe-inet-setup.service"
    ];
    wants = [
      "network.target"
      "melinoe-inet-setup.service"
    ];
  };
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
        of on its worker threads. Worth it on small VMs under a hypervisor CPU cap, where every
        handoff to another vCPU costs out of the same budget (about +10% on Oracle's E2.1.Micro).
        Read when the module loads.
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
    boot.extraModprobeConfig = lib.mkIf cfg.inlineCrypto "options melinoe-vpn inline_crypto=1";

    # Let applications on the far side of mel0 take socket buffers big enough for
    # 10G-class flows (iperf3 -w 16M, UDP_GRO receivers); 4 MiB overflowed at ~10 Gbit/s.
    boot.kernel.sysctl = {
      "net.core.rmem_max" = lib.mkDefault 33554432;
      "net.core.wmem_max" = lib.mkDefault 33554432;
      # A single flow over mel0 queues ~2 ms inside the tunnel under load; with the default
      # 4 MiB cap the sender spends ~a quarter of its time send-buffer limited (8 -> 9.9 Gbit/s).
      "net.ipv4.tcp_wmem" = lib.mkDefault "4096 16384 33554432";
    };

    assertions = lib.concatLists (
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
              endpoint == null || !isIpLiteral endpoint || lib.hasInfix "%" endpoint == melinoeLib.ip.isLinkLocal6 endpoint;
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
        afterInetSetup
        {
          description = "melnode control plane (liveness, path-vector routing, host integration)";
          after = [
            "melinoe-uplink-routes.service"
            "nftables.service"
          ];
          wants = [
            "melinoe-uplink-routes.service"
            "nftables.service"
          ];
          stopIfChanged = false;
          path = toolPath;
          serviceConfig = {
            ExecStart = "${package}/bin/melnode-cp -config ${controlPlaneConfig}";
            RuntimeDirectory = "melnode";
          };
        }
      ];

      melnode-helper = lib.mkMerge [
        service
        {
          description = "melnode helper (route advertisement, per-node policy routing)";
          after = [
            "melnode-cp.service"
            "nftables.service"
          ];
          wants = [ "melnode-cp.service" ];
          stopIfChanged = false;
          path = toolPath;
          serviceConfig.ExecStart = "${helperCmd} daemon";
        }
      ];
    };
  };
}
