{
  lib,
  pkgs,
  site,
  ...
}:

# The base system of the time server: board firmware, boot chain, SSH and the
# firewall. The network is in ./network.nix and the time chain is in
# ./timing.nix.

{
  # The release whose stateful defaults this host was first installed with. Do
  # not raise it on an upgrade, because it does not select the nixpkgs version.
  system.stateVersion = "26.11";

  assertions = [
    {
      assertion = site.sshKeys != [ ];
      message = "site.nix: sshKeys is empty. Password login is off, so the host would be unreachable.";
    }
  ];

  # nixos-rebuild --flake and nix build .#... need both features.
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  # Store optimisation walks the whole store to hardlink duplicates. That is a
  # large amount of metadata writes to flash, and it saves space that is not
  # scarce on a card of the size this system needs. Garbage collection is not
  # affected by this setting.
  nix.optimise.automatic = false;

  # ============================================================================
  # BOARD
  # ============================================================================

  # The boot chain has these steps:
  #   1. The Pi firmware reads config.txt and applies the overlays below to its
  #      own device tree.
  #   2. The firmware starts U-Boot.
  #   3. U-Boot hands that device tree to the kernel.
  # The overlays are therefore set in config.txt and are not built into the
  # device trees of the kernel. U-Boot boots with the tree of the firmware, and
  # the board module turns off FDTDIR of extlinux so that U-Boot does not
  # replace that tree with a bare one.
  hardware.raspberry-pi.firmware = {
    # Rewrite the firmware partition on every switch. A change to config.txt
    # then reaches the board and does not wait for the next image.
    enable = true;
    uboot.enable = true;
  };

  # U-Boot reads extlinux.conf from /boot. The board has no UEFI, no NVRAM and
  # no EFI system partition, so systemd-boot and GRUB cannot be used.
  boot.loader.grub.enable = false;
  boot.loader.generic-extlinux-compatible = {
    enable = true;
    # Each kept generation holds a kernel and an initrd. The size of /boot is
    # fixed when the card is written, so the number of generations is limited.
    configurationLimit = 10;
  };

  # A Pi 5 keeps the PCIe link of the external connector off unless the EEPROM
  # of a HAT+ asks for it, and the TimeHAT does not provide one.
  hardware.raspberry-pi.configtxt.settings.pi5.dtparam = [ "pciex1=on" ];

  hardware.raspberry-pi.configtxt.deviceTreeOverlays.pi5 = [
    # The NMEA output of the GNSS module, which the HAT routes to header pins 8
    # and 10. It appears as /dev/ttyAMA0. The console of the board is the
    # separate debug UART (ttyAMA10), and U-Boot listens only there. The
    # constant output of the receiver therefore cannot interrupt U-Boot.
    { uart0-pi5 = { }; }
    # Move the PCIe outbound window away from address 0, so that no BAR of the
    # i226 starts there. The i226 on the HAT needs this.
    { pciex1-compat-pi5.mmio-hi = true; }
    # Turn the radios off in the device tree, so the drivers never bind.
    { disable-wifi-pi5 = { }; }
    { disable-bt-pi5 = { }; }
  ];

  # Blacklisting stops a module only when it loads by modalias. It does not stop
  # a module that loads as the dependency of another one, so every driver that
  # pulls the core in is named too. The firmware for the radios is not
  # installed, so these drivers could only fail to probe.
  boot.blacklistedKernelModules = [
    "brcmfmac"
    "brcmutil"
    "hci_uart"
    "btbcm"
    "btsdio"
    "bluetooth"
    "snd_bcm2835"
  ];

  # Swap on an SD card wears it out. zram limits what fits in memory and does
  # not extend it, which suits a single small service.
  zramSwap = {
    enable = true;
    memoryPercent = 50;
  };

  # Tell the card which blocks are free, so that it can use them for wear
  # levelling. A card that does not implement this ignores it.
  services.fstrim.enable = true;

  # ============================================================================
  # ACCESS AND FIREWALL
  # ============================================================================

  services.openssh = {
    enable = true;
    # Keys only, so that nobody can guess a password. The assertion above makes
    # sure that a key exists.
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "prohibit-password";
    };
    # The module's own rule would open the port on every interface. The rule
    # below opens it on lan1 only.
    openFirewall = false;
  };
  users.users.root.openssh.authorizedKeys.keys = site.sshKeys;

  # The per-leg reply routing in network.nix adds an nftables table, and the
  # firewall module then writes its rules for the same backend.
  networking.nftables.enable = true;
  networking.firewall = {
    enable = true;
    # Echo replies let you check reachability and the path to the server.
    allowPing = true;
    # NTP is open on every leg, and NTP is all that the tagged legs serve. PTP
    # runs over Ethernet frames and not over IP, so it needs no rule.
    allowedUDPPorts = [ 123 ];
    # The interface name is the name that the .link file in network.nix gives
    # the port of the TimeHAT.
    extraInputRules = ''
      iifname "lan1" tcp dport 22 accept comment "ssh on lan1 only"
    '';
  };

  # The packages for work at the bench: testptp, phc_ctl and pmc from linuxptp,
  # ubxtool from gpsd, and ethtool.
  environment.systemPackages = [
    pkgs.linuxptp
    pkgs.gpsd
    pkgs.ethtool
  ];
}
