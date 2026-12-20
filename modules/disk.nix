{ config, lib, ... }:
let
  inherit (lib) mkOption types;
  cfg = config.melinoe.disk;

  drives = map (
    drive:
    if lib.isString drive then
      {
        path = drive;
        kind = "ssd";
      }
    else
      drive
  ) (lib.toList cfg.device);
  devices = map (drive: drive.path) drives;
  rotational = lib.any (drive: drive.kind == "hdd") drives;
  multi = lib.length devices > 1;
  arrayLabel = "array";
  prefix = cfg.labelPrefix;

  efi = {
    name = "EFI";
    label = "${prefix}-efi";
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
    label = "${prefix}-grub";
    type = "EF02";
    size = "2M";
  };

  # btrfs applies these per filesystem, so a single spinner makes the whole array rotational
  profileFor =
    rotational:
    if rotational then
      [
        "compress-force=${cfg.hddCompression}"
        "commit=60"
      ]
    else
      [
        "compress-force=zstd:2"
        "ssd"
        "discard=async"
      ];
  profile = profileFor rotational;

  subvolumes = {
    "/@root" = {
      mountpoint = "/";
      mountOptions = profile ++ [ "noatime" ];
    };
    "/@home" = {
      mountpoint = "/home";
      mountOptions = [ "noatime" ];
    };
    "/@nix" = {
      mountpoint = "/nix";
      mountOptions = [ "noatime" ];
    };
    "/@array" = {
      mountpoint = "/array";
      mountOptions = [ "noatime" ];
    };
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
    subvolumes = lib.mapAttrs (
      _: subvolume: if isExternal subvolume then { } else subvolume
    ) subvolumes;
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
            label = "${prefix}-root";
            size = cfg.rootSize;
            content = btrfs [ ];
          };
        }
        // lib.mapAttrs (
          key: partition: { label = "${prefix}-${partition.name or key}"; } // partition
        ) cfg.extraPartitions;
    };
  };

  managedMounts = lib.filterAttrs (_: mount: mount.devices != [ ]) cfg.externalMounts;

  managedDisks = lib.mapAttrs' (
    mountpoint: mount:
    lib.nameValuePair mount.name {
      type = "disk";
      device = lib.last mount.devices;
      content = {
        type = "btrfs";
        extraArgs = [
          "-L ${mount.label}"
          "-d ${mount.data}"
          "-m ${mount.metadata}"
        ]
        ++ lib.init mount.devices;
        inherit mountpoint;
        inherit (mount) mountOptions;
      };
    }
  ) managedMounts;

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
    device = mkOption {
      description = ''
        One path, or a list of them for a raid1 array. Each is a bare path
        (an ssd) or { path, kind }.
      '';
      type = types.either types.str (
        types.nonEmptyListOf (
          types.either types.str (
            types.submodule {
              options = {
                path = mkOption { type = types.str; };
                kind = mkOption {
                  type = types.enum [
                    "hdd"
                    "ssd"
                  ];
                  default = "ssd";
                };
              };
            }
          )
        )
      );
    };
    labelPrefix = mkOption {
      type = types.str;
      default = "${config.networking.hostName}-${if multi then "array" else "disk"}";
      description = "Prefix of the partition labels (by-partlabel) disko creates and looks for.";
    };
    hddCompression = mkOption {
      type = types.str;
      default = "zstd:6";
      description = "compress-force value used when any drive is a spinner.";
    };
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
              devices = mkOption {
                type = types.listOf types.str;
                default = [ ];
                description = ''
                  Member disks. If set, disko owns this filesystem (and formats it if
                  the last one is blank); otherwise it is only mounted by label.
                '';
              };
              data = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Data profile (mkfs.btrfs -d), for managed filesystems.";
              };
              metadata = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Metadata profile (mkfs.btrfs -m), for managed filesystems.";
              };
              kind = mkOption {
                type = types.nullOr (
                  types.enum [
                    "hdd"
                    "ssd"
                  ]
                );
                default = null;
                description = "Drive class; null leaves the mount options untouched.";
              };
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
                default =
                  lib.optionals (config.kind != null) ([ "noatime" ] ++ profileFor (config.kind == "hdd"))
                  ++ lib.optional (config.subvolume != null) "subvol=${config.subvolume}"
                  ++ config.options;
              };
            };
          }
        )
      );
    };
  };

  config = {
    assertions =
      lib.mapAttrsToList (mountpoint: mount: {
        assertion =
          mount.data != null && mount.metadata != null && mount.kind != null && mount.subvolume == null;
        message = "melinoe.disk.externalMounts.${mountpoint}: devices needs data, metadata and kind, and no subvolume";
      }) managedMounts
      ++ [
        {
          assertion = !multi || (cfg.boot == "bios" && cfg.extraPartitions == { });
          message = "melinoe.disk: a multi-device array boots via bios grub and has no extra partitions";
        }
      ];

    boot.loader.grub.devices = lib.mkIf multi devices;

    fileSystems = lib.mkMerge [
      (lib.mkIf multi (
        lib.genAttrs
          ([ "/btrfs" ] ++ lib.mapAttrsToList (_: subvolume: subvolume.mountpoint) localSubvolumes)
          (_: {
            device = lib.mkForce "/dev/disk/by-label/${arrayLabel}";
          })
      ))
      (lib.mapAttrs (_: mount: {
        device = lib.mkForce "/dev/disk/by-label/${mount.label}";
      }) managedMounts)
    ];

    disko.devices = {
      disk = (if multi then array else single) // managedDisks;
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
      ) (lib.filterAttrs (mountpoint: _: !(managedMounts ? ${mountpoint})) cfg.externalMounts);
    };
  };
}
