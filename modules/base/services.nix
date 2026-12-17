{
  config,
  pkgs,
  melinoeLib,
  ...
}:
{
  services.chrony = {
    enable = true;
    servers = map (n: "${toString n}.au.pool.ntp.org") [
      0
      1
      2
      3
    ];
  };

  services.iperf3.enable = true;
  melinoe.firewall.meshPorts = {
    tcp = [
      5201
      61208
    ];
    udp = [ 5201 ];
  };
  services.glances = {
    enable = true;
    package = pkgs.glances.overridePythonAttrs { doCheck = false; };
    port = 61208;
    extraArgs = [
      "--webserver"
      "-B"
      config.melinoe.node.address
    ];
  };
  systemd.services.glances = melinoeLib.afterMeshAddress;
}
