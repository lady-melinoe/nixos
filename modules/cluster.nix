{
  config,
  lib,
  melinoeLib,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.melinoe.cluster;

  nodeModule =
    { name, config, ... }:
    {
      options = {
        id = mkOption {
          type = types.ints.between 1 254;
          description = "Unique id; selects the node's address in networks.nodes and its policy-routing table.";
        };
        pubkey = mkOption {
          type = types.str;
          description = "Base64 Curve25519 public key, same format as a WireGuard key.";
        };
        endpoint = mkOption {
          type = types.coercedTo (types.nullOr types.str) (default: { inherit default; }) (
            types.submodule {
              freeformType = types.attrsOf types.str;
              options.default = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "IP literal other nodes dial. Null for nodes that only dial out.";
              };
            }
          );
          default = { };
          description = "Addresses other nodes dial: default, plus one per external network for nodes on that network. A bare string sets default.";
        };
        sshStore.enable = mkOption {
          type = types.bool;
          default = config.buildServer.enable;
          defaultText = lib.literalExpression "buildServer.enable";
          description = "Serve this node's store over ssh-ng to nodes that list it in melinoe.build.substituteFrom. Logs in as buildServer.sshUser at buildServer.hostName, but without trusted-user rights unless buildServer.enable is set.";
        };
        buildServer = mkOption {
          default = { };
          description = "Offer this node as a remote builder.";
          type = types.submodule {
            options = {
              enable = mkOption {
                type = types.bool;
                default = false;
              };
              hostName = mkOption {
                type = types.str;
                default = "${name}.infra.melinoe.xyz";
              };
              publicHostCA = mkOption {
                type = types.str;
                default = "@cert-authority ${lib.concatStringsSep "," cfg.ssh.builderHostPatterns}, ${cfg.ssh.hostCA} SSH Host CA";
              };
              sshUser = mkOption {
                type = types.str;
                default = "remotebuild";
              };
              system = mkOption {
                type = types.str;
                default = "x86_64-linux";
              };
              supportedFeatures = mkOption {
                type = types.listOf types.str;
                default = [
                  "nixos-test"
                  "big-parallel"
                  "kvm"
                ];
              };
            };
          };
        };
      };
    };

  vmModule =
    { name, config, ... }:
    {
      options = {
        iface = mkOption {
          type = types.str;
          default = "vm-${name}";
        };
        ip = mkOption {
          type = types.str;
          description = "Address of the VM, or CIDR for a VM that bridges a whole subnet.";
        };
        address = mkOption {
          type = types.str;
          readOnly = true;
          default = lib.head (lib.splitString "/" config.ip);
        };
        source = mkOption {
          type = types.str;
          readOnly = true;
          default = if lib.hasInfix "/" config.ip then config.ip else "${config.ip}/32";
        };
        tcp = mkOption {
          type = types.listOf types.port;
          default = [ ];
          description = "TCP ports forwarded to this VM.";
        };
        udp = mkOption {
          type = types.listOf types.port;
          default = [ ];
          description = "UDP ports forwarded to this VM.";
        };
        outboundVia = mkOption {
          type = types.nullOr (types.enum (lib.attrNames cfg.nodes));
          default = null;
          description = "Node this VM's outbound traffic leaves the mesh through.";
        };
        hostAccess = melinoeLib.mkAccessRuleOption "Ports and protocols this VM may reach on any node itself.";
        outboundDropIP = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "Addresses and CIDRs this VM may not reach.";
        };
        outboundAllowOnlyIP = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "If non-empty, the only addresses and CIDRs this VM may reach.";
        };
      };
    };

  vhostModule = {
    options = {
      vip = mkOption {
        type = types.str;
        description = "Address the host is reached at from the mesh.";
      };
      pip = mkOption {
        type = types.str;
        description = "The host's real address, reachable through the external network.";
      };
      via = mkOption {
        type = types.enum (lib.attrNames cfg.externalNetworks);
        description = "External network the host is reached through; every node with an uplink on it translates vip to pip.";
      };
      advertise = mkOption {
        type = types.bool;
        default = true;
        description = "Advertise vip into the mesh from those nodes, so every node can reach it.";
      };
    };
  };

  externalNetworkModule = {
    options = {
      subnet = mkOption {
        type = types.str;
        description = "The network's subnet, in CIDR form; uplinks on it take their prefix length from it.";
      };
      gateway = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Default gateway for uplinks on this network.";
      };
      routes = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Prefixes reachable through this network, advertised into the mesh by every node with an uplink on it. With a jumbo mtu, primary uplinks also route them via the gateway at that MTU.";
      };
      localRoutes = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "192.168.24.0/22" ];
        description = "Prefixes that primary uplinks on this network route via its gateway (at the uplink's MTU), without advertising them into the mesh.";
      };
      mtu = mkOption {
        type = types.nullOr (types.ints.between 1280 65535);
        default = null;
        example = 9000;
        description = "MTU within the network's subnet, when it is larger than the internet's (jumbo frames). Uplinks on it take it; their default route stays at 1500.";
      };
    };
  };
in
{
  options.melinoe.cluster = {
    networks = {
      nodes = mkOption {
        type = types.str;
        default = "198.18.0.0/24";
        description = "Range node addresses are drawn from.";
      };
      mesh = mkOption {
        type = types.str;
        default = "198.18.0.0/16";
        description = "Everything reachable over the mesh: nodes, containers and VMs.";
      };
    };

    externalNetworks = mkOption {
      type = types.attrsOf (types.submodule externalNetworkModule);
      default = { };
      description = "Networks outside the mesh that nodes' uplinks are attached to.";
    };

    nodes = mkOption {
      type = types.attrsOf (types.submodule nodeModule);
      default = { };
    };

    vhosts = mkOption {
      type = types.attrsOf (types.submodule vhostModule);
      default = { };
      description = "Hosts outside the mesh, given a mesh address that nodes on their network translate to their real one.";
    };

    vms = mkOption {
      type = types.attrsOf (types.submodule vmModule);
      default = { };
      description = "Incus guests; drives interface setup, forwarding and the firewall.";
    };

    ssh = {
      userCA = mkOption { type = types.str; };
      hostCertPath = mkOption {
        type = types.str;
        default = "/etc/ssh/ssh_host_ed25519_key-cert.pub";
        description = "Where each node keeps its host certificate; mel-ssh-provision writes it there.";
      };
      hostCA = mkOption {
        type = types.str;
        description = "Host CA public key, without a comment.";
      };
      hostPatterns = mkOption {
        type = types.listOf types.str;
        description = "Host patterns the host CA is trusted for.";
      };
      builderHostPatterns = mkOption {
        type = types.listOf types.str;
        description = "Host patterns the host CA is trusted for when connecting to remote builders.";
      };
    };
  };

  config.assertions = [
    {
      assertion = !(cfg.externalNetworks ? default);
      message = "melinoe.cluster.externalNetworks: \"default\" is reserved for nodes' public endpoint.";
    }
  ]
  ++ lib.concatLists (
    lib.mapAttrsToList (
      name: node:
      map
        (network: {
          assertion = cfg.externalNetworks ? ${network};
          message = "melinoe.cluster.nodes.${name}.endpoint.${network}: no such external network.";
        })
        (
          lib.filter (
            key:
            !lib.elem key [
              "default"
              "_module"
            ]
          ) (lib.attrNames node.endpoint)
        )
    ) cfg.nodes
  )
  ++ lib.concatLists (
    lib.mapAttrsToList (
      name: network:
      map
        (endpoint: {
          assertion = melinoeLib.ip.inSubnet network.subnet endpoint;
          message = "melinoe.cluster.nodes: an endpoint on ${name} (${endpoint}) is outside its subnet ${network.subnet}.";
        })
        (
          lib.filter (endpoint: !melinoeLib.ip.isLinkLocal6 endpoint) (
            lib.concatMap (node: lib.optional (node.endpoint ? ${name}) node.endpoint.${name}) (
              lib.attrValues cfg.nodes
            )
          )
        )
    ) cfg.externalNetworks
  );
}
