{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in {
      devShells.${system}.default = pkgs.mkShell {
        packages = with pkgs; [
          zig
          zls
          pkg-config
          wayland
          wayland-scanner
          wayland-protocols
          wlr-protocols
          vulkan-headers
          vulkan-loader
          vulkan-tools
          vulkan-validation-layers
          shaderc
          freetype
          harfbuzz
          linux-pam
          systemdLibs
          libxkbcommon
          fontconfig
          libpulseaudio
          cairo
          librsvg
        ];
        VK_LAYER_PATH = "${pkgs.vulkan-validation-layers}/share/vulkan/explicit_layer.d";
        WLR_PROTOCOLS = "${pkgs.wlr-protocols}/share/wlr-protocols";
        VK_REGISTRY = "${pkgs.vulkan-headers}/share/vulkan/registry/vk.xml";
        LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath [ pkgs.vulkan-loader pkgs.wayland ];
      };
    };
}
