{ pkgs, ... }:
{
  boot.initrd.availableKernelModules = [
    "ehci_pci"
    "ahci"
    "mpt3sas"
    "sd_mod"
  ];
  melinoe.banner.hardware = "IBM System x3550 M4";
  melinoe.plymouth.enable = true;
  boot.initrd.kernelModules = [ "mgag200" ];
  boot.kernelModules = [ "kvm-intel" ];
  hardware.cpu.intel.updateMicrocode = true;

  environment.systemPackages = with pkgs; [
    ipmitool
    ipmiutil
  ];
}
