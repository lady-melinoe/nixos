{ config, lib, ... }:
let
  inherit (lib) mkOption types;
  cfg = config.melinoe.disk;

  devices = lib.toList cfg.device;
  multi = lib.length devices > 1;
  arrayLabel = "array";

  efi = {
    name = "EFI";
    type = "EF00";
    size = cfg.efiSize;
    content = {
      type = "filesystem";
      format = "vfat";
      mountpoint = "/boot/efi";
    };
  };

  biosBoot = {
    name = "GRUB";
    type = "EF02";
    size = "2M";
  };

  subvolumes = {
    "/@root" = {
      mountpoint = "/";
      mountOptions =
        lib.optionals (!multi) [
          "compress-force=zstd:2"
          "ssd"
          "discard=async"
        ]
        ++ [ "space_cache=v2" ];
    };
    "/@home" = {
      mountpoint = "/home";
      mountOptions = [ "relatime" ];
    };
    "/@nix" = {
      mountpoint = "/nix";
      mountOptions = [ "noatime" ];
    };
    "/@array".mountpoint = "/array";
  }
  // lib.optionalAttrs (!multi) {
    "/@swap" = {
      mountpoint = "/.swap";
      swap.swapfile.size = cfg.swapSize;
    };
  };

  isExternal = subvolume: subvolume ? mountpoint && cfg.externalMounts ? ${subvolume.mountpoint};

  localSubvolumes = lib.filterAttrs (_: subvolume: !isExternal subvolume) subvolumes;

  btrfs = extraArgs: {
    type = "btrfs";
    inherit extraArgs;
    mountpoint = "/btrfs";
    mountOptions = [
      "defaults"
      "subvolid=5"
    ];
    subvolumes = lib.mapAttrs (_: subvolume: if isExternal subvolume then { } else subvolume) subvolumes;
  };

  single.main = {
    type = "disk";
    device = lib.head devices;
    content = {
      type = "gpt";
      partitions =
        (if cfg.boot == "efi" then { EFI = efi; } else { GRUB = biosBoot; })
        // {
          root = {
            name = cfg.rootName;
            size = cfg.rootSize;
            content = btrfs [ ];
          };
        }
        // cfg.extraPartitions;
    };
  };

  array.array = {
    type = "disk";
    device = lib.last devices;
    content = btrfs (
      [
        "-L ${arrayLabel}"
        "-d raid1"
        "-m raid1"
      ]
      ++ lib.init devices
    );
  };
in
{
  options.melinoe.disk = {
    device = mkOption { type = types.either types.str (types.nonEmptyListOf types.str); };
    boot = mkOption {
      type = types.enum [
        "efi"
        "bios"
      ];
      default = "efi";
    };
    efiSize = mkOption {
      type = types.str;
      default = "256M";
    };
    rootName = mkOption {
      type = types.str;
      default = "BTRFS";
    };
    rootSize = mkOption {
      type = types.str;
      default = "100%";
    };
    swapSize = mkOption {
      type = types.str;
      default = "2G";
    };
    extraPartitions = mkOption {
      type = types.attrsOf types.attrs;
      default = { };
    };
    externalMounts = mkOption {
      default = { };
      description = ''
        Filesystems on other disks, by mountpoint, mounted in place of the
        local subvolume of the same mountpoint, which is left in the layout empty.
      '';
      type = types.attrsOf (
        types.submodule (
          { name, config, ... }:
          {
            options = {
              name = mkOption {
                type = types.str;
                default = baseNameOf name;
              };
              label = mkOption { type = types.str; };
              subvolume = mkOption {
                type = types.nullOr types.str;
                default = null;
              };
              options = mkOption {
                type = types.listOf types.str;
                default = [ ];
              };
              mountOptions = mkOption {
                type = types.listOf types.str;
                readOnly = true;
                default = lib.optional (config.subvolume != null) "subvol=${config.subvolume}" ++ config.options;
              };
            };
          }
        )
      );
    };
  };

  config = {
    assertions = [
      {
        assertion = !multi || (cfg.boot == "bios" && cfg.extraPartitions == { });
        message = "melinoe.disk: a multi-device array boots via bios grub and has no extra partitions";
      }
    ];

    boot.loader.grub.devices = lib.mkIf multi devices;

    fileSystems = lib.mkIf multi (
      lib.genAttrs (
        [ "/btrfs" ] ++ lib.mapAttrsToList (_: subvolume: subvolume.mountpoint) localSubvolumes
      ) (_: { device = lib.mkForce "/dev/disk/by-label/${arrayLabel}"; })
    );

    disko.devices = {
      disk = if multi then array else single;
    }
    // lib.optionalAttrs (cfg.externalMounts != { }) {
      nodev = lib.mapAttrs' (
        mountpoint: mount:
        lib.nameValuePair mount.name (
          {
            device = "/dev/disk/by-label/${mount.label}";
            fsType = "btrfs";
            inherit mountpoint;
          }
          // lib.optionalAttrs (mount.mountOptions != [ ]) { inherit (mount) mountOptions; }
        )
      ) cfg.externalMounts;
    };
  };
}
