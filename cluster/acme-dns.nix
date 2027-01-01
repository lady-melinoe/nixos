{
  melinoe.acmeDns = {
    host = "phaesyle";
    domain = "acme-dns.melinoe.xyz";
    nameservers = [
      "ns1.melinoe.net"
      "ns2.melinoe.net"
    ];
    addresses = [ "103.249.239.233" ];
    hostmaster = "hostmaster.melinoe.net";
    alert = {
      to = "freya@melinoe.net";
      from = "acme-dns@melinoe.xyz";
    };
  };
}
