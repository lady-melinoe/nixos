{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
in
{
  options.melinoe.workarounds = mkOption {
    default = { };
    example = {
      somepkg = {
        rev = "0123456789abcdef0123456789abcdef01234567";
        reason = "does not build with GCC 16";
      };
    };
    description = "Temporary workarounds, each tied to the flake input revision it was written against. Evaluation fails once that input moves, as a reminder to remove the workaround or bump its rev.";
    type = types.attrsOf (
      types.submodule {
        options = {
          input = mkOption {
            type = types.enum (lib.attrNames (lib.filterAttrs (_: input: input ? rev) inputs));
            default = "nixpkgs";
            description = "Flake input the broken package comes from. Kernel modules come from nixpkgs-kernel.";
          };
          rev = mkOption {
            type = types.strMatching "[0-9a-f]{40}";
            description = "Full revision of the input that the workaround is known to be needed on.";
          };
          reason = mkOption {
            type = types.str;
            description = "What is broken, shown when the workaround goes stale.";
          };
        };
      }
    );
  };

  config.assertions = lib.mapAttrsToList (
    name: workaround:
    let
      current = inputs.${workaround.input}.rev;
    in
    {
      assertion = workaround.rev == current;
      message = ''
        melinoe.workarounds.${name}: ${workaround.input} has changed, check whether this is still needed.
          reason: ${workaround.reason}
          was:    ${workaround.rev}
          now:    ${current}
        If it is fixed, remove the workaround. If not, set rev to the new revision.'';
    }
  ) config.melinoe.workarounds;
}
