{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.melinoe.banner;

  esc = builtins.fromJSON ''"\u001b"'';
  colour = rgb: "${esc}[38;2;${rgb}m";
  reset = "${esc}[0m";
  blue = colour "91;206;250";
  pink = colour "245;169;184";
  white = colour "255;255;255";

  stars = n: lib.concatStrings (lib.replicate n "*");
  border = "${blue}${stars 13}${pink}${stars 13}${white}${stars 12}${pink}${stars 13}${blue}${stars 13}${reset}";

  row = text: "* ${text}${lib.concatStrings (lib.replicate (60 - lib.stringLength text) " ")} *";

  banner =
    lib.concatStringsSep "\n" [
      border
      (row "")
      (row config.networking.fqdnOrHostName)
      (row cfg.hardware)
      (row cfg.location)
      (row "")
      (row "Property of Melinoe [TWA] <melinoe@ucc.asn.au>")
      (row "")
      (row "UNAUTHORISED ACCESS PROHIBITED")
      (row "This system is for authorised use only.")
      (row "All activity may be monitored and logged.")
      (row "")
      border
    ]
    + "\n\n";
in
{
  options.melinoe.banner = {
    hardware = mkOption {
      type = types.str;
      description = "Hardware description shown in the login banner.";
    };
    location = mkOption {
      type = types.str;
      description = "Physical location shown in the login banner.";
    };
  };

  config = {
    services.openssh.settings.Banner = "${pkgs.writeText "ssh-banner" banner}";
    environment.etc.issue.text = banner;
  };
}
