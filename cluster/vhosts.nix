{
  melinoe.cluster.vhosts = {
    ariadne = {
      vip = "198.19.253.1";
      pip = "192.168.2.132";
      via = "ucc-vlan4";
    };
    nephthys-mgmt = {
      vip = "198.19.253.2";
      pip = "192.168.2.232";
      via = "ucc-vlan4";
    };
    satet-mgmt = {
      vip = "198.19.253.3";
      pip = "192.168.2.233";
      via = "ucc-vlan4";
    };
  };
}
