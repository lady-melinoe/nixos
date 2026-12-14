{ config, lib, pkgs, ... }:
let
  playerctl = lib.getExe pkgs.playerctl;
  loginctl = "${pkgs.systemd}/bin/loginctl";
  qs = lib.getExe' config.programs.quickshell.package "qs";
  startLocked = "hyprctl eval 'hl.exec_cmd(\"mel-shell-start\")'";

  lockCommand = pkgs.writeShellScript "mel-lock" ''
    ${playerctl} -a pause &
    ${qs} ipc -c mel-shell call lock lock || ${startLocked}
  '';

  sleepLockCommand = pkgs.writeShellScript "mel-lock-sleep" ''
    ${playerctl} -a pause &
    ${qs} ipc -c mel-shell call lock lockNow || ${startLocked}
    for _ in $(seq 30); do
      case "$(${qs} ipc -c mel-shell call lock state 2>/dev/null)" in
        *secure*) exit 0 ;;
      esac
      sleep 0.1
    done
  '';
in
{
  services.hypridle = {
    enable = true;
    settings = {
      general = {
        lock_cmd = "${lockCommand}";
        before_sleep_cmd = "${sleepLockCommand}";
        ignore_dbus_inhibit = false;
        ignore_systemd_inhibit = false;
      };
      listener = [
        {
          timeout = 600;
          on-timeout = "${loginctl} lock-session";
        }
      ];
    };
  };
}
