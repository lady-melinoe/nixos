{ profiles, ... }:
{
  imports = [
    profiles.hw-oracle-vm
    profiles.efi-grub
    profiles.serial-grub
  ];

  melinoe = {
    banner.location = "Equinix ME1 Probably, Oracle Cloud";

    build.remote = [
      "nephthys"
      "ceridwen"
      "benzaiten"
      "satet"
    ];
    build.substituteFrom.lachesis = 30;

    disk.device = "/dev/disk/by-id/scsi-360dc7821ee1648ddb1ce69083424f7af";

    uplinks = [
      {
        interfaces = [ "ens3" ];
        network = "oracle-cloud";
      }
    ];

    melnode.peers = {
      phaesyle = 2;
      ceridwen = 2;
      benzaiten = 2;
      arke = 2;
      lachesis = 0;
      morrigan = 4;
      satet = 2;
      nephthys = 2;
    };
  };
}
