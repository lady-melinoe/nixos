{ config, lib, pkgs, ... }:
let
  qs = lib.getExe' config.programs.quickshell.package "qs";

  start = pkgs.writeShellScriptBin "mel-shell-start" ''
    MEL_SHELL_LOCKED=1 exec ${qs} -c mel-shell -n
  '';

  restart = pkgs.writeShellScriptBin "mel-shell-restart" ''
    if ${qs} ipc -c mel-shell call lock lockNow 2>/dev/null; then
      for _ in $(seq 30); do
        case "$(${qs} ipc -c mel-shell call lock state)" in
          *secure*) break ;;
        esac
        sleep 0.1
      done
    fi
    ${qs} kill -c mel-shell >/dev/null 2>&1
    for _ in $(seq 30); do
      ${qs} ipc -c mel-shell call lock state >/dev/null 2>&1 || break
      sleep 0.1
    done
    exec ${lib.getExe start}
  '';
in
{
  programs.quickshell = {
    enable = true;
    configs.mel-shell = ./qml;
    activeConfig = "mel-shell";
    systemd.enable = false;
  };

  home.packages = with pkgs; [
    start
    restart
    iw
    impala
    bluetuith
    pulsemixer
  ];
}
