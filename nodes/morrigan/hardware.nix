{ pkgs, ... }:
{
  boot.initrd.availableKernelModules = [
    "nvme"
    "xhci_pci"
    "thunderbolt"
    "usb_storage"
    "uas"
    "sd_mod"
  ];
  boot.kernelModules = [
    "kvm-amd"
    "i2c-dev"
    "hid-sony"
    "hid-playstation"
  ];

  melinoe.plymouth.enable = true;
  boot.initrd.kernelModules = [ "amdgpu" ];

  hardware.enableRedistributableFirmware = true;
  hardware.cpu.amd.updateMicrocode = true;
  hardware.graphics = {
    enable = true;
    enable32Bit = true;
  };
  users.extraGroups.input.members = [ "melinoe" ];

  boot.loader = {
    grub.enable = false;
    systemd-boot.enable = false;
    efi.efiSysMountPoint = "/boot/efi";
  };
  boot.lanzaboote = {
    enable = true;
    pkiBundle = "/var/lib/sbctl";
  };
  environment.systemPackages = [ pkgs.sbctl ];
  hardware.steam-hardware.enable = true;
  hardware.xone.enable = false;
  melinoe.workarounds.xone = {
    input = "nixpkgs-kernel";
    rev = "c4761e97a7a1219b83355ea42658cecc5f6d9b40";
    reason = "xone 0.5.8 does not build on Linux 7.4 (snd_card_free_on_error); set hardware.xone.enable back to true";
  };
  services.tlp = {
    enable = true;
    settings = {
      STOP_CHARGE_THRESH_BAT0 = "1"; # Lenovo conservation mode
      DEVICES_TO_ENABLE_ON_STARTUP = "wifi bluetooth";
    };
  };
}
