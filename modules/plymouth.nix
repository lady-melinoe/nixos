{
  config,
  lib,
  pkgs,
  assets,
  ...
}:
let
  frameDir = assets.plymouthFrames;

  frames = lib.sort lib.lessThan (
    lib.filter (name: lib.hasPrefix "load" name && lib.hasSuffix ".png" name) (
      builtins.attrNames (builtins.readDir frameDir)
    )
  );

  startupTheme = pkgs.runCommand "plymouth-theme-startup" { } ''
    dir=$out/share/plymouth/themes/startup
    mkdir -p $dir

    cp ${assets.splash} $dir/background.png

    i=0
    for frame in ${lib.escapeShellArgs (map (name: "${frameDir}/${name}") frames)}; do
      cp $frame $dir/frame$i.png
      i=$((i + 1))
    done

    sed 's/FRAME_COUNT/${toString (builtins.length frames)}/g' ${./plymouth/startup.script} > $dir/startup.script

    cat > $dir/startup.plymouth <<PLYMOUTH
    [Plymouth Theme]
    Name=startup
    ModuleName=script

    [script]
    ImageDir=$dir
    ScriptFile=$dir/startup.script
    PLYMOUTH
  '';
in
{
  options.melinoe.plymouth.enable = lib.mkEnableOption "the animated boot splash on the graphical console";

  config = lib.mkIf config.melinoe.plymouth.enable {
    boot = {
      plymouth = {
        enable = true;
        theme = "startup";
        themePackages = [ startupTheme ];
      };
      consoleLogLevel = 0;
      kernelParams = [
        "quiet"
        "splash"
      ];
    };
  };
}
