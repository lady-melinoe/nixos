{ profiles, ... }:
{
  imports = [
    profiles.hw-supermicro
    profiles.bios-grub
    profiles.site-ucc
  ];

  melinoe = {
    banner.hardware = "Supermicro H8QG6";

    disk = {
      device = [
        {
          path = "/dev/disk/by-id/wwn-0x5000c50057b8606b";
          kind = "hdd";
        }
        {
          path = "/dev/disk/by-id/wwn-0x50014ee2b9d887dd";
          kind = "hdd";
        }
        {
          path = "/dev/disk/by-id/wwn-0x50014ee207be08f0";
          kind = "hdd";
        }
      ];
      boot = "bios";
    };

    uplinks = [
      {
        interfaces = [ "enp2s0f0" ];
        network = "ucc-vlan4";
        address = "130.95.13.232";
      }
    ];

    melnode.peers = {
      phaesyle = 1;
      ceridwen = 0;
      benzaiten = 0;
      arke = 0;
      lachesis = 2;
      atropos = 2;
      satet = 0;
    };
  };
}
