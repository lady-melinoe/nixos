{
  config,
  lib,
  pkgs,
  melinoeLib,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.melinoe.acmeDns;
  self = config.networking.hostName;

  enabled = cfg.host == self;
  hosted = cfg.host != null;
  address = melinoeLib.ip.nodeAddress config.melinoe.cluster.networks.nodes config.melinoe.cluster.nodes.${cfg.host}.id;

  daemon = pkgs.writers.writePython3Bin "melinoe-acme-dns" {
    libraries = [
      pkgs.python3Packages.acme
      pkgs.python3Packages.cryptography
    ];
    doCheck = false;
  } (builtins.readFile ../../lib/acme-dns.py);

  accounts = pkgs.writeText "acme-dns-accounts.json" (
    builtins.toJSON (
      lib.mapAttrs (_: account: {
        inherit (account) subdomain allowfrom;
        password_sha256 = account.passwordSha256;
      }) cfg.accounts
    )
  );

  repeated = flag: values: lib.concatMap (value: [ flag value ]) values;

  arguments = [
    "--zone"
    cfg.domain
    "--accounts"
    "${accounts}"
    "--listen"
    "${address}:${toString cfg.port}"
    "--proxy-protocol"
    "0.0.0.0/0"
    "--knotc"
    "${config.services.knot.package}/bin/knotc"
    "--tls-domain"
    cfg.domain
    "--state-dir"
    "/var/lib/acme-dns"
    "--acme-directory"
    cfg.acmeDirectory
    "--hostmaster"
    cfg.hostmaster
  ]
  ++ repeated "--ns" cfg.nameservers
  ++ repeated "--address" cfg.addresses
  ++ lib.optionals (cfg.alert.to != null) [
    "--alert-to"
    cfg.alert.to
    "--alert-from"
    cfg.alert.from
    "--smtp-host"
    cfg.alert.smtpHost
    "--smtp-credentials"
    "%d/smtp"
  ];
in
{
  options.melinoe.acmeDns = {
    host = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Node that serves the acme-dns API. It must be the Knot primary.";
    };
    domain = mkOption {
      type = types.str;
      description = "Zone holding the challenge records, and the API's host name.";
    };
    port = mkOption {
      type = types.port;
      default = 8553;
      description = "Port the API listens on, behind HAProxy.";
    };
    nameservers = mkOption {
      type = types.listOf types.str;
      description = "NS records of the zone, the first being its SOA primary.";
    };
    addresses = mkOption {
      type = types.listOf types.str;
      description = "A records of the zone's apex, where clients reach the API.";
    };
    hostmaster = mkOption {
      type = types.str;
      description = "SOA contact of the zone, in domain name form.";
    };
    acmeDirectory = mkOption {
      type = types.str;
      default = "https://acme-v02.api.letsencrypt.org/directory";
      description = "ACME directory the API's own certificate is ordered from.";
    };
    accounts = mkOption {
      default = { };
      description = "Accounts allowed to set challenge records, by username.";
      type = types.attrsOf (
        types.submodule {
          options = {
            subdomain = mkOption { type = types.str; };
            passwordSha256 = mkOption { type = types.str; };
            allowfrom = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "Networks the account may be used from, or empty for any.";
            };
          };
        }
      );
    };
    alert = {
      to = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Address mailed when certificate renewal keeps failing.";
      };
      from = mkOption {
        type = types.str;
        description = "Sender of those mails; the SMTP account must be allowed to use it.";
      };
      smtpHost = mkOption {
        type = types.str;
        default = "smtp.melinoe.net";
      };
      credentialsFile = mkOption {
        type = types.str;
        default = "/etc/melinoe/acme-smtp.creds";
        description = "File holding user:password for the SMTP server, readable by root.";
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf hosted {
      melinoe.haproxy.passthrough.${cfg.domain} = {
        inherit address;
        inherit (cfg) port;
      };
    })
    (lib.mkIf enabled {
      assertions = [
        {
          assertion = config.melinoe.knot.primary == self;
          message = "melinoe.acmeDns.host must be the Knot primary.";
        }
      ];

      melinoe.firewall.nodePorts.tcp = [ cfg.port ];

      systemd.services.melinoe-acme-dns = lib.recursiveUpdate melinoeLib.afterMeshAddress {
        description = "acme-dns API writing challenge records into Knot";
        wantedBy = [ "multi-user.target" ];
        after = melinoeLib.afterMeshAddress.after ++ [ "knot.service" ];
        startLimitIntervalSec = 0;
        serviceConfig = {
          ExecStart = lib.escapeShellArgs ([ "${daemon}/bin/melinoe-acme-dns" ] ++ arguments);
          DynamicUser = true;
          SupplementaryGroups = [ "knot" ];
          StateDirectory = "acme-dns";
          StateDirectoryMode = "0700";
          LoadCredential = lib.optional (cfg.alert.to != null) "smtp:${cfg.alert.credentialsFile}";
          Restart = "always";
          RestartSec = 5;
        };
      };
    })
  ];
}
