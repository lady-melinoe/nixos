{
  config,
  lib,
  pkgs,
  ...
}:
let
  mel-shell = pkgs.callPackage ./package.nix {
    optimize = if config.melinoe.mel-shell.debug then "Debug" else "ReleaseSafe";
  };
  bin = lib.getExe mel-shell;
  systemctl = "${pkgs.systemd}/bin/systemctl";
  busName = "xyz.melinoe.MelShell";
  cfg = config.melinoe.mel-shell;
  json = pkgs.formats.json { };

  ms =
    description: default:
    lib.mkOption {
      type = lib.types.ints.unsigned;
      inherit default description;
    };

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
  options.melinoe.mel-shell = {
    debug = lib.mkEnableOption "a debug build of mel-shell";

    lock.timing = {
      doors_close_ms = ms "Lock: how long the doors take to close." 1000;

      flash_peak_at_ms = ms "Unlock: when the glow reaches full brightness (t=0 is password accepted)." 280;
      flash_end_at_ms = ms "Unlock: when the glow has fully faded. Must be >= flash_peak_at_ms." 1600;
      doors_open_at_ms = ms "Unlock: when the doors start opening. Overlaps the glow fade if earlier than flash_end_at_ms." 1100;
      doors_open_ms = ms "Unlock: how long the doors take to open from fully closed." 2000;

      fail_rise_ms = ms "Failed auth: glow rise time." 220;
      fail_dim_ms = ms "Failed auth: glow fade time, after the rise." 1500;

      fingerprint_timeout_ms = ms "How long the fingerprint reader stays active after locking." 15000;
    };
  };

  config.home.packages = with pkgs; [
    mel-shell
    start
    restart
    iw
    impala
    bluetuith
    pulsemixer
  ];

  # Read by mel-shell at startup (see shell/src/Config.zig); changing it needs a restart, not a rebuild.
  config.xdg.configFile."mel-shell/config.json".source = json.generate "mel-shell-config.json" {
    lock.timing = cfg.lock.timing;
  };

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
