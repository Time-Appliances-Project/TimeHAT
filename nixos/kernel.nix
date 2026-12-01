{
  lib,
  pkgs,
  nixos-hardware,
  site,
  ...
}:

# The vendor kernel of Raspberry Pi, which the I/O chip of the Pi 5 needs. The
# device tree of the stock kernel has no UARTs on that chip, and the GPS is on
# one of them. The source and the version of the kernel come from nixos-hardware.
# This file decides what is built from that source.

let
  k = lib.kernel;

  # This value means "off if the option exists, and no error if it does not".
  # Switching off a menu removes its children, and a plain "no" on a symbol that
  # no longer exists is a build error.
  off = lib.mkForce (k.option k.no);

  # No binary cache provides this kernel, so every version bump is a build from
  # source. On an x86_64 build host a native build runs under emulation and is
  # very slow, and a cross-compile is much faster. Only the kernel is
  # cross-compiled, so everything else still comes from the binary cache.
  # site.kernelBuildPlatform = null builds natively.
  crossPkgs =
    if site.kernelBuildPlatform == null then
      pkgs
    else
      import pkgs.path {
        localSystem = site.kernelBuildPlatform;
        crossSystem = pkgs.stdenv.hostPlatform.system;
      };

  # These options are named one by one, because the vendor config names them one
  # by one. They have no parent menu that could be switched off. The list comes
  # from the lines of the vendor defconfig. A kernel bump that adds a new HAT
  # brings that HAT back until someone adds it here. That costs build time and
  # nothing else.
  #
  # The list has every sound symbol that the vendor config sets, except the core
  # (SND and SND_SOC), because the driver of the HDMI console depends on the
  # core. The list covers audio HATs, their codecs, MIDI, OSS emulation, and the
  # analogue output of the Pi 4.
  soundExtras = [
    "SND_OSSEMUL"
    "SND_PCM_OSS"
    "SND_HRTIMER"
    "SND_SEQUENCER"
    "SND_SEQ_DUMMY"
    "SND_PIMIDI"
    "SND_PISOUND_MICRO"
    "SND_BCM2708_SOC_CHIPDIP_DAC"
    "SND_BCM2708_SOC_GOOGLEVOICEHAT_SOUNDCARD"
    "SND_BCM2708_SOC_HIFIBERRY_ADC"
    "SND_BCM2708_SOC_HIFIBERRY_DAC"
    "SND_BCM2708_SOC_HIFIBERRY_DACPLUS"
    "SND_BCM2708_SOC_HIFIBERRY_DACPLUSHD"
    "SND_BCM2708_SOC_HIFIBERRY_DACPLUSADC"
    "SND_BCM2708_SOC_HIFIBERRY_DACPLUSADCPRO"
    "SND_BCM2708_SOC_HIFIBERRY_DACPLUSDSP"
    "SND_BCM2708_SOC_HIFIBERRY_STUDIO"
    "SND_BCM2708_SOC_HIFIBERRY_DIGI"
    "SND_BCM2708_SOC_HIFIBERRY_AMP"
    "SND_BCM2708_SOC_PIFI_40"
    "SND_BCM2708_SOC_RPI_CIRRUS"
    "SND_BCM2708_SOC_RPI_DAC"
    "SND_BCM2708_SOC_RPI_PROTO"
    "SND_BCM2708_SOC_JUSTBOOM_BOTH"
    "SND_BCM2708_SOC_JUSTBOOM_DAC"
    "SND_BCM2708_SOC_JUSTBOOM_DIGI"
    "SND_BCM2708_SOC_IQAUDIO_CODEC"
    "SND_BCM2708_SOC_IQAUDIO_DAC"
    "SND_BCM2708_SOC_IQAUDIO_DIGI"
    "SND_BCM2708_SOC_I_SABRE_Q2M"
    "SND_BCM2708_SOC_ADAU1977_ADC"
    "SND_AUDIOINJECTOR_PI_SOUNDCARD"
    "SND_AUDIOINJECTOR_OCTO_SOUNDCARD"
    "SND_AUDIOINJECTOR_ISOLATED_SOUNDCARD"
    "SND_AUDIOSENSE_PI"
    "SND_DIGIDAC1_SOUNDCARD"
    "SND_BCM2708_SOC_DIONAUDIO_LOCO"
    "SND_BCM2708_SOC_DIONAUDIO_LOCO_V2"
    "SND_BCM2708_SOC_ALLO_PIANO_DAC"
    "SND_BCM2708_SOC_ALLO_PIANO_DAC_PLUS"
    "SND_BCM2708_SOC_ALLO_BOSS_DAC"
    "SND_BCM2708_SOC_ALLO_BOSS2_DAC"
    "SND_BCM2708_SOC_ALLO_DIGIONE"
    "SND_BCM2708_SOC_ALLO_KATANA_DAC"
    "SND_BCM2708_SOC_FE_PI_AUDIO"
    "SND_PISOUND"
    "SND_DACBERRY400"
    "SND_RP1_AUDIO_OUT"
    "SND_SOC_AD193X_SPI"
    "SND_SOC_AD193X_I2C"
    "SND_SOC_ADAU1701"
    "SND_SOC_ADAU7002"
    "SND_SOC_AK4554"
    "SND_SOC_CS4265"
    "SND_SOC_ICS43432"
    "SND_SOC_MA120X0P"
    "SND_SOC_MAX98357A"
    "SND_SOC_PCM3168A_I2C"
    "SND_SOC_RT5616"
    "SND_SOC_TLV320AIC23_I2C"
    "SND_SOC_WM8804_I2C"
    "SND_SOC_WM8904"
    "SND_SOC_WM8960"
    "SND_SIMPLE_CARD"
    "SND_BCM2835"
  ];

  # RTC chips on add-on HATs. The own RTC of the Pi 5 has its own driver, and
  # that driver is not in this list.
  addOnRtcs = [
    "RTC_DRV_ABX80X"
    "RTC_DRV_DS1307"
    "RTC_DRV_DS1374"
    "RTC_DRV_DS1672"
    "RTC_DRV_MAX6900"
    "RTC_DRV_RS5C372"
    "RTC_DRV_ISL1208"
    "RTC_DRV_ISL12022"
    "RTC_DRV_X1205"
    "RTC_DRV_PCF8523"
    "RTC_DRV_PCF85363"
    "RTC_DRV_PCF8563"
    "RTC_DRV_PCF8583"
    "RTC_DRV_M41T80"
    "RTC_DRV_BQ32K"
    "RTC_DRV_S35390A"
    "RTC_DRV_FM3130"
    "RTC_DRV_RX8581"
    "RTC_DRV_RX8025"
    "RTC_DRV_EM3027"
    "RTC_DRV_RV3028"
    "RTC_DRV_RV3032"
    "RTC_DRV_RV8803"
    "RTC_DRV_SD3078"
    "RTC_DRV_M41T93"
    "RTC_DRV_M41T94"
    "RTC_DRV_DS1302"
    "RTC_DRV_DS1305"
    "RTC_DRV_DS1390"
    "RTC_DRV_R9701"
    "RTC_DRV_RX4581"
    "RTC_DRV_RS5C348"
    "RTC_DRV_MAX6902"
    "RTC_DRV_PCF2123"
    "RTC_DRV_DS3232"
    "RTC_DRV_PCF2127"
    "RTC_DRV_PCF85063"
    "RTC_DRV_RV3029C2"
  ];
in
{
  boot.kernelPackages = crossPkgs.linuxPackagesFor (
    crossPkgs.callPackage "${nixos-hardware}/raspberry-pi/common/kernel.nix" {
      rpiVersion = 5;
      argsOverride = {
        # Use the configuration that Raspberry Pi ships for the board. The
        # alternative is the general-purpose configuration of
        # nixpkgs on top of it. That would add thousands of modules and full
        # debug info. A time server loads none of them, and they would make every
        # build much larger.
        enableCommonConfig = false;
        # Without this setting, every option that neither configuration decides
        # is built as a module. That would undo the line above.
        autoModules = false;

        # This list replaces the list of nixos-hardware, so the two patches from
        # that list are repeated here.
        kernelPatches = with crossPkgs.kernelPatches; [
          bridge_stp_helper
          request_key_helper
          {
            # These are whole subsystems that the vendor config builds for any
            # device that someone might connect to a Pi. This host will never have
            # them. It is an appliance with one NIC, a GPS on a UART and an HDMI
            # console of last resort. Networking, storage, HID, RTC and the display
            # stay as the vendor ships them.
            name = "time-server-slim";
            patch = null;
            structuredExtraConfig = lib.genAttrs (soundExtras ++ addOnRtcs) (_: off) // {
              # The sound core stays, because the driver of the HDMI console
              # depends on it. Without the I2S controllers, no audio HAT can
              # attach. Their drivers and the codecs that they pull in are
              # therefore turned off too.
              SND_BCM2835_SOC_I2S = off;
              SND_DESIGNWARE_I2S = off;
              SND_USB = off;
              SND_DRIVERS = off; # dummy and loopback devices
              MEDIA_SUPPORT = off; # cameras, webcams, TV and DVB tuners
              RC_CORE = off; # infrared receivers
              WLAN = off; # radios are off in the device tree too
              BT = off;
              CFG80211 = off;
              IEEE802154 = off;
              NFC = off;
              STAGING = off; # SPI display panels (fbtft) and the like
              USB_GADGET = off; # the USB-C port as a device
              USB_SERIAL = off; # the GPS is on the board's UART
              USB_NET_DRIVERS = off; # USB network adapters
              W1 = off; # 1-Wire sensors
              INPUT_TOUCHSCREEN = off;
              INPUT_JOYSTICK = off;
              IIO = off; # industrial sensors and ADCs
              CAN = off;
              HAMRADIO = off;

              # 4 KiB pages, where the vendor config for this board picks 16 KiB.
              # With 16 KiB pages, data received by the i226 sometimes reaches
              # userspace corrupted under sustained load, with a valid TCP
              # checksum.
              ARM64_16K_PAGES = lib.mkForce k.no;
              ARM64_4K_PAGES = lib.mkForce k.yes;
            };
          }
        ];
      };
    }
  );
}
