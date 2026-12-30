{ config, lib, ... }:
{
  services.resolved = {
    enable = true;
    settings.Resolve.FallbackDns = [ ];
  };

  melinoe.firewall.nodePorts.udp = [ 5353 ]; # mDNS

  networking = {
    nameservers = [
      "9.9.9.11"
      "149.112.112.11"
      "9.9.9.9"
      "149.112.112.112"
      "1.1.1.1"
      "1.0.0.1"
    ];
    domain = "infra.melinoe.xyz";
    hosts = {
      "127.0.0.2" = lib.mkForce [ ];
      ${config.melinoe.node.address} = [
        config.networking.fqdn
        config.networking.hostName
      ];
    };
    search = [
      "intra.melinoe.xyz"
      "infra.melinoe.xyz"
      "ucc.asn.au"
    ];
  };
}
