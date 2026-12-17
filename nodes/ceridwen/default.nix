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
      device = "/dev/disk/by-id/wwn-0x500a075113b96dc6";
      externalMounts = {
        "/array" = {
          name = "array-2";
          label = "array-2";
          kind = "hdd";
          data = "raid10";
          metadata = "raid1c4";
          devices = [
            "/dev/disk/by-id/wwn-0x5000039598301788"
            "/dev/disk/by-id/wwn-0x5000039598304e74"
            "/dev/disk/by-id/wwn-0x50000395982beea4"
            "/dev/disk/by-id/wwn-0x500003932819a1f4"
            "/dev/disk/by-id/wwn-0x5000cca01d631c74"
            "/dev/disk/by-id/wwn-0x5000cca01d62f114"
            "/dev/disk/by-id/wwn-0x5000cca01d6316dc"
            "/dev/disk/by-id/wwn-0x5000cca01d631954"
          ];
        };
      };
    };

    uplinks = [
      {
        interfaces = [ "eno1" ];
        network = "ucc-vlan4";
        address = "130.95.13.235";
      }
    ];

    melnode.peers = {
      phaesyle = 1;
      benzaiten = 0;
      arke = 0;
      lachesis = 2;
      atropos = 2;
      morrigan = 4;
      satet = 0;
      nephthys = 0;
    };
  };
}
