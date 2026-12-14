{ config, lib, pkgs, ... }:
let
  mel-shell = pkgs.callPackage ./package.nix {
    optimize = if config.melinoe.mel-shell.debug then "Debug" else "ReleaseSafe";
  };
  bin = lib.getExe mel-shell;
  systemctl = "${pkgs.systemd}/bin/systemctl";
  busName = "xyz.melinoe.MelShell";

  start = pkgs.writeShellScriptBin "mel-shell-start" ''
    ${pkgs.dbus}/bin/dbus-update-activation-environment --systemd WAYLAND_DISPLAY HYPRLAND_INSTANCE_SIGNATURE XDG_CURRENT_DESKTOP
    exec ${bin} lockImmediate
  '';

  restart = pkgs.writeShellScriptBin "mel-shell-restart" ''
    ${bin} lockImmediate
    sleep 1
    exec ${systemctl} --user restart mel-shell.service
  '';
in
{
  options.melinoe.mel-shell.debug = lib.mkEnableOption "a debug build of mel-shell";

  config.home.packages = with pkgs; [
    mel-shell
    start
    restart
    iw
    impala
    bluetuith
    pulsemixer
  ];

  config.systemd.user.services.mel-shell = {
    Unit = {
      Description = "mel-shell";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
    };
    Service = {
      Type = "dbus";
      BusName = busName;
      ExecStart = "${bin} run ${../../../../../assets/splash.png}";
      Restart = "on-failure";
      RestartSec = 1;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  config.xdg.dataFile."dbus-1/services/${busName}.service".text = ''
    [D-BUS Service]
    Name=${busName}
    Exec=${pkgs.coreutils}/bin/false
    SystemdService=mel-shell.service
  '';
}
