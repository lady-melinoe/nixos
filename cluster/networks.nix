{
  melinoe.cluster.externalNetworks = {
    oracle-cloud = {
      subnet = "198.19.1.0/24";
      gateway = "198.19.1.1";
      # The VCN carries 9000 within it.
      mtu = 9000;
    };
    ucc-vlan4 = {
      subnet = "130.95.13.128/25";
      gateway = "130.95.13.129";
      routes = [ "130.95.13.0/24" ];
      # Reachable from the UCC hosts themselves only; not advertised into the mesh.
      localRoutes = [
        "192.168.24.0/22"
        "192.168.28.0/22"
      ];
      # Jumbo within UCC (incl. the rest of the /24 via .129); internet stays 1500.
      mtu = 9000;
    };
    binarylane = {
      subnet = "103.249.239.0/24";
      gateway = "103.249.239.1";
    };
  };
}
