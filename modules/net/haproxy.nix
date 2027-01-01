{
  config,
  lib,
  pkgs,
  melinoeLib,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.melinoe.haproxy;

  proxyHttp = 1080;
  proxyHttps = 1443;

  allowedSources = lib.concatStringsSep " " cfg.proxyProtocolSources;

  checkHosts = pkgs.writeText "haproxy-check-hosts.map" (
    lib.concatStrings (
      lib.mapAttrsToList (
        server: backend: "${server} ${backend.address}:${toString cfg.healthCheck.port}\n"
      ) cfg.backends
    )
  );

  frontends = [
    {
      name = "fe_http";
      port = 80;
      backend = "be_http";
    }
    {
      name = "fe_https";
      port = 443;
      backend = "be_https";
      tls = true;
    }
    {
      name = "fe_http_prxbp";
      port = 6080;
      backend = "be_http";
    }
    {
      name = "fe_https_prxbp";
      port = 6443;
      backend = "be_https";
      tls = true;
    }
    {
      name = "fe_proxy_http";
      port = proxyHttp;
      backend = "be_http";
      proxy = true;
    }
    {
      name = "fe_proxy_https";
      port = proxyHttps;
      backend = "be_https";
      proxy = true;
      tls = true;
    }
  ];

  renderFrontend =
    {
      name,
      port,
      backend,
      proxy ? false,
      tls ? false,
    }:
    lib.concatStringsSep "\n" (
      [
        "frontend ${name}"
        "    bind *:${toString port}"
      ]
      ++ lib.optionals proxy (
        [
          "    tcp-request connection reject if !{ src ${allowedSources} }"
          "    tcp-request connection expect-proxy layer4 if { src ${allowedSources} }"
        ]
        ++ lib.optional (
          cfg.proxyProtocolSources != [ ]
        ) "    tcp-request content set-log-level silent if { src ${allowedSources} }"
      )
      ++ lib.optionals tls [
        "    tcp-request inspect-delay 5s"
        "    tcp-request content accept if { req_ssl_hello_type 1 }"
      ]
      ++ lib.optionals tls (
        map (name: "    use_backend be_sni_${name} if { req_ssl_sni -i ${name} }") (
          lib.attrNames cfg.passthrough
        )
      )
      ++ [ "    default_backend ${backend}" ]
    );

  renderBackend =
    name: port:
    lib.concatStringsSep "\n" (
      [
        "backend ${name}"
        "    balance source"
        "    hash-type consistent"
        "    option httpchk"
        "    http-check send meth GET uri ${cfg.healthCheck.path} ver HTTP/1.1 hdr Host %[srv_name,map(${checkHosts})]"
        "    http-check expect rstring '\"status\"[[:space:]]*:[[:space:]]*\"OK\"'"
      ]
      ++ lib.mapAttrsToList (
        server: backend:
        "    server ${server} ${backend.address}:${toString port} send-proxy"
        + " check port ${toString cfg.healthCheck.port}"
        + " check-ssl verify none"
      ) cfg.backends
      ++ [ "    source ${config.melinoe.node.address}" ]
    );

  renderPassthrough =
    name: target:
    lib.concatStringsSep "\n" [
      "backend be_sni_${name}"
      "    source ${config.melinoe.node.address}"
      "    server ${name} ${target.address}:${toString target.port} send-proxy-v2"
    ];

  mailListeners = lib.optionals (cfg.mail.address != null) cfg.mail.ports;

  renderMail =
    port:
    let
      checked = lib.head mailListeners;
    in
    lib.concatStringsSep "\n" (
      [
        "listen mail_${toString port}"
        "    bind *:${toString port}"
        "    timeout client 35m"
        "    timeout server 35m"
      ]
      ++ lib.optional (port == 25) "    option smtpchk EHLO ${config.networking.hostName}"
      ++ [
        "    source ${config.melinoe.node.address}"
        "    server mail ${cfg.mail.address}:${toString (port + cfg.mail.proxyPortOffset)} send-proxy-v2 ${
              if port == checked then "check" else "track mail_${toString checked}/mail"
            }"
      ]
    );

  anycastServices =
    lib.optional (cfg.anycast.web != null && cfg.backends != { }) {
      interface = "vm-haproxy-web";
      address = cfg.anycast.web;
      proxies = [
        "be_http"
        "be_https"
      ];
      ports = map (frontend: frontend.port) frontends;
    }
    ++ lib.optional (cfg.anycast.mail != null && mailListeners != [ ]) {
      interface = "vm-haproxy-mail";
      address = cfg.anycast.mail;
      proxies = [ "mail_${toString (lib.head mailListeners)}" ];
      ports = mailListeners;
    };
in
{
  options.melinoe.haproxy = {
    enable = mkOption {
      type = types.bool;
      default = true;
    };
    backends = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            address = mkOption {
              type = types.str;
              description = "Address of the web node.";
            };
          };
        }
      );
      default = { };
      description = "Web nodes to balance across, by server name.";
    };
    passthrough = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            address = mkOption { type = types.str; };
            port = mkOption { type = types.port; };
          };
        }
      );
      default = { };
      description = "TLS connections handed untouched, with PROXY v2, to another service, by SNI host name.";
    };
    healthCheck = {
      port = mkOption {
        type = types.port;
        default = 81;
        description = "HTTPS port the health check API is served on.";
      };
      path = mkOption {
        type = types.str;
        default = "/api/";
        description = "Path whose JSON response must contain status OK.";
      };
    };
    mail = {
      address = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Address of the mail server, or null to not proxy mail.";
      };
      ports = mkOption {
        type = types.listOf types.port;
        default = [
          25
          465
          587
          993
          4190
        ];
        description = "Mail ports to listen on.";
      };
      proxyPortOffset = mkOption {
        type = types.int;
        default = 10000;
        description = "Added to a mail port to get the mail server's PROXY protocol port.";
      };
    };
    anycast = {
      web = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Address advertised into the mesh from vm-haproxy-web while a web backend is healthy, or null for none.";
      };
      mail = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Address advertised into the mesh from vm-haproxy-mail while the mail server is healthy, or null for none.";
      };
    };
    proxyProtocolSources = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        Upstream load balancers allowed to speak PROXY protocol. Connections
        proxied on behalf of one of these (their own health checks) aren't logged.
      '';
    };
  };

  config = lib.mkMerge [
    {
      melinoe.firewall.forwards = map (service: {
        inherit (service) address;
        tcp = service.ports;
      }) anycastServices;
    }
    (lib.mkIf cfg.enable {
      melinoe.firewall.openPorts.tcp = map (frontend: frontend.port) frontends ++ mailListeners;

      systemd.services.haproxy = melinoeLib.afterMeshAddress;

      systemd.services.melinoe-haproxy-anycast = lib.mkIf (anycastServices != [ ]) (
        lib.recursiveUpdate
          (melinoeLib.anycastService pkgs (
            [
              "--haproxy-socket"
              "/run/haproxy/haproxy.sock"
            ]
            ++ lib.concatMap (service: [
              "--service"
              "${service.interface}=${service.address}=${lib.concatStringsSep "," service.proxies}"
            ]) anycastServices
          ))
          {
            description = "Advertise HAProxy's anycast addresses while their backends are healthy";
            after = [
              "network-pre.target"
              "haproxy.service"
            ];
            serviceConfig = {
              User = config.services.haproxy.user;
              Group = config.services.haproxy.group;
            };
          }
      );

      services.haproxy = {
        enable = true;
        config = ''
          global
              log /dev/log local0
              log /dev/log local1 notice
              daemon
              maxconn 50000

          defaults
              log     global
              mode    tcp
              option  redispatch
              option  tcplog
              option  dontlognull
              timeout connect 5s
              timeout client  1m
              timeout server  1m
              default-server inter 3s fall 3 rise 2

          ${lib.concatMapStringsSep "\n\n" renderFrontend frontends}

          ${renderBackend "be_http" proxyHttp}

          ${renderBackend "be_https" proxyHttps}

          ${lib.concatStringsSep "\n\n" (lib.mapAttrsToList renderPassthrough cfg.passthrough)}

          ${lib.concatMapStringsSep "\n\n" renderMail mailListeners}
        '';
      };
    })
  ];
}
