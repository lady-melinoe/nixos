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
          data = "raid10";
          metadata = "raid1c4";
          devices = [
            "/dev/disk/by-id/wwn-0x50000395982bbffc"
            "/dev/disk/by-id/wwn-0x50000395982bf424"
            "/dev/disk/by-id/wwn-0x50000395982bb6e4"
            "/dev/disk/by-id/wwn-0x5000039598304d94"
            "/dev/disk/by-id/wwn-0x5000cca01d631c94"
            "/dev/disk/by-id/wwn-0x5000cca01d631b08"
            "/dev/disk/by-id/wwn-0x5000cca01d62e364"
            "/dev/disk/by-id/wwn-0x5000cca01d6303a8"
          ];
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
