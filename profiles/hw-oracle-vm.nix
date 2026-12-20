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
  ];
  boot.kernelModules = [ "kvm-amd" ];
  boot.kernelParams = [ "nr_cpus=1" ];

  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="net", DRIVERS=="virtio_net", ATTR{napi_defer_hard_irqs}="2", ATTR{gro_flush_timeout}="50000"
  '';

  melinoe.melnode.inlineCrypto = true;
  melinoe.banner.hardware = "Oracle VM.Standard.E2.1.Micro";
}
