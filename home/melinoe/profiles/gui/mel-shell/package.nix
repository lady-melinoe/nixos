{
  lib,
  stdenv,
  fetchzip,
  linkFarm,
  zig,
  pkg-config,
  wayland,
  wayland-scanner,
  wayland-protocols,
  wlr-protocols,
  vulkan-headers,
  vulkan-loader,
  shaderc,
  freetype,
  harfbuzz,
  linux-pam,
  systemdLibs,
  libxkbcommon,
  fontconfig,
  libpulseaudio,
  cairo,
  librsvg,
  makeWrapper,
  optimize ? "ReleaseSafe",
}:
let
  deps = linkFarm "mel-shell-zig-deps" [
    {
      name = "vulkan-0.0.0-r7Ytx_KJAwA4dG8cx7pUBhfdqz80XWCV7xsCFHCA1upR";
      path = fetchzip {
        url = "https://github.com/Snektron/vulkan-zig/archive/6727ebe2c764eb621a2b56c460b4acded72e76fd.tar.gz";
        hash = "sha256-xpqvZyG+7Epl/tWldEGh+ytpYIhvD5Kow3ISVaeOyjI=";
      };
    }
    {
      name = "wayland-0.8.0-dev-lQa1kuf8AQCeoam8G-XPyaIYvIOk3_wgsspwi4nT_L5q";
      path = fetchzip {
        url = "https://codeberg.org/ifreund/zig-wayland/archive/ac0875ba82c01a04607a1fc9704927ca79dff3b1.tar.gz";
        hash = "sha256-x/hmcJz7YTtnNGrPyo63Sq93S9V62oDyStSP+LVVt7g=";
      };
    }
  ];
in
stdenv.mkDerivation {
  pname = "mel-shell";
  version = "0.0.1";

  src = lib.fileset.toSource {
    root = ./shell;
    fileset = lib.fileset.unions [
      ./shell/src
      ./shell/shaders
      ./shell/protocols
      ./shell/assets
      ./shell/build.zig
      ./shell/build.zig.zon
    ];
  };

  nativeBuildInputs = [
    zig
    pkg-config
    wayland-scanner
    shaderc
    makeWrapper
  ];

  buildInputs = [
    wayland
    wayland-protocols
    vulkan-headers
    vulkan-loader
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

  env = {
    WLR_PROTOCOLS = "${wlr-protocols}/share/wlr-protocols";
    VK_REGISTRY = "${vulkan-headers}/share/vulkan/registry/vk.xml";
  };

  dontConfigure = true;
  dontStrip = optimize == "Debug";
  dontInstall = true;

  buildPhase = ''
    runHook preBuild
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
    zig build --system ${deps} -Doptimize=${optimize} -Dcpu=baseline --prefix $out
    mkdir -p $out/share/mel-shell
    cp -r assets/glyphs $out/share/mel-shell/glyphs
    wrapProgram $out/bin/mel-shell --set-default MEL_GLYPHS $out/share/mel-shell/glyphs
    runHook postBuild
  '';

  meta.mainProgram = "mel-shell";
}
