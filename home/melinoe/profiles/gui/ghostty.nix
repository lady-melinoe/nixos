{ ... }:
{
  programs.ghostty = {
    enable = true;
    enableBashIntegration = false;

    settings = {
      background = "#000000";
      background-opacity = 0.65;
      background-blur = false;
      theme = "Kitty Default";
      font-family = "Noto Sans Mono";
      font-size = 16;
      term = "xterm-ghostty";
      shell-integration = "none";
      gtk-titlebar = false;
      gtk-tabs-location = "hidden";
      window-theme = "system";
      gtk-wide-tabs = false;
      confirm-close-surface = false;
    };
  };

  # Kitty's default colours (Arch's copy; Ghostty doesn't ship it)
  xdg.configFile."ghostty/themes/Kitty Default".source = ./ghostty/Kitty-Default;
}
