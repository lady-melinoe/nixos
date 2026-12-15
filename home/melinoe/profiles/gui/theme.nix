{
  config,
  lib,
  pkgs,
  ...
}:
let
  gtkCss = ''
    /* No (default) title bar on wayland */
    headerbar.default-decoration {
      /* You may need to tweak these values depending on your GTK theme */
      margin-bottom: 50px;
      margin-top: -100px;
    }

    /* rm -rf window shadows */
    window.csd,             /* gtk4? */
    window.csd decoration {
      /* gtk3 */
      box-shadow: none;
    }
  '';
in
{
  xdg.dataFile."themes/Dracula-dark".source = "${pkgs.dracula-theme}/share/themes/Dracula";

  gtk = {
    enable = true;
    theme.name = "Dracula-dark";
    gtk3.extraConfig.gtk-dialogs-use-header = false;
    gtk4.extraConfig.gtk-dialogs-use-header = false;
    gtk3.extraCss = gtkCss;
    gtk4.extraCss = gtkCss;
    gtk4.theme = config.gtk.theme;
    iconTheme = {
      name = "Dracula";
      package = pkgs.dracula-icon-theme;
    };
  };

  xdg.configFile."qt6ct/qt6ct.conf".text = lib.generators.toINI { } {
    Appearance.icon_theme = "Dracula";
  };

  dconf.settings."org/gnome/desktop/interface".color-scheme = "prefer-dark";
  dconf.settings."org/gnome/desktop/wm/preferences".button-layout = "";
}
