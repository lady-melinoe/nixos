{ config, ... }:
{
  melinoe.haproxy = {
    backends = {
      nginx1 = {
        address = config.melinoe.cluster.vms.npm.address;
      };
      nginx2 = {
        address = config.melinoe.cluster.vms.npmalt.address;
      };
    };
    mail.address = config.melinoe.cluster.vms.mailv2.address;
    anycast = {
      web = "198.18.254.1";
      mail = "198.18.254.2";
    };
    proxyProtocolSources = [ "192.168.11.2" ];
  };
}
