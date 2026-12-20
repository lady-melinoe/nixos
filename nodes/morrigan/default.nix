{ inputs, ... }:
{
  imports = [
    inputs.lanzaboote.nixosModules.lanzaboote
    inputs.mel-shell.nixosModules.default
    ./gui.nix
    ./fingerprint.nix
    ./hardware.nix
    ./overlays.nix
  ];

  melinoe.mel-shell.fingerprint.enable = true;
  melinoe.banner = {
    hardware = "Lenovo Yoga 14ARB7";
    location = "???";
  };

  systemd.services.plymouth-quit.after = [
    "hypr-session.service"
    "tty-login.service"
  ];

  melinoe = {
    home = [
      ../../home/melinoe
      inputs.mel-shell.homeModules.default
      (
        { pkgs, ... }:
        let
          term = cmd: "${pkgs.ghostty}/bin/ghostty --command=${cmd}";
        in
        {
          melinoe.mel-shell = {
            lock.fingerprint.enable = true;
            commands = {
              network = term "${pkgs.impala}/bin/impala";
              bluetooth = term "${pkgs.bluetuith}/bin/bluetuith";
              audio = term "${pkgs.pulsemixer}/bin/pulsemixer";
              system_monitor = term "${pkgs.btop}/bin/btop";
            };
          };
        }
      )
    ];

    disk = {
      device = "/dev/disk/by-id/nvme-CT2000P3PSSD8_2345E88426AC";
      efiSize = "4G";
      rootName = "nixroot";
      rootSize = "900G";
      swapSize = "32G";
      extraPartitions.oldroot = {
        name = "voidroot";
        size = "100%";
        content = {
          type = "btrfs";
          mountpoint = "/btrfs-voidroot";
          mountOptions = [
            "defaults"
            "subvolid=5"
            "compress-force=zstd:2"
            "ssd"
            "discard=async"
            "space_cache=v2"
          ];
          subvolumes = {
            "/@root" = { };
            "/@home" = { };
            "/@old-stuff" = { };
            "/@swap" = { };
          };
        };
      };
    };

    incus.enable = false;
    update.remote = false;
    haproxy.enable = false;
    build.remote = [
      "nephthys"
      "satet"
      "ceridwen"
      "benzaiten"
    ];

    uplinks = [
      {
        interfaces = [ "wlan0" ];
        dhcp = true;
        wifi = true;
      }
    ];

    melnode.peers = {
      phaesyle = 4;
      ceridwen = 4;
      arke = 4;
      atropos = 4;
    };
  };

  networking.hosts."0.0.0.0" = [
    "paradise-s1.battleye.com"
    "test-s1.battleye.com"
    "paradiseenhanced-s1.battleye.com"
  ];
}
