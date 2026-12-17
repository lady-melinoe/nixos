{ profiles, ... }:
{
  imports = [
    profiles.hw-supermicro
    profiles.bios-grub
    profiles.site-ucc
  ];

  melinoe = {
    disk = {
      device = [
        {
          path = "/dev/disk/by-id/wwn-0x5000cca216ea6b9c";
          kind = "hdd";
        }
        {
          path = "/dev/disk/by-id/wwn-0x5000c5002eafa369";
          kind = "hdd";
        }
        {
          path = "/dev/disk/by-id/wwn-0x5000cca216ea3db0";
          kind = "hdd";
        }
      ];
      boot = "bios";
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
