{
  config,
  lib,
  pkgs,
  site,
  ...
}:

# The time chain.
#
# The i226 latches the GPS pulse on SDP2. The TimeHAT wires the pulse of its
# M.2 GNSS module to that pin. The NMEA output of the receiver says which second
# the pulse belongs to. ts2phc uses the pulse and the NMEA output to set the
# clock of the i226 to GPS time.
#
# Everything else reads the clock of the i226:
#   - ptp4l serves it as PTP grandmaster on lan1.
#   - chrony steers the system clock from it, and serves NTP with the hardware
#     timestamps of the i226.
#
# The clock of the i226 runs on TAI, as PTP expects. chrony is told this with
# the `tai` option, and it needs the leap-second table to calculate the offset.
# ts2phc needs the table too, because it converts the UTC time in the NMEA
# output to TAI.

let
  # The name that the .link file in network.nix gives the i226.
  nic = "lan1";
  # The NMEA port that the uart0-pi5 overlay creates.
  gpsPort = "/dev/ttyAMA0";
  # This is the power-on default of the NEO-M9N, and it is left unchanged. A
  # reboot of the Pi does not power-cycle the module. A baud rate that was set
  # in the RAM of the module would therefore outlive the boot that set it, and
  # the next boot would use the wrong rate.
  gpsBaud = "38400";

  # The pseudo-terminal that carries the NMEA output from gps-nmea to ts2phc.
  #
  # Why ts2phc does not read the port itself: it cannot set the speed of a
  # serial port. It writes the speed constant into c_cflag, and since glibc 2.42
  # the constants are plain numbers rather than flag bits, so the port ends up
  # at speed 0 and the kernel runs it at 9600.
  #
  # socat sets the speed with cfsetispeed and cfsetospeed (its ispeed and ospeed
  # options; its b38400 option has the same fault as ts2phc) and passes the
  # output on through a pseudo-terminal, which has no speed. Its raw and rawer
  # options clear the speed again, so the port is made raw with cfmakeraw.
  #
  # Once linuxptp sets the speed with those calls, point ts2phc at the port
  # again and remove the gps-nmea unit.
  nmeaPty = "/run/gps-nmea";

  # A stable name for the clock of the i226. The onboard Ethernet can register a
  # clock too, and the numbers of /dev/ptpN follow the probe order.
  phc = "/dev/ptp-i226";

  # The units of the time chain wait for the i226 by this name, and they stop
  # with it when igc is reloaded.
  nicDevice = "sys-subsystem-net-devices-${nic}.device";

  # The table that converts between UTC and the TAI of the i226 clock. ts2phc,
  # ptp4l and chrony all read this one file, so they agree on the offset.
  leapSeconds = "${pkgs.tzdata}/share/zoneinfo/leap-seconds.list";

  # The configuration keys for time pulse 1 of the NEO-M9N: a 1 Hz pulse with a
  # rising edge on the UTC second. Every key that the chain depends on is set
  # here, and none is left to the defaults of the receiver. Periods and lengths
  # are in microseconds, and the cable delay is in nanoseconds.
  #
  # The 50% duty cycle matters later in the chain. The stock igc driver
  # timestamps both edges of the pulse, and ts2phc tells the edges apart by the
  # pulse width that it is given below. With the default pulse of 100 ms in the
  # receiver, ts2phc would still lock, but on the edge that it saw first, and
  # that edge could be the wrong one.
  #
  # DYNMODEL 2 is the stationary platform model. The antenna does not move, and
  # the position solution, and with it the timing, is steadier when the receiver
  # knows that.
  gpsKeys = [
    "CFG-TP-TP1_ENA,1" # pulse output on
    "CFG-TP-PULSE_DEF,0" # period, not frequency
    "CFG-TP-PULSE_LENGTH_DEF,1" # length, not ratio
    "CFG-TP-PERIOD_TP1,1000000" # 1 Hz
    "CFG-TP-PERIOD_LOCK_TP1,1000000" # 1 Hz once locked
    "CFG-TP-LEN_TP1,0" # no pulse until locked
    "CFG-TP-LEN_LOCK_TP1,500000" # 500 ms once locked
    "CFG-TP-USE_LOCKED_TP1,1" # use the *_LOCK_ values once locked
    "CFG-TP-SYNC_GNSS_TP1,1" # sync the pulse to GNSS time
    "CFG-TP-ALIGN_TO_TOW_TP1,1" # edge on the second
    "CFG-TP-POL_TP1,1" # rising edge marks the second
    "CFG-TP-TIMEGRID_TP1,0" # UTC
    "CFG-TP-ANT_CABLEDELAY,15" # 3 m of coax at about 5 ns per metre
    "CFG-NAVSPG-DYNMODEL,2" # stationary
  ];

  # Send an alert through site.notifyCommand, or only write it to the journal
  # when none is set. The watchdog and nothing else calls this.
  notify = ''
    notify() {
      echo "$1" >&2
      ${lib.optionalString (site.notifyCommand != null) ''${site.notifyCommand} "$1" "$2" || true''}
    }
  '';

  # Configure the receiver at every boot, in RAM only. This is layer 1 of the
  # receiver. By default, ubxtool writes to RAM, battery-backed RAM and flash.
  # Nothing is saved in the module. This unit is the configuration, and it
  # applies the configuration from scratch each time. The unit fails, and so it
  # holds ts2phc back, unless the receiver acknowledges every key and the pulse
  # width and the platform model read back with the values that were set.
  gpsConfig = pkgs.writeShellApplication {
    name = "gps-config";
    runtimeInputs = [
      pkgs.gpsd # ubxtool
      pkgs.gnugrep
    ];
    text = ''
      # Talk directly to the serial port, because there is no gpsd on this host.
      # -P 32.01 is the protocol version of the NEO-M9N, so ubxtool does not
      # have to probe for it. -w 3 waits up to 3 s for the answers.
      ubx() {
        ubxtool -f ${gpsPort} -s ${gpsBaud} -P 32.01 -w 3 "$@"
      }

      # A framing error on the port can garble one acknowledgement although the
      # receiver took the key, so the keys are sent again before the unit
      # fails. The unit itself must not be restarted for this: systemd fails
      # the start jobs of gps-nmea and ts2phc at the first failure, and the
      # chain would stay down. The keys go to RAM only, so sending them again
      # is harmless.
      for _ in 1 2 3; do
        out=$(ubx ${lib.concatMapStringsSep " " (kv: "-z ${kv},1") gpsKeys})
        acks=$(grep -c "UBX-ACK-ACK" <<< "$out") || acks=0
        if (( acks == ${toString (builtins.length gpsKeys)} )) && ! grep -q "UBX-ACK-NAK" <<< "$out"; then
          break
        fi
        echo "receiver did not acknowledge every key ($acks acknowledged):" >&2
        echo "$out" >&2
      done
      if (( acks != ${toString (builtins.length gpsKeys)} )) || grep -q "UBX-ACK-NAK" <<< "$out"; then
        exit 1
      fi

      # Read the RAM layer only (",0"). Without a layer, ubxtool asks all four
      # layers at once and the RAM answer can be lost among them. A reply can
      # also be dropped on its own, so a missing answer is retried before the
      # unit fails.
      for _ in 1 2 3; do
        back=$(ubx -g CFG-TP-LEN_LOCK_TP1,0 -g CFG-NAVSPG-DYNMODEL,0)
        if grep -q "CFG-TP-LEN_LOCK_TP1/0x40050005 val 500000" <<< "$back" \
          && grep -q "CFG-NAVSPG-DYNMODEL/0x20110021 val 2" <<< "$back"; then
          echo "GPS configured: 1 Hz, 500 ms pulse, stationary"
          exit 0
        fi
      done
      echo "receiver read back without the 500 ms pulse or the stationary model:" >&2
      echo "$back" >&2
      exit 1
    '';
  };

  # use_syslog is 0 in both configuration files. The -m option already prints to
  # stdout, which journald keeps, and syslog would record every line a second
  # time.
  ts2phcConf = pkgs.writeText "ts2phc.conf" ''
    [global]
    use_syslog              0
    leapfile                ${leapSeconds}
    ts2phc.nmea_serialport  ${nmeaPty}
    # Both edges arrive. ts2phc uses the width given here to recognise the
    # falling edge and drop it. The unit is nanoseconds, and the value is the
    # 500 ms pulse that is set above. This is a global option. ts2phc rejects it
    # in a port section.
    ts2phc.pulsewidth       500000000

    [${nic}]
    # SDP2: the M.2 GNSS module's pulse.
    ts2phc.pin_index        2
    # The stock igc driver accepts external timestamping only with both edges
    # (PTP_STRICT_FLAGS) and rejects a rising-only request.
    ts2phc.extts_polarity   both
  '';

  ptp4lConf = pkgs.writeText "ptp4l.conf" ''
    [global]
    use_syslog              0
    leapfile                ${leapSeconds}
    # This host is a grandmaster only. It never takes time from the network, so
    # it never steers the clock, and it cannot compete with ts2phc for the
    # clock.
    serverOnly              1
    # These values advertise a clock that is locked to GNSS within 250 ns. They
    # are static. ptp4l cannot see the receiver, so the values stay the same if
    # the GPS is lost. The view that chrony has of the same clock is what shows
    # that case.
    clockClass              6
    clockAccuracy           0x22
    timeSource              0x20
    # Use Ethernet frames on lan1. The clients share lan1 at layer 2, and a
    # client NIC that is a bridge port has no IP address to receive UDP on.
    network_transport       L2
    # E2E is the only delay mechanism that crosses bridges and switches that
    # do not support PTP.
    delay_mechanism         E2E
    # Software timestamps carry the latency of the driver and the scheduler, so
    # they would waste the accuracy of the i226 clock.
    time_stamping           hardware
    # The interval is 2^-3 s, which means eight sync messages per second. A
    # higher rate than the default of one a second gives the servo of each
    # client more samples, so it settles faster and follows disturbances
    # sooner.
    logSyncInterval         -3

    [${nic}]
  '';

  # The board has no RTC, so the clock of the i226 holds a stale date until
  # ts2phc steps it to GPS time. This check passes once ts2phc reports a lock
  # (state s2). Only lines from the running ts2phc process count, because a lock
  # logged before an igc reload says nothing about the new clock. It runs as
  # root, because journalctl without read access prints nothing.
  gpsLocked = pkgs.writeShellScript "gps-locked" ''
    pid=$(systemctl show --property=MainPID --value ts2phc.service)
    [ "$pid" != 0 ] &&
      journalctl --namespace=ts2phc _PID="$pid" --output=cat | grep --quiet " s2 "
  '';

  # The journal is polled and not followed, because at boot the journal of the
  # namespace does not exist yet when the wait starts, and journalctl --follow
  # then never sees it. The wait gives up after 5 min and exits 1. A unit that
  # runs it needs a TimeoutStartSec above 5 min.
  waitForGpsLock = pkgs.writeShellScript "wait-for-gps-lock" ''
    for _ in $(seq 300); do
      ${gpsLocked} && exit 0
      sleep 1
    done
    exit 1
  '';

  # The GPS refclock is noselect in the configuration and becomes selectable
  # only here, after a lock. An unlocked clock of the i226 reads the boot date,
  # and chrony would select it as the only source while the network sources are
  # unreachable. The noselect flag is field 4 of `chronyc -c selectdata`.
  selectGpsIfLocked = pkgs.writeShellScript "select-gps-if-locked" ''
    if ${gpsLocked} &&
      ${pkgs.chrony}/bin/chronyc -c selectdata | grep --quiet '^[^,]*,GPS,[^,]*,N,'; then
      ${pkgs.chrony}/bin/chronyc selectopts GPS -noselect
    fi
  '';
in
{
  # The number in /dev/ptpN follows the probe order, so every unit uses this
  # symlink, which matches the clock of the igc driver.
  services.udev.extraRules = ''
    SUBSYSTEM=="ptp", DRIVERS=="igc", SYMLINK+="ptp-i226"
  '';

  systemd.services.gps-config = {
    description = "Configure the GPS receiver's time pulse";
    wantedBy = [ "multi-user.target" ];
    before = [ "ts2phc.service" ];
    after = [ "dev-ttyAMA0.device" ];
    requires = [ "dev-ttyAMA0.device" ];
    serviceConfig = {
      Type = "oneshot";
      # The unit stays active after the script exits. The units that require it
      # then stay up, and the receiver is not configured a second time.
      RemainAfterExit = true;
      ExecStart = lib.getExe gpsConfig;
    };
  };

  # This unit starts after gps-config, so the two never share the port. If it
  # restarts, ts2phc finds the new pseudo-terminal through the link by itself.
  systemd.services.gps-nmea = {
    description = "Pass the GPS receiver's NMEA output to ts2phc";
    requires = [ "gps-config.service" ];
    after = [ "gps-config.service" ];
    serviceConfig = {
      ExecStart =
        let
          port = lib.concatStringsSep "," [
            gpsPort
            "ispeed=${gpsBaud}"
            "ospeed=${gpsBaud}"
            "cfmakeraw" # raw mode, and the speed set above stays
            "clocal=1" # ignore the modem lines
          ];
          pty = lib.concatStringsSep "," [
            "pty"
            "rawer"
            "link=${nmeaPty}"
          ];
        in
        "${lib.getExe pkgs.socat} -u ${port} ${pty}";
      Restart = "always";
      RestartSec = 5;
    };
  };

  # This unit disciplines the clock of the i226 to the GPS.
  systemd.services.ts2phc = {
    description = "Discipline the i226 clock to GPS";
    wantedBy = [ "multi-user.target" ];
    requires = [ "gps-nmea.service" ];
    after = [
      "gps-nmea.service"
      nicDevice
    ];
    bindsTo = [ nicDevice ];
    serviceConfig = {
      ExecStart = "${pkgs.linuxptp}/bin/ts2phc -f ${ts2phcConf} -s nmea -m";
      Restart = "always";
      RestartSec = 5;
      # The offset line is one entry a second, and on flash the journal costs
      # far more writes than the text is long: every entry has unique fields,
      # so each one dirties several pages of the journal file. The namespace
      # has a journal of its own, which is held in RAM (below).
      LogNamespace = "ts2phc";
    };
  };

  # The journal of the ts2phc namespace. It is volatile, so the one-a-second
  # offset lines never reach the card, and it is capped, so they cannot fill the
  # RAM. Read it with `journalctl --namespace=ts2phc`; a plain journalctl does
  # not show it. The namespace instance reads this file and not journald.conf,
  # and the NixOS module sets a restart trigger for journald.conf only, so the
  # trigger for this file is set here.
  environment.etc."systemd/journald@ts2phc.conf".text = ''
    [Journal]
    Storage=volatile
    RuntimeMaxUse=10M
  '';
  systemd.services."systemd-journald@".restartTriggers = [
    config.environment.etc."systemd/journald@ts2phc.conf".source
  ];

  # Two faults stop the pulses from reaching ts2phc, and each needs its own fix.
  #
  # Any reset of the i226 clears its pulse timestamping, and ts2phc does not
  # notice this. It waits for pulses that never come, while chrony follows a
  # clock that runs freely. A restart of ts2phc arms the pin again.
  #
  # The i226 can also stop raising its time-sync interrupt. That interrupt
  # carries the pulse events and the transmit timestamps, so both stop, and the
  # kernel logs "Tx timestamp timeout" every few seconds from then on. A race in
  # igc between a frequency change of the clock (ts2phc) and a transmit
  # timestamp (ptp4l, chrony) matches this. It is reported on the intel-wired-lan
  # list as "igc: fix Tx timestamp timeout caused by unlocked TIMINCA write in
  # adjfine". A restart of ts2phc does not recover the interrupt. A reload of
  # igc does. A reboot would too, but this machine has no RTC and would serve a
  # stale date until the GPS locks.
  #
  # The watchdog tells the two apart; the recovery rules are in its script.
  systemd.services.ts2phc-watchdog = {
    description = "Recover ts2phc when the i226 stops delivering pulses";
    wantedBy = [ "multi-user.target" ];
    path = [
      pkgs.gnugrep
      pkgs.kmod
      pkgs.systemd
    ];
    script = ''
      ${notify}

      reload_igc() {
        modprobe -r igc
        modprobe igc
        udevadm settle
        for _ in $(seq 30); do
          [ "$(cat /sys/class/net/${nic}/operstate 2>/dev/null)" = up ] && break
          sleep 1
        done
        # ts2phc and ptp4l are bound to the device, so they stopped with it
        # and do not start again by themselves. chronyd holds the removed
        # clock open and set up hardware timestamping on the removed device.
        # ts2phc starts first, because chronyd waits for it to lock.
        systemctl start ts2phc.service ptp4l.service
        systemctl restart chronyd.service
      }

      poll=30 # seconds between checks, and the window that has to hold a pulse
      reload_gap=1800 # at least this many seconds between igc reloads
      urgent_after=$((600 / poll)) # silent checks in a row that make 10 minutes

      # ts2phc logs one offset line for every pulse.
      pulse_seen() {
        journalctl --namespace=ts2phc --unit=ts2phc.service --since=-"$poll"s --output=cat | grep -q " offset "
      }

      igc_timing_out() {
        journalctl --dmesg --since=-60s --output=cat | grep -q "Tx timestamp timeout"
      }

      # Recovery when no pulse arrives within a poll interval:
      #   - Reload igc if the kernel logged a transmit timestamp timeout in the
      #     last minute. The reload takes the link down for a few seconds, so it
      #     runs at most once in $reload_gap, and every reload sends a
      #     notification.
      #   - Otherwise restart ts2phc. This also happens while the receiver has
      #     no fix and sends no pulse, and costs nothing.
      #   - Ten minutes without a pulse sends a notification too, because
      #     chrony has then left the GPS for the network sources.
      #
      # The first check is 2 min after boot, which gives the receiver time to
      # start.
      sleep 120
      silent=0
      last_reload=0
      while true; do
        if pulse_seen; then
          silent=0
          # chronyd leaves the GPS unselectable when it started before the
          # lock.
          ${selectGpsIfLocked}
        else
          silent=$((silent + 1))
          now=$(date +%s)
          if igc_timing_out && [ $((now - last_reload)) -ge "$reload_gap" ]; then
            notify "ntp: i226 time-sync interrupt stuck, reloading igc" high
            last_reload=$now
            reload_igc
          else
            echo "no ts2phc offset in $poll s; restarting it"
            systemctl restart ts2phc.service
          fi
          if [ "$silent" -eq "$urgent_after" ]; then
            notify "ntp: no GPS pulse for 10 minutes, the clock is off GPS" urgent
          fi
        fi
        sleep "$poll"
      done
    '';

    # This is one long-running unit and not a timer. A timer that fires every
    # 30 s makes the manager log a start and a finish each time, which is
    # thousands of journal entries a day for a check that almost never acts.
    serviceConfig.Restart = "always";
  };

  # The PTP grandmaster for lan1. The unit wants ts2phc and does not require it.
  # If the GPS chain stops, the clients keep a clock that runs freely but was
  # disciplined recently. That is better for them than losing their master
  # completely.
  systemd.services.ptp4l = {
    description = "PTP grandmaster on ${nic}";
    wantedBy = [ "multi-user.target" ];
    wants = [ "ts2phc.service" ];
    after = [
      "ts2phc.service"
      nicDevice
    ];
    bindsTo = [ nicDevice ];
    serviceConfig = {
      # Before ts2phc steps the clock of the i226, ptp4l would serve its stale
      # date as a GNSS-locked grandmaster, and every PTP client on lan1 would
      # step to it. If the GPS does not lock in 5 min, ptp4l starts anyway and
      # serves a clock that runs freely, as it does when the GPS chain stops.
      ExecStartPre = "-${waitForGpsLock}";
      TimeoutStartSec = "6min";
      ExecStart = "${pkgs.linuxptp}/bin/ptp4l -f ${ptp4lConf} -m";
      Restart = "always";
      RestartSec = 5;
    };
  };

  services.chrony = {
    enable = true;
    # The sources are in extraConfig, because the per-server option of the module
    # cannot carry the poll interval.
    servers = [ ];
    # This option is kept for the cookie store that it adds. With the store, a
    # restart does not repeat every NTS key exchange.
    enableNTS = true;
    # The module's makestep allows a step only for the first few updates and
    # cannot express an unlimited count. Its line is turned off and the
    # directive is written in extraConfig.
    makestep.enable = false;

    extraConfig = ''
      # These servers are polled every 64 to 128 s. They are a cross-check and
      # not a source of time.
      ${lib.concatMapStringsSep "\n" (s: "server ${s} iburst nts minpoll 6 maxpoll 7") site.ntsServers}

      # The board has no RTC, so every boot starts weeks in the past, and a
      # large error can arrive after the first few updates. Allow a step at any
      # time when the error is larger than 1 s.
      makestep 1.0 -1

      # The board has no RTC, so it boots with a stale date. The key exchange at
      # startup would then reject the certificates of the servers as not yet
      # valid, and chrony would back off before it tries again. This option
      # skips the validity dates until the clock has been updated once. The
      # key exchange at startup comes before that first update.
      nocerttimecheck 1

      # The clock of the i226, which ts2phc keeps on GPS time. chrony reads it four
      # times per second (dpoll -2) and filters the readings to one sample per
      # second (poll 0). noselect is removed at runtime once ts2phc has
      # locked; see selectGpsIfLocked.
      refclock PHC ${phc} poll 0 dpoll -2 tai refid GPS prefer noselect

      # Use hardware timestamps for NTP on the i226. The tagged leg is covered
      # too, because the kernel reports the physical interface with each
      # timestamp.
      hwtimestamp ${nic}

      # chrony needs the leap-second table to convert the TAI clock of the i226
      # (the tai option above) to UTC.
      leapseclist ${leapSeconds}

      # Serve every leg. The firewall decides who can reach it. There is no
      # local directive: without orphan it serves the system clock as stratum
      # 1 while chrony is unsynchronised, which after a boot is the stale date
      # until the first step. Unsynchronised replies carry leap 3 instead, and
      # clients discard them.
      allow
    '';
  };

  systemd.services.chronyd = {
    wants = [ "ts2phc.service" ];
    after = [ "ts2phc.service" ];
    serviceConfig = {
      # Turning on hardware timestamping on a NIC needs CAP_NET_ADMIN. The
      # module leaves that capability out of its bounding set. Without it,
      # chrony falls back to software timestamps and says so only in its log.
      CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];

      # If chrony reads the clock of the i226 before ts2phc steps it, it follows
      # the stale date, then sees the GPS jump by weeks against the NTS servers.
      # It marks the GPS a falseticker, and the step leaves the error bound of
      # the GPS above the maximum distance, so the GPS stays unselectable until
      # the bound decays. If the GPS does not lock in 5 min, chronyd starts
      # anyway with the GPS unselectable and follows the NTS servers, and the
      # watchdog makes the GPS selectable when ts2phc locks. Both scripts run
      # outside the sandbox of chronyd (the + prefix) to read the journal.
      ExecStartPre = "-+${waitForGpsLock}";
      ExecStartPost = "-+${selectGpsIfLocked}";

      # The wait above can take 5 min, and systemd would cut it off at 90 s.
      TimeoutStartSec = "6min";
    };
  };
}
