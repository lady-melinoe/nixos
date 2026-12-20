{ pkgs, assets, ... }:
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
    python3
    ripgrep
    screen
    skopeo
    sl
    sshfs
    tcpdump
  ];

  environment.variables.MC_SKIN = "${assets.mcSkin}/dracula256.ini";
}
