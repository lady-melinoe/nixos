{ config, pkgs, ... }:
{
  programs.quickshell = {
    enable = true;
    configs.bar = ./qml;
    activeConfig = "bar";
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
