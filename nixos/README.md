# TimeHAT on NixOS

A NixOS flake that turns a Raspberry Pi 5 with a TimeHAT into a GPS-disciplined stratum 1 NTP server and PTP grandmaster. The whole system is declared in these files: the vendor kernel, the GPS receiver setup, `ts2phc`, `ptp4l`, `chrony`, the network and the firewall. You edit `site.nix`, build an SD card image, and boot it.

It uses the stock `igc` driver from the kernel. The patched DKMS driver from the top of this repository is not needed (see [Why the stock igc driver is enough](#why-the-stock-igc-driver-is-enough)).

## Hardware

- Raspberry Pi 5
- TimeHAT v6 with the OCP M.2 GNSS module (u-blox NEO-M9N). Other receivers need different `CFG-*` keys in `timing.nix`.
- A GNSS antenna with a view of the sky
- An SD card. There is no RTC, so the date after a boot is wrong until the GPS locks.

The TimeHAT wires the 1PPS of the M.2 module to the i226 pin SDP2, and the NMEA output to the Pi's header UART. The configuration depends on both facts: `ts2phc` reads the pulse on pin index 2, and the overlay `uart0-pi5` makes the NMEA port appear as `/dev/ttyAMA0`.

## What it does

```
NEO-M9N --NMEA (UART)--> socat -> ts2phc --+
   |                                       |
   +--1PPS (SDP2)--> i226 PHC <------------+   ts2phc sets the PHC to GPS time
                        |
                        +--> ptp4l   PTP grandmaster on lan1 (layer 2)
                        +--> chrony  NTP server with hardware timestamps,
                                     system clock steered from the PHC
```

- One i226 port carries two segments. `lan1` is untagged and holds management (SSH), PTP and NTP. `lan2` is a tagged VLAN and serves NTP only. Replies to routed clients leave on the leg where the request arrived.
- chrony also polls a few NTS servers. They steer nothing while the GPS is selected. They are an independent check that raises a falseticker if the GPS and the Internet disagree.
- A watchdog restarts `ts2phc` when the pulse stops arriving, and reloads `igc` when the NIC's time-sync interrupt is stuck (see below).

## Files

| File | Contents |
|---|---|
| `site.nix` | The values you change: host name, SSH keys, addresses, VLAN ID, NTS servers, alert command |
| `flake.nix`, `flake.lock` | Inputs and outputs. The lock pins the nixpkgs and nixos-hardware revisions that were tested |
| `configuration.nix` | Boot chain, firmware overlays, SSH, firewall |
| `network.nix` | The i226 port, the lan2 VLAN, per-leg reply routing |
| `kernel.nix` | The Raspberry Pi vendor kernel, slimmed, with 4 KiB pages |
| `timing.nix` | GPS receiver setup, `ts2phc`, `ptp4l`, `chrony`, watchdog |
| `hardware-configuration.nix`, `image.nix` | Partition labels and the SD image |

## Build and install

1. Edit `site.nix`. At least add your SSH public key (the build fails without one) and set the addresses. In a git checkout, a flake sees only the files that git tracks, so run `git add` on any file that you create.
2. Build the image on an aarch64 machine, or on an x86_64 machine that can run aarch64 builds (`boot.binfmt.emulatedSystems = [ "aarch64-linux" ];` on NixOS, or a remote aarch64 builder):

   ```
   nix build .#packages.aarch64-linux.sd-image
   ```

   The Raspberry Pi vendor kernel is not in the NixOS binary cache, so the first build compiles it. With `kernelBuildPlatform = "x86_64-linux"` in `site.nix` the kernel is cross-compiled, which is much faster than building under emulation. Set it to `null` to build natively.
3. Write the image to the card:

   ```
   zstd -d result/sd-image/*.img.zst -o timehat.img
   sudo dd if=timehat.img of=/dev/sdX bs=4M status=progress conv=fsync
   ```

4. Fit the HAT, the module and the antenna, then boot. SSH is open on `lan1` only.
5. Change the configuration later with:

   ```
   nixos-rebuild switch --flake .#timehat --target-host root@<address> --build-host <builder>
   ```

   Build on a host that has the kernel in its store, or the Pi will try to compile it.

The switch port must carry `lan1` untagged and the `lan2` VLAN tagged. If you do not need a second segment, remove `lan2` from `network.nix` and the `leg-replies` table.

## Updating the pinned inputs

`flake.lock` pins two inputs, and they move different parts of the system:

- `nixpkgs` supplies the packages and modules: chrony, linuxptp, systemd and the NixOS options.
- `nixos-hardware` supplies the Raspberry Pi vendor kernel and the board firmware.

Update them one at a time, so that you can tell which one caused a problem:

```
nix flake update nixpkgs
nix flake update nixos-hardware
```

`nix flake update` with no name moves both. Run `git diff flake.lock` to see the new revisions, and `git checkout flake.lock` to undo an update that you do not want.

Build before you deploy: `nix build .#nixosConfigurations.<hostName>.config.system.build.toplevel`, with the `hostName` from `site.nix`. Then deploy with the `nixos-rebuild` command above. If the new system misbehaves, run `nixos-rebuild switch --rollback` on the Pi.

What to expect and check:

- **A `nixos-hardware` update can change the kernel.** The kernel is not in the binary cache, so it is compiled again (see Build and install). A new kernel takes effect at the next boot. The board has no RTC, so after a reboot the server answers no clients until `ts2phc` has locked. Reboot at a quiet time.
- **New kernel options.** `kernel.nix` switches off option groups that a time server does not need. A kernel update that adds a new HAT driver brings that driver back as a module, which costs build time and nothing else. Add the option to the list if you want it gone.
- **Check the page size.** After a kernel update, `getconf PAGESIZE` must print `4096`. A different value means the override in `kernel.nix` no longer applies, and the data corruption described below can return.
- **Check the time chain.** After the reboot, confirm that `ts2phc` reaches `s2`, that `chronyc sources` shows `#* GPS`, and that `ethtool -T lan1` still lists a hardware clock (see Check that it works).
- **A `nixpkgs` update can bring a fixed `linuxptp`.** If its release sets the serial speed correctly, `ts2phc` can read the port directly, and the `gps-nmea` unit can go (see the glibc item below).

### Why `nixpkgs` follows `nixos-unstable`

The Raspberry Pi 5 support is recent in NixOS. The SD image of the 26.05 release did not have the Pi 5 boot files, and the support first arrived in the development branch that became 26.11. The flake therefore tracks `nixos-unstable`, for now.

A release branch is the better choice for a server in the long run, because it changes less between updates. Unstable moves daily, which is why `flake.lock` pins exact revisions, and why you should update one input at a time and check the result as described above.

This configuration has not been tested on a release branch. To try one, change `nixpkgs.url` in `flake.nix` (for example to `github:NixOS/nixpkgs/nixos-26.11`), run `nix flake update nixpkgs`, build the image, and check that it boots a Pi 5 and passes the checks above. Leave `system.stateVersion` as it is.

## First boot

The host comes up on the static address from `site.nix`, and you log in as root with your key on `lan1` (`ssh root@<lan1 address>`). The firewall drops SSH on `lan2`.

The GPS needs a view of the sky, and the receiver needs a fix before it sends a pulse. Until `ts2phc` reports `s2`:

- `ptp4l` and `chronyd` wait for the first lock, for at most five minutes, so that no client steps to the stale boot date.
- chrony answers NTP requests with leap indicator 3 and stratum 0, which clients discard.

If there is no lock after five minutes, `ptp4l` and `chronyd` start anyway, and chrony follows the NTS servers. The GPS becomes selectable as soon as the lock exists, within one watchdog cycle (30 s).

## Check that it works

```
journalctl --namespace=ts2phc -f
```

`ts2phc` prints one line per second. Its state is `s0` while it free-runs, `s1` while it steps the clock, and `s2` once locked. Plain `journalctl -u ts2phc` shows only the start and stop messages, because the offset lines go to a volatile journal namespace (see below).

```
ethtool -T lan1
chronyc sources
chronyc tracking
chronyc ntpdata <address of a client>
```

- `ethtool -T lan1` should list a PTP hardware clock and receive filter `all`.
- `chronyc sources` should show `#* GPS`, and `chronyc tracking` should show `Reference ID` GPS at stratum 1.
- `chronyc authdata` should list each NTS server with mode `NTS` and a non-zero `Cook` (cookie) count. A server without cookies did not complete the key exchange, so replace it in `site.nix`.
- `chronyc ntpdata` shows `Total HW TX` and `Total HW RX` per client. Compare them with `Total TX` and `Total RX`. The `TX timestamping` header line describes only the last packet.
- `tcpdump -i lan1 ether proto 0x88f7` shows the PTP messages.

If the receiver gets no data:

- `/proc/tty/driver/ttyAMA`, line `0:`, shows `rx` and `fe` (framing errors). `rx:0` means the M.2 module is not seated. A climbing `fe` means the wrong serial speed.
- The LED of the M.2 module shows the time pulse. After `gps-config` runs, there is no pulse until the receiver has a fix.

## Clients

PTP only works for clients on `lan1`, because it runs over Ethernet frames. A Linux client with an Intel NIC can use `ptp4l` and chrony like this.

`/etc/linuxptp/ptp4l.conf`:

```
[global]
network_transport   L2
delay_mechanism     E2E
clientOnly          1
time_stamping       hardware

[eth0]
```

chrony:

```
refclock PHC /dev/ptp0 tai poll 0 dpoll -2 stratum 1 refid PTP prefer
server <address of this server> iburst xleave
minsources 2
```

- `tai`: the PTP clock runs on TAI, and chrony converts it.
- `stratum 1`: a refclock is stratum 0 by default, and without this the client would advertise itself as a primary source.
- `minsources 2`: an NIC clock that no one has disciplined yet can hold UTC, which `tai` reads as 37 s behind. With one source, chrony would step the system clock to it. With the NTP source as a second opinion, it does not.
- Do not combine `hwtimestamp` for NTP and `ptp4l` on the same NIC of a client with a single transmit-timestamp slot (an Intel I210, for example). A collision makes `ptp4l` fault. Let the NTP source use software timestamps there.

## Why the stock igc driver is enough

The `igc` driver in the kernel accepts external timestamping only with both edges enabled (`PTP_STRICT_FLAGS`), so the driver rejects a request for rising edges only. The configuration works with that instead of replacing the driver:

- The receiver is set to a 50% duty cycle (a 500 ms pulse) with `ubxtool`, so the two edges are far apart.
- `ts2phc` runs with `extts_polarity both` and `ts2phc.pulsewidth 500000000`, and drops the edge whose pulse width does not match.

If you prefer the patched driver, set `ts2phc.extts_polarity rising` in `timing.nix` and remove the `pulsewidth` line.

## Problems this configuration works around

Each of these cost time to find. Each entry names the problem and the resolution, and the files carry a comment with the reason at the place where the resolution is made.

### ts2phc reads no NMEA data (glibc 2.42 or newer)

**Problem:** linuxptp sets the serial speed by writing the speed constant into `c_cflag`, and it never calls `cfsetispeed` or `cfsetospeed`. Since glibc 2.42 the speed constants are plain numbers and not flag bits. The port ends up at speed 0, the kernel runs it at 9600, and every NMEA sentence arrives as framing errors.

**Resolution:** The `gps-nmea` unit opens the port with `socat`, which sets the speed with the correct calls, and passes the NMEA output to `ts2phc` through a pseudo-terminal. A pseudo-terminal has no speed. When linuxptp sets the speed correctly, point `ts2phc` at the port again and remove `gps-nmea`.

### The first boot starts weeks in the past

**Problem:** The board has no RTC, so the system clock and the i226 clock both hold a stale date until `ts2phc` steps the i226 clock to GPS time. If chrony reads the i226 clock before that step, it follows the stale date, then sees the GPS jump by weeks, marks the GPS a falseticker, and needs many minutes to recover. If `ptp4l` starts early, it announces a GNSS-locked clock that serves the stale date, and every PTP client steps to it.

**Resolution:** `chronyd` and `ptp4l` wait for the first `s2` line from the running `ts2phc`, for at most five minutes. The GPS refclock is `noselect` until the same check passes. There is no `local` directive, so until chrony is synchronised it answers with leap indicator 3, which clients discard.

### A reset of the i226 disarms the pulse input

**Problem:** Any reset of the i226 (`igc_ptp_reset()`) clears the pin configuration for the pulse input. `ts2phc` does not notice. It waits for pulses that never come, and chrony follows a clock that runs freely. A link speed change on a running system causes such a reset.

**Resolution:** The link speed is set in the `.link` file before the link comes up, so use that and not `ethtool -s` on a running system. If the pulses stop anyway, the watchdog restarts `ts2phc`, which arms the pin again.

### The i226 stops raising its time-sync interrupt

**Problem:** The kernel logs `Tx timestamp timeout` every few seconds, the `lan1` interrupt count stops, `ptp4l` loops on `send sync failed`, and after some hours chrony drops the GPS as a falseticker. The pattern matches a race between a frequency change of the clock (`ts2phc`) and a pending transmit timestamp (`ptp4l`, chrony). It is reported on the intel-wired-lan list as "igc: fix Tx timestamp timeout caused by unlocked TIMINCA write in adjfine". Restarting `ts2phc` does not help.

**Resolution:** Reloading `igc` recovers it, and a reboot is not needed. The watchdog does this when `ts2phc` has logged no offset for 30 s and the kernel reported a timeout in the last minute, at most once every 30 minutes. If it fires often, remove `hwtimestamp lan1` from the chrony configuration first, because that removes one of the two users of the transmit timestamp.

### Received data is corrupted with 16 KiB pages

**Problem:** With the 16 KiB page size of the vendor defconfig, data that the i226 received under sustained full-rate load sometimes reached user space with a valid TCP checksum and wrong content. TLS failed with `bad record mac`, and downloads failed or resumed past the end of the file. Ruled out: checksum offload, GRO, the TLS cipher, CPU load and the network path. PCIe AER and the NIC error counters stayed at zero. This was seen on one board.

**Resolution:** The kernel is built with 4 KiB pages (`kernel.nix`). If you change the kernel, run parallel full-rate HTTPS downloads and search for `bad record mac` before you trust a different page size.

### ubxtool read-back looks like a receiver reset

**Problem:** Without a layer, `ubxtool -g KEY` asks RAM, battery-backed RAM, flash and the defaults at once, and the RAM reply is often lost. The output then shows only the default value, which looks as if the module had reset.

**Resolution:** `gps-config` reads the RAM layer only (`KEY,0`) and retries a missing reply. It also writes the configuration to RAM only (`-z KEY,VAL,1`), so nothing reaches the flash of the module and the configuration is applied from scratch at every boot.

### ts2phc fills the SD card with journal writes

**Problem:** `ts2phc` logs one line per second. On an SD card that was gigabytes written per day for a few megabytes of text, because every journal entry has unique fields and dirties several pages of the journal file.

**Resolution:** `ts2phc` logs to its own journal namespace, which is held in RAM and capped at 10 MB. Read it with `journalctl --namespace=ts2phc`.

## Kernel notes

The Raspberry Pi vendor kernel is needed because the stock Pi 5 device tree has no UARTs on the RP1 chip, and the GNSS receiver is on one. `kernel.nix` builds it from `bcm2712_defconfig` only, with the sound, RTC, camera, wireless and similar subsystems switched off. That cuts the build to a fraction of the default, and none of those subsystems has a use on a time server. The list of switched-off options has to grow when a kernel update adds a new HAT driver, or the driver is built again. That costs build time and nothing else.

The kernel version comes from the pinned `nixos-hardware` revision in `flake.lock`. Updating that input updates the kernel.

## Notes on `site.nix`

- `notifyCommand`: set this to a command that sends a message, for example a wrapper around `ntfy` or `mail`. The watchdog calls it with the message and a priority (`high` for an `igc` reload, `urgent` after ten minutes without a pulse).
- `ntsServers`: use servers that are near you, and at least three.
- `kernelBuildPlatform`: see Build and install.

## In operation

This example is a live, working configuration with the site specifics stripped out (hostnames, addresses, keys, and the base profiles of the network it runs on). It should boot and work as it is, after you set `site.nix`. The original runs on a Raspberry Pi 5 (4 GB) with a TimeHAT v6 and the NEO-M9N module, on the revisions in `flake.lock`.

Figures from that server, measured overnight in November 2026 with the setup above:

| Stage | Measured |
|---|---|
| GPS pulse against the i226 clock (`ts2phc`) | rms 12.5 ns, worst sample 571 ns |
| `ptp4l` on a PTP client's Intel I210, over three switches that do not support PTP | rms 46 to 65 ns, worst about 150 ns |
| Path delay as the client measures it | about 5.5 µs, steady to a few ns except for one queueing burst in the night |
| chrony on that client, PTP refclock | standard deviation 25 ns |
| Virtual machines on that client (`ptp_kvm`) | standard deviation about 100 to 120 ns |
| The same client over NTP with hardware timestamps | standard deviation 7.2 µs |

These numbers are scatter, which is how steady a clock is against its source. They do not measure accuracy against UTC, because nothing independent checks that here. Switches without PTP support add path asymmetry that PTP cannot see, so the true offset to UTC is likely a few hundred ns, though not measured.

Two other points from running it:

- The pulse input of the i226 was stable for days at a time. The `igc` interrupt wedge described above appeared once after about six days of uptime, and the watchdog's `igc` reload recovered it.
- Before `ts2phc` moved to a volatile journal, the offset lines alone caused several gigabytes of journal writes a day on the SD card.
