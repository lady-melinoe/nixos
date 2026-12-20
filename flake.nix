{
  description = "NixOS configs";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # Pinned by rev so `nix flake update` never bumps the kernel (and thus
    # never forces a kernel or melinoe-vpn module rebuild). To update: change the rev.
    nixpkgs-kernel.url = "github:NixOS/nixpkgs/0e38b80e89954d74990f056730ca713b6d95cdd6";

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

    assets.url = "git+https://gitlab.melinoe.net/homelab/melinoe-assets.git";

    mel-shell = {
      url = "git+https://gitlab.melinoe.net/homelab/mel-nix-pkgs/mel-shell.git";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.assets.follows = "assets";
    };

    melinoe-vpn-kmod = {
      url = "git+https://gitlab.ucc.asn.au/melinoe/melinoe-vpn-kmod.git";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = inputs: import ./flake inputs;
}
