{ lib, ... }:

# This file is not scan output. The card is written from the image in
# ./image.nix, and the labels below are the labels that the image creates. They
# must stay the same as in the image.

{
  # Mount by label and not by UUID or device path. The first boot grows the root
  # filesystem to fill the card, and the label stays the same after that.
  fileSystems."/" = {
    device = "/dev/disk/by-label/NIXOS_SD";
    fsType = "ext4";
    # noatime and not relatime. On flash, a metadata write rewrites a whole
    # erase block, and relatime still writes once a day for each file that is
    # only read.
    options = [ "noatime" ];
  };

  # The board firmware, U-Boot, config.txt and the device trees. Every switch
  # rewrites this partition, because config.txt carries the overlays for the
  # GPS. It is therefore mounted on first access and not at boot, and nothing
  # keeps a FAT filesystem open between switches. nofail and noauto match what
  # the image module sets, because both definitions apply when the image is
  # built.
  fileSystems."/boot/firmware" = {
    device = "/dev/disk/by-label/FIRMWARE";
    fsType = "vfat";
    options = [
      "nofail"
      "noauto"
      "x-systemd.automount"
      "x-systemd.idle-timeout=1min"
    ];
  };

  # The board module adds to the initrd what the Pi 5 needs. The default list of
  # NixOS is for PCs (SATA, PATA and RAID controllers) and names drivers that the
  # kernel in ./kernel.nix does not build. Mounting the root filesystem needs
  # none of them, because the SD controller, MMC and ext4 are built into the
  # kernel.
  boot.initrd.includeDefaultModules = false;
  # The board has no TPM, and the kernel builds no TPM drivers.
  boot.initrd.systemd.tpm2.enable = false;
  boot.initrd.availableKernelModules = [ ];
  boot.initrd.kernelModules = [ ];

  nixpkgs.hostPlatform = lib.mkDefault "aarch64-linux";
}
