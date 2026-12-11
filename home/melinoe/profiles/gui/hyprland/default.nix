{
  config,
  lib,
  pkgs,
  ...
}:
let
  hyprmoncfg = pkgs.hyprmoncfg.overrideAttrs (finalAttrs: _: {
    version = "1.30.5";
    src = pkgs.fetchFromGitHub {
      owner = "crmne";
      repo = "hyprmoncfg";
      tag = "v${finalAttrs.version}";
      hash = "sha256-FgPG9IWedtPDcPnUX5TsYVPuE8O54tuPPqQ+V/aDGrg=";
    };
    vendorHash = "sha256-5Iihn5N/W0FYJi2R+7HSWkn7ua2o2iFi06+e8HKti+A=";
  });

  wvkbd = pkgs.wvkbd.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      cp ${./wvkbd/layout.melinoe.h} layout.melinoe.h
      cp ${./wvkbd/config.melinoe.h} config.melinoe.h
      cp keymap.deskintl.h keymap.melinoe.h
    '';
    postInstall = (old.postInstall or "") + ''
      make $installFlags LAYOUT=deskintl install
      make $installFlags LAYOUT=melinoe install
    '';
  });
in
{
  imports = [ ./lock.nix ];

  assertions = [
    {
      assertion = builtins.all (pkg: builtins.elem pkg config.home.packages) [
        pkgs.librewolf
        pkgs.rofi
      ];
      message = "hyprland: librewolf and rofi are launched by the binds and must stay in home.packages (see ../packages.nix)";
    }
  ];

  home.packages = with pkgs; [
    gtk3
    psmisc
    wl-clipboard
    playerctl
    brightnessctl
    activate-linux
    wvkbd
    hyprmoncfg

    qt6Packages.qt6ct
    dracula-theme
  ];

  home.pointerCursor = {
    enable = true;
    name = "Adwaita";
    package = pkgs.adwaita-icon-theme;
    size = 24;
    hyprcursor.enable = true;
    dotIcons.enable = false;
  };

  xdg.configFile =
    lib.genAttrs
      [
        "hypr/hyprland.lua"
        "hypr/hyprland-binds.lua"
        "hypr/hyprland-de-setup.lua"
      ]
      (path: {
        source = ./. + "/${baseNameOf path}";
      });

  systemd.user.services.hyprmoncfgd = {
    Unit = {
      Description = "Hyprland monitor profile daemon (hyprmoncfgd)";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = lib.getExe' hyprmoncfg "hyprmoncfgd";
      Restart = "on-failure";
      RestartSec = 2;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  services = {
    hyprpolkitagent.enable = true;
    mako.enable = true;

    hyprpaper = {
      enable = true;
      settings = {
        wallpaper =
          map
            (monitor: {
              inherit monitor;
              path = "${../../../../../assets/splash.png}";
            })
            [
              "eDP-1"
              "HDMI-A-1"
            ];
        ipc = "on";
        splash = false;
      };
    };
  };
}
