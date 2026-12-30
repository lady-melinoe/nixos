{ profiles, ... }:
{
  imports = [
    profiles.hw-binarylane-vm
    profiles.efi-grub
  ];

  melinoe = {
    banner.location = "NextDC P1, Binary Lane Cloud";

    build.remote = [
      "nephthys"
      "ceridwen"
      "benzaiten"
      "satet"
    ];

    disk.device = "/dev/vda";

    knot.enable = true;

    uplinks = [
      {
        interfaces = [ "ens3" ];
        network = "binarylane";
        address = "103.249.239.233";
      }
    ];

    melnode.peers = {
      ceridwen = 1;
      benzaiten = 1;
      arke = 1;
      lachesis = 2;
      atropos = 2;
      morrigan = 4;
      satet = 1;
      nephthys = 1;
    };
  };
}
