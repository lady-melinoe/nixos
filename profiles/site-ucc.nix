{ lib, ... }:
{
  melinoe.lldp.enable = true;
  melinoe.banner.location = lib.mkDefault "UCC Machine Room, Colo Rack";
}
