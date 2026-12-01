{ config, lib, ... }:

# Added on top of the host configuration to build the SD card image. See
# packages.aarch64-linux.sd-image in flake.nix.

{
  # The image module turns this on so that the image boots on any hardware. This
  # image boots one board, and its slim kernel lacks most of the drivers that the
  # list asks the initrd for. With this off, the initrd of the image is the same
  # as the initrd of the deployed system.
  hardware.enableAllHardware = lib.mkForce false;

  sdImage = {
    # The default of 30 MB leaves little room for the firmware. The partition
    # cannot grow after the card is written, and every switch rewrites it from
    # the current firmware package.
    firmwareSize = 128;
    populateRootCommands = ''
      mkdir -p ./files/boot
      ${config.boot.loader.generic-extlinux-compatible.populateCmd} -c ${config.system.build.toplevel} -d ./files/boot
    '';
  };
}
