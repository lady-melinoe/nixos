{ lib }:
let
  toInt = ip: lib.foldl' (acc: octet: acc * 256 + lib.toInt octet) 0 (lib.splitString "." ip);

  fromInt =
    n:
    lib.concatMapStringsSep "." (unit: toString (lib.mod (n / unit) 256)) [
      16777216
      65536
      256
      1
    ];

  prefixLength = cidr: lib.toInt (lib.last (lib.splitString "/" cidr));

  sizeOf = cidr: lib.foldl' (n: _: n * 2) 1 (lib.range 1 (32 - prefixLength cidr));
in
{
  inherit prefixLength;

  isLinkLocal6 = ip: builtins.match "[fF][eE][89abAB][0-9a-fA-F]:.*" ip != null;

  nodeAddress =
    cidr: id:
    let
      size = sizeOf cidr;
    in
    if id < 0 || id >= size then
      throw "node id ${toString id} does not fit in ${cidr} (${toString size} addresses)"
    else
      fromInt (toInt (lib.head (lib.splitString "/" cidr)) + id);

  inSubnet =
    cidr: ip:
    let
      size = sizeOf cidr;
      base = toInt (lib.head (lib.splitString "/" cidr));
      start = base - lib.mod base size;
      n = toInt ip;
    in
    n >= start && n < start + size;
}
