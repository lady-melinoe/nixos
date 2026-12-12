{ pkgs, ... }:
let
  goodix55b4-milan = pkgs.fetchFromGitHub {
    owner = "TheWeirdDev";
    repo = "libfprint-goodix55b4-milan";
    tag = "v1.94.100.m10";
    hash = "sha256-MCRKUo4JBfbmvwzgvOCcmYDMO0F+U74m4euaTjOxKFg=";
  };

  libfprint-goodix55b4 = pkgs.libfprint.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      ${pkgs.python3.interpreter} -I ${goodix55b4-milan}/scripts/integrate.py .
    '';
    buildInputs = old.buildInputs ++ [ pkgs.libdeflate ];
  });
in
{
  services.fprintd = {
    enable = true;
    package = pkgs.fprintd.override { libfprint = libfprint-goodix55b4; };
  };

  systemd.services.fprintd.environment.G_MESSAGES_DEBUG = "all";
}
