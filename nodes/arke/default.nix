{ profiles, ... }:
{
  imports = [
    profiles.hw-membervm
    profiles.efi-grub
    profiles.site-ucc
  ];

  melinoe = {
    banner.location = "UCC Machine Room, UCC Proxmox Cluster";

    build.remote = [
      "nephthys"
      "ceridwen"
      "benzaiten"
      "satet"
    ];

    disk.device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";

    uplinks = [
      {
        interfaces = [ "ens18" ];
        network = "ucc-vlan4";
        address = "130.95.13.236";
      }
    ];

    melnode.peers = {
      phaesyle = 1;
      ceridwen = 0;
      benzaiten = 0;
      lachesis = 2;
      atropos = 2;
      morrigan = 4;
      satet = 0;
      nephthys = 0;
    };
  };
}
