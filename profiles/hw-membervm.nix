{ modulesPath, ... }:
{
  imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

  services.qemuGuest.enable = true;

  boot.initrd.availableKernelModules = [
    "ata_piix"
    "uhci_hcd"
    "virtio_pci"
    "virtio_scsi"
    "sd_mod"
    "sr_mod"
  ];
  melinoe.banner.hardware = "Virtual Machine";
  melinoe.plymouth.enable = true;
  boot.initrd.kernelModules = [ "bochs" ];
}
