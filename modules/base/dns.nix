{
  config,
  lib,
  pkgs,
  ...
}:
let
  listen = "127.0.0.53";
  cacheListen = "127.0.0.54";
  uccDomains = [
    "ucc.asn.au"
    "ucc.gu.uwa.edu.au"
    "ucc.au"
    "universitycomputer.club"
  ];
  uccServers = [
    "130.95.13.2"
    "130.95.13.1"
  ];
  serversFor = servers: map (domain: map (server: "server=/${domain}/${server}") servers) uccDomains;
  vpnServers = pkgs.writeText "ucc-dns-servers" (
    lib.concatLines (lib.flatten (serversFor (uccServers ++ config.networking.nameservers)))
  );
  activeServers = "/run/melinoe-dns/servers";
  setServers =
    source:
    pkgs.writeShellScript "melinoe-ucc-dns" ''
      ${pkgs.coreutils}/bin/cat ${source} > ${activeServers}
      ${config.systemd.package}/bin/systemctl try-reload-or-restart --no-block dnsmasq.service
    '';
  cacheConfig = pkgs.writeText "dnsmasq-cache.conf" (
    lib.concatLines (
      [
        "listen-address=${cacheListen}"
        "bind-interfaces"
        "no-resolv"
        "strict-order"
      ]
      ++ map (server: "server=${server}") config.networking.nameservers
    )
  );
in
{
  services.resolved.enable = false;
  networking.resolvconf = {
    enable = true;
    extraConfig = "name_servers='${listen}'";
    extraOptions = [
      "timeout:1"
      "attempts:5"
    ];
  };

  services.dnsmasq = {
    enable = true;
    resolveLocalQueries = false;
    settings = {
      listen-address = listen;
      bind-interfaces = true;
      no-resolv = true;
      strict-order = true;
      cache-size = 0;
      server = [ cacheListen ];
      servers-file = activeServers;
    };
  };

  systemd.services.melinoe-dns-cache = {
    description = "Caching resolver for everything except UCC domains while the mesh is up";
    before = [ "dnsmasq.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = "${lib.getExe config.services.dnsmasq.package} -k --user=dnsmasq --pid-file= -C ${cacheConfig}";
      Restart = "on-failure";
    };
  };

  systemd.tmpfiles.rules = [ "f ${activeServers} 0644 root root -" ];

  systemd.services.melinoe-ucc-dns = lib.mkIf config.melinoe.melnode.enable {
    description = "Prefer UCC's resolvers for UCC domains while the mesh is up";
    bindsTo = [ "melnode-cp.service" ];
    after = [ "melnode-cp.service" ];
    wantedBy = [ "melnode-cp.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = setServers vpnServers;
      ExecStop = setServers "/dev/null";
    };
  };

  melinoe.firewall.nodePorts.udp = [ 5353 ]; # mDNS

  networking = {
    nameservers = [
      "9.9.9.9"
      "149.112.112.112"
      "1.1.1.2"
      "1.0.0.2"
    ];
    search = [
      "infra.melinoe.xyz"
      "ucc.asn.au"
    ];
    domain = "infra.melinoe.xyz";
    hosts = {
      "127.0.0.2" = lib.mkForce [ ];
      ${config.melinoe.node.address} = [
        config.networking.fqdn
        config.networking.hostName
      ];
    };
  };
}
