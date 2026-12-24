{
  description = "NixOS configs";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # Pinned by rev so `nix flake update` never bumps the kernel (and thus
    # never forces a kernel or melinoe-vpn module rebuild). To update: change the rev.
    nixpkgs-kernel.url = "github:NixOS/nixpkgs/0e38b80e89954d74990f056730ca713b6d95cdd6";

    nixpkgs-incus.url = "github:NixOS/nixpkgs/4365aeb21ac258ef204a20bb47ad3c797ffdca85";

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    lanzaboote = {
      url = "github:nix-community/lanzaboote";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    assets = {
      type = "gitlab";
      host = "gitlab.melinoe.net";
      owner = "homelab";
      repo = "melinoe-assets";
    };

    mel-shell = {
      type = "gitlab";
      host = "gitlab.melinoe.net";
      owner = "homelab%2Fmel-nix-pkgs";
      repo = "mel-shell";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.assets.follows = "assets";
    };

    melinoe-vpn-kmod = {
      type = "gitlab";
      host = "gitlab.ucc.asn.au";
      owner = "melinoe";
      repo = "melinoe-vpn-kmod";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = inputs: import ./flake inputs;
}
