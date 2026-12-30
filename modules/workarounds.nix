{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;

  tracked =
    workaround:
    if workaround.package != null then
      {
        name = lib.getName workaround.package;
        was = workaround.version;
        now = lib.getVersion workaround.package;
        field = "version";
      }
    else
      {
        name = workaround.input;
        was = workaround.rev;
        now = inputs.${workaround.input}.rev;
        field = "rev";
      };
in
{
  options.melinoe.workarounds = mkOption {
    default = { };
    example = {
      somepkg = {
        rev = "0123456789abcdef0123456789abcdef01234567";
        reason = "does not build with GCC 16";
      };
      otherpkg = {
        package = lib.literalExpression "pkgs.otherpkg";
        version = "1.2.3";
        reason = "crashes on startup, fixed after 1.2.3";
      };
    };
    description = "Temporary workarounds, each tied to what it was written against: either a flake input revision (rev) or a package version (package and version). Evaluation fails once that changes, as a reminder to remove the workaround or bump it.";
    type = types.attrsOf (
      types.submodule {
        options = {
          input = mkOption {
            type = types.enum (lib.attrNames (lib.filterAttrs (_: input: input ? rev) inputs));
            default = "nixpkgs";
            description = "Flake input the broken package comes from. Kernel modules come from nixpkgs-kernel.";
          };
          rev = mkOption {
            type = types.nullOr (types.strMatching "[0-9a-f]{40}");
            default = null;
            description = "Full revision of the input that the workaround is known to be needed on.";
          };
          package = mkOption {
            type = types.nullOr types.package;
            default = null;
            description = "Package to watch the version of, instead of an input's revision. If an overlay replaces the package, this must be the original.";
          };
          version = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "Version of the package that the workaround is known to be needed on.";
          };
          reason = mkOption {
            type = types.str;
            description = "What is broken, shown when the workaround goes stale.";
          };
        };
      }
    );
  };

  config.assertions = lib.concatLists (
    lib.mapAttrsToList (
      name: workaround:
      let
        byRev = workaround.rev != null && workaround.package == null && workaround.version == null;
        byVersion = workaround.rev == null && workaround.package != null && workaround.version != null;
        valid = byRev || byVersion;
        t = tracked workaround;
      in
      [
        {
          assertion = valid;
          message = "melinoe.workarounds.${name}: set either rev, or both package and version.";
        }
        {
          assertion = valid -> t.was == t.now;
          message = ''
            melinoe.workarounds.${name}: ${t.name} has changed, check whether this is still needed.
              reason: ${workaround.reason}
              was:    ${t.was}
              now:    ${t.now}
            If it is fixed, remove the workaround. If not, set ${t.field} to the new value.'';
        }
      ]
    ) config.melinoe.workarounds
  );
}
