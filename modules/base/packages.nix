{ pkgs, ... }:
let
  draculaMc = pkgs.fetchFromGitHub {
    owner = "dracula";
    repo = "midnight-commander";
    rev = "d4a19f2a0df0ce7bd3c9c3c592ecfd66c445ac2e";
    hash = "sha256-Y1+qbqvv7nz369AagYdYJtZVy+Wx+Q2MLwJhfVCOPg8=";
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
    python3
    ripgrep
    screen
    skopeo
    sl
    sshfs
    tcpdump
  ];

  programs.bash.shellAliases.mc = "mc -x";
  environment.variables.MC_SKIN = "${draculaMc}/skins/dracula256.ini";
}
