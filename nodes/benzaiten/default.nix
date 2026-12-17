{ profiles, ... }:
{
  imports = [
    profiles.hw-ibm-x3550-m4
    profiles.efi-grub
    profiles.serial-getty
    profiles.site-ucc
  ];

  melinoe = {
    disk = {
      device = "/dev/disk/by-id/wwn-0x5002538d40b108e2";
      externalMounts = {
        "/array" = {
          name = "array-1";
          label = "array-1";
          kind = "hdd";
        };
      };
    };

    uplinks = [
      {
        interfaces = [ "eno1" ];
        network = "ucc-vlan4";
        address = "130.95.13.234";
      }
    ];

    melnode.peers = {
      phaesyle = 1;
      ceridwen = 0;
      arke = 0;
      lachesis = 2;
      atropos = 2;
      satet = 0;
      nephthys = 0;
    };
  };
}
