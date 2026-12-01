{
  melinoe.cluster.externalNetworks = {
    oracle-cloud = {
      subnet = "198.19.1.0/24";
      gateway = "198.19.1.1";
    };
    ucc-vlan4 = {
      subnet = "130.95.13.128/25";
      gateway = "130.95.13.129";
      routes = [ "130.95.13.0/24" ];
    };
    binarylane = {
      subnet = "103.249.239.0/24";
      gateway = "103.249.239.1";
    };
  };
}
