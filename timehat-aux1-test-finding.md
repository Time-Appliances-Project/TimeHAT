# TimeHAT AUX1 PPS timestamp fix

Found on December 14, 2026 during Switchberry v6 PPS testing. The change belongs in the TimeHAT `igc` driver.

## What changed

The Intel i226 timestamps both transitions of a PPS pulse. The TimeHAT driver checks the GPIO level to choose which edge to report. In the existing AUX1 handler, rejecting an edge returned before reading the two hardware timestamp registers. AUX1 then produced zero events in the baseline test even though the same input worked on AUX0.

The patch records the decision to discard the edge, reads `IGC_AUXSTMPL1` and `IGC_AUXSTMPH1` regardless of that decision, and calls `ptp_clock_event()` only for accepted edges. AUX0 already follows this sequence. The patch leaves the GPIO level check and edge selection as they were.

## Bench verification

The TimeHAT v6 ran Raspberry Pi kernel `6.12.62+rpt-rpi-2712` and the installed `igc-6.12.0-ppsfix.1` driver. The receiver had a 3D GPS fix. TimeHAT OUT went to Switchberry user SMA1, and Switchberry user SMA4 returned to TimeHAT IN. On the TimeHAT, SDP2 carries onboard GPS PPS and SDP1 carries the SMA return.

| Driver and pin assignment | AUX0 events | AUX1 events |
| --- | ---: | ---: |
| Installed driver, AUX0 on SDP1 and AUX1 on SDP2 | 13 | 0 |
| Trial driver, same assignment | 20 | 20 |
| Trial driver, AUX0 on SDP2 and AUX1 on SDP1 | 21 | 20 |

Both assignments on the trial driver produced one timestamp per second per channel within the capture windows. With AUX0 on GPS and AUX1 on the SMA return, the TimeHAT also stayed GPS-disciplined while driving Switchberry's SMA1 and recording both inputs. With Switchberry locked to that reference at 100 mHz, 65 same-second GPS/return pairs measured a median return delay of 45 ns and a standard deviation of 8.1 ns. The delay includes the bench signal paths and cable delays.

## Packaged driver

The fix ships in [the 6.12.62 driver ZIP](intel-igc-ppsfix_rpi5_6.12.62.zip) as DKMS version `6.12.0-ppsfix.2`. To review the implementation, open `src/igc_main.c` in the ZIP and find the `IGC_TSICR_AUTT1` handler. The raw captures and scripts are under `~/test/dual-gps/aux1-driver` on the TimeHAT.

The trial driver was loaded temporarily. The TimeHAT returned to its installed driver after the test, and Switchberry returned to its original timing configuration.
