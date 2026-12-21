# SPDX-License-Identifier: MPL-2.0
# READ-ONLY interlock-addressing probe for 2023-2025 Honda (Pilot 4th gen first).
# Run this BEFORE any actuation script is written for this pack.
#
# Why: the shared OBD interlock (berry_scripts/_lib/obd_interlock.be) asks the
# engine computer for RPM / speed on 11-bit 0x7E0 -> 0x7E8 and treats "no answer"
# as "ECM asleep = parked = safe". Honda's enhanced diagnostics use 29-bit ids
# (0x18DA<target>F1, PGM-FI = 0x10). If this car answers OBD only on 29-bit ids,
# the 11-bit interlock would read "asleep" even with the engine running and
# FAIL OPEN. This probe checks both addressings and says which one answers.
#
# Sends only OBD Mode 01 reads (RPM 01 0C, speed 01 0D). No session change,
# no writes, no can_tx. Run it twice and paste both logs into an issue / chat:
#   a) engine IDLING in Park   (must show RPM on 11-bit 0x7E8)
#   b) car locked and asleep (~10 min after locking with the fob)

var PGMFI_TX = 0x18DA10F1   # tester F1 -> PGM-FI 0x10 (opendbc: Ecu.programmedFuelInjection)
var PGMFI_RX = 0x18DAF110

def show(tag, r)
  if r != nil
    log(tag + ': reply [' + str(r) + ']')
    return true
  end
  if uds_nrc >= 0
    log(tag + ': negative response ' + uds_nrc_str(uds_nrc))
  else
    log(tag + ': no answer')
  end
  return false
end

var std_rpm = show('11-bit 0x7E0 01 0C (RPM)', uds(0x7E0, 0x7E8, '01 0C'))
var std_spd = show('11-bit 0x7E0 01 0D (speed)', uds(0x7E0, 0x7E8, '01 0D'))
var ext_rpm = show('29-bit 0x18DA10F1 01 0C (RPM)', uds_ext(PGMFI_TX, PGMFI_RX, '01 0C'))
var ext_spd = show('29-bit 0x18DA10F1 01 0D (speed)', uds_ext(PGMFI_TX, PGMFI_RX, '01 0D'))

if std_rpm && std_spd
  log('verdict: 11-bit OBD answers -> the shared interlock can read this car (if this was the idling run)')
elif ext_rpm || ext_spd
  log('verdict: ONLY 29-bit answers -> an 11-bit-only interlock would FAIL OPEN here; scripts must use is_safe_to_actuate_dual')
else
  log('verdict: nothing answered (expected when asleep; if the engine was running, check CAN settings: Normal mode, 500 kbit/s)')
end
emit('script', 'done', 'value', 'veh_probe_obd_ok')
