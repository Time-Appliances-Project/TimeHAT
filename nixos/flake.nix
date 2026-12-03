{
  description = "NixOS stratum 1 NTP server and PTP grandmaster on a Raspberry Pi 5 with a TimeHAT";

  inputs = {
    # Unstable is used because the SD image module of an older release channel
    # can lack the Pi 5 boot files. Check that the image of a release channel
    # boots a Pi 5 before you move to it. flake.lock pins the revisions that
    # this example was tested with.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # This input decides which kernel the board boots, so a routine
    # `nix flake update` can change the kernel. Update it on purpose and
    # rebuild the kernel afterwards.
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixos-hardware,
      ...
    }:
    let
      # Everything that differs between sites is in site.nix.
      site = import ./site.nix;
    in
    {
      nixosConfigurations.${site.hostName} = nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        specialArgs = { inherit nixos-hardware site; };
        modules = [
          nixos-hardware.nixosModules.raspberry-pi-5
          ./hardware-configuration.nix
          ./configuration.nix
          ./network.nix
          ./kernel.nix
          ./timing.nix
          { networking.hostName = site.hostName; }
        ];
      };

      # The image that the SD card is written from. It is for the first install
      # only. After that, update the running host with nixos-rebuild.
      #
      # It extends the host configuration and does not declare a second one, so
      # the two cannot disagree about the partition labels that the running
      # system mounts by.
      packages.aarch64-linux.sd-image =
        (self.nixosConfigurations.${site.hostName}.extendModules {
          modules = [
            # This is the generic image module and not sd-image-aarch64.nix. The
            # aarch64 module adds console=ttyAMA0, and on the TimeHAT ttyAMA0 is
            # the GNSS receiver. A login prompt would then be written to the
            # receiver, and its NMEA output would be read as a login.
            "${nixpkgs}/nixos/modules/installer/sd-card/sd-image.nix"
            ./image.nix
          ];
        }).config.system.build.sdImage;
    };
}
