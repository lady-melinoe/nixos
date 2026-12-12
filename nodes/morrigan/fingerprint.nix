{ pkgs, ... }:
let
  goodix55b4-milan = pkgs.applyPatches {
    name = "libfprint-goodix55b4-milan";
    src = pkgs.fetchFromGitHub {
      owner = "TheWeirdDev";
      repo = "libfprint-goodix55b4-milan";
      tag = "v1.94.100.m10";
      hash = "sha256-MCRKUo4JBfbmvwzgvOCcmYDMO0F+U74m4euaTjOxKFg=";
    };
    patches = [ ./fingerprint/goodix55b4-resume-recovery.patch ];
  };

  libfprint-goodix55b4 = pkgs.libfprint.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      ${pkgs.python3.interpreter} -I ${goodix55b4-milan}/scripts/integrate.py .
    '';
    buildInputs = old.buildInputs ++ [ pkgs.libdeflate ];
  });
in
{
  nixpkgs.overlays = [
    (_: prev: {
      hyprlock = prev.hyprlock.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [
          ./fingerprint/hyprlock-pr962-inactive-timeout.patch
          ./fingerprint/hyprlock-pr962-fixes.patch
        ];
      });
    })
  ];

  services.fprintd = {
    enable = true;
    package = pkgs.fprintd.override { libfprint = libfprint-goodix55b4; };
  };
}
