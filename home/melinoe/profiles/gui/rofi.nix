{
  config,
  lib,
  pkgs,
  ...
}:
{
  melinoe.mel-shell.commands.launcher = "${lib.getExe pkgs.killall} rofi || ${lib.getExe config.programs.rofi.package} -show drun";

  programs.rofi = {
    enable = true;
    settings = {
      show-icons = true;
      display-drun = "";
      disable-history = false;
    };
    theme = ./rofi/dracula.rasi;
  };
}
