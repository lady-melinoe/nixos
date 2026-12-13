{ config, pkgs, ... }:
{
  programs.quickshell = {
    enable = true;
    configs.mel-shell = ./qml;
    activeConfig = "mel-shell";
    systemd.enable = true;
  };

  systemd.user.services.quickshell.Unit = {
    PartOf = [ config.programs.quickshell.systemd.target ];
    ConditionEnvironment = "WAYLAND_DISPLAY";
  };

  home.packages = with pkgs; [
    iw
    impala
    bluetuith
    pulsemixer
  ];
}
