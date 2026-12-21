{
  melinoe.cluster.vms = {
    npm = {
      ip = "198.18.1.1";
    };
    npmalt = {
      ip = "198.18.1.2";
    };
    homepage = {
      ip = "198.18.1.5";
      hostAccess.tcp = [ 61208 ];
    };
    "1710pack" = {
      ip = "198.18.1.8";
      tcp = [ 25565 ];
      udp = [ 25565 ];
    };
    drasl = {
      ip = "198.18.1.11";
      tcp = [ 57843 ];
      udp = [ 57843 ];
    };
    stash = {
      ip = "198.18.1.16";
      outboundVia = "phaesyle";
    };
    play = {
      ip = "198.18.1.20";
      tcp = [ 8080 ];
      udp = [ 8080 ];
      outboundVia = "phaesyle";
    };
    dadbridge = {
      ip = "198.18.4.0/24";
      udp = [ 51821 ];
    };
    mailv2 = {
      ip = "198.18.1.21";
      tcp = [
        25
        465
        993
        4190
      ];
    };
  };
}
