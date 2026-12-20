{ modulesPath, ... }:
{
  imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

  services.qemuGuest.enable = true;

  boot.initrd.availableKernelModules = [
    "ata_piix"
    "uhci_hcd"
    "virtio_pci"
    "sr_mod"
    "virtio_blk"
  ];
  melinoe.banner.hardware = "Virtual Machine";
  melinoe.plymouth.enable = true;
  boot.initrd.kernelModules = [ "virtio_gpu" ];
}
