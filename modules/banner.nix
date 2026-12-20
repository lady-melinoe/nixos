{
  config,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.melinoe.banner;

  esc = builtins.fromJSON ''"\u001b"'';
  csi = seq: "${esc}[${seq}";
  col = n: csi "${toString n}G";
  sgr = params: csi "${params}m";
  reset = sgr "0";
  wrapOff = csi "?7l";
  wrapOn = csi "?7h";
  clearEol = csi "K";

  blue = {
    indexed = "38;5;117";
  };
  pink = {
    indexed = "38;5;211";
  };
  white = {
    indexed = "38;5;231";
  };

  colour = c: sgr c.indexed;

  widths = [
    13
    13
    12
    13
    13
  ];
  colours = [
    blue
    pink
    white
    pink
    blue
  ];

  stars = n: lib.concatStrings (lib.replicate n "*");

  sections =
    let
      offsets = lib.foldl' (acc: w: acc ++ [ ((lib.last acc) + w) ]) [ 1 ] widths;
    in
    lib.concatStrings (
      lib.zipListsWith (
        c: i: col (builtins.elemAt offsets i) + colour c + stars (builtins.elemAt widths i)
      ) colours (lib.range 0 (lib.length widths - 1))
    );

  borderWidth = lib.foldl' builtins.add 0 widths;

  border = wrapOff + sections + wrapOn + reset + col (borderWidth + 1) + clearEol;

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
    environment.etc.issue.text = banner;
  };
}
