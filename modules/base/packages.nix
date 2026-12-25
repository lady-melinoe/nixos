{ pkgs, assets, ... }:
let
  python3 = pkgs.python3 // {
    doc = pkgs.python3.doc.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace Doc/conf.py \
          --replace-fail '"tools/static/search_scorer.js"' '"Doc/tools/static/search_scorer.js"'
      '';
    });
  };
in
{
  environment.enableAllTerminfo = true;

  environment.systemPackages = with pkgs; [
    aria2
    btop
    compsize
    cowsay
    dig
    git
    gnupg
    iperf3
    iptables
    jq
    libqalculate
    mc
    nfs-utils
    nftables
    ripgrep
    screen
    skopeo
    sl
    sshfs
    tcpdump
  ] ++ [ python3 ];

  environment.variables.MC_SKIN = "${assets.mcSkin}/dracula256.ini";
}
