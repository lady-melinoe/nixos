{ profiles, ... }:
{
  imports = [
    profiles.hw-supermicro
    profiles.bios-grub
    profiles.site-ucc
  ];

  boot.loader.grub.devices = [
    "/dev/disk/by-id/wwn-0x5000cca216ea6b9c"
    "/dev/disk/by-id/wwn-0x5000c5002eafa369"
    "/dev/disk/by-id/wwn-0x5000cca216ea3db0"
  ];

  melinoe = {
    disk = {
      device = null;
      boot = "bios";
      externalMounts = {
        "/" = {
          name = "root";
          label = "array";
          subvolume = "@root";
        };
        "/home" = {
          label = "array";
          subvolume = "@home";
        };
        "/btrfs" = {
          label = "array";
          options = [ "subvolid=5" ];
        };
        "/array" = {
          label = "array";
          subvolume = "@array";
        };
        "/nix" = {
          label = "array";
          subvolume = "@nix";
          options = [ "noatime" ];
        };
      };
    };

    uplinks = [
      {
        interfaces = [ "enp2s0f0" ];
        network = "ucc-vlan4";
        address = "130.95.13.233";
      }
    ];

    melnode.peers = {
      phaesyle = 1;
      ceridwen = 0;
      benzaiten = 0;
      arke = 0;
      lachesis = 2;
      atropos = 2;
      nephthys = 0;
    };
  };
}
