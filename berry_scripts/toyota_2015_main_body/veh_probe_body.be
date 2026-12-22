# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — GATED active-test bit probe.
#
# Try veh_probe_driver_door first: it sends the one published driver-door frame
# (the same bit as this probe's defaults). Use this probe if that one fails.
#
# Purpose: find the 2015 Corolla's door/trunk control bits (driver-door-only
# unlock, trunk) WITHOUT Techstream. It pulses ONE control bit of KWP
# InputOutputControlByLocalIdentifier (0x30) LID 0x11 per run, then releases it,
# and logs the ECU's 0x758 reply. You watch the car and note what moved.
#
# Frame layout (community-known, NOT yet confirmed on this car):  40 05 30 11 00 <c1> <c2> 00
#   c1 = 0x80 lock all, c1 = 0x40 unlock all (published, unverified here)
#   c1 = 0x20 driver door only (published for a Prius Plug-in, unverified here)
#   c2 = 0x80 trunk (published as the Prius hatch, unverified here)
# This probe sets exactly one bit: c<BYTE> = (1 << BIT).
#
# SAFETY:
#   * Does nothing unless ARMED = true (edit, re-upload, run, then set back).
#   * Same fail-closed RPM/speed gate as veh_unlock_safe (engine off, parked).
#   * Only transmits to 0x750. One bit, 500 ms pulse, then all-bits-released.
#   * Stand beside the car with the key fob; an unknown bit may sound the
#     alarm, fold mirrors or unlock doors. Never run it unattended.
#   * Start with BYTE = 1, BIT = 5, then 0..4 (next to the known lock/unlock bits).
#
# Runtime: COUNT = 1 (one bit) fits the default 10 s budget. Each extra bit
# adds ~2.7 s: raise Scripts > max runtime first if you raise COUNT.
#
# Record a CAN Monitor trace (Save CSV) while running to keep the raw 0x758
# replies; this script's log also prints them.

var ARMED    = false
var BYTE     = 1      # control byte index 1 or 2 (c1 / c2)
var BIT      = 5      # first bit to probe (0..7)
var COUNT    = 1      # bits to probe this run (BIT, BIT+1, ...)
var PULSE_MS = 500
var GAP_MS   = 300
var RELEASE  = '4005301100000000'

import string

# >>> lib:obd_interlock (generated from berry_scripts/_lib/obd_interlock.be — do not edit)
# --- OBD-II RPM / speed interlock (fail CLOSED) -----------------------------
# Single source of truth: berry_scripts/_lib/obd_interlock.be. Copied into each
# script between the lib:obd_interlock markers by tools/build_berry_packs.py.
# The including script must `import string` BEFORE this region.
# uds() reply format is normalised (spaces/colons/newlines removed, upper-case)
# so a header, missing spaces or an NRC can never be mistaken for "no reply".
#
# Two entry points:
#   is_safe_to_actuate()               11-bit OBD only (0x7E0 -> 0x7E8). ~2 s worst case.
#   is_safe_to_actuate_dual(tx, rx)    11-bit AND 29-bit OBD (e.g. 0x18DA10F1 ->
#                                      0x18DAF110). ~4 s worst case. For cars that
#                                      may answer OBD only on 29-bit ids (2023+
#                                      Honda): "no answer" on one addressing must
#                                      not hide a running engine on the other.
# Both block on any running / moving / unreadable / negative reading.

def compact_hex(s)
  var out = ''
  var i = 0
  while i < size(s)
    var c = s[i]
    if c != ' ' && c != ':' && c != '\n' && c != '\r'
      out += c
    end
    i += 1
  end
  return string.toupper(out)
end

# Judges one uds()/uds_ext() reply (call right after the request: reads uds_nrc).
# Returns nil  -> no reply at all (ECM asleep / ignition OFF)
#         -1   -> reply present but unreadable / negative  (caller BLOCKS)
#         >= 0 -> raw PID data bytes as an integer
def obd_parse_pid(raw, request, positive_prefix, nbytes)
  if raw == nil
    # uds() returns nil for BOTH "no answer" and a negative response.
    # uds_nrc < 0: no answer (ECM asleep = parked). uds_nrc >= 0: the ECM is
    # awake but refused the PID -> treat as unreadable and fail closed.
    if uds_nrc >= 0
      log('OBD ' + request + ': negative response NRC ' + str(uds_nrc))
      return -1
    end
    return nil
  end
  var h = compact_hex(str(raw))
  if size(h) == 0
    # uds() signals "no answer" with nil (handled above). A non-nil empty
    # reply is unexplained, so treat it as unreadable and fail CLOSED.
    log('OBD ' + request + ': empty reply')
    return -1
  end
  var at = string.find(h, positive_prefix)
  if at < 0 || size(h) < at + size(positive_prefix) + nbytes * 2
    log('OBD ' + request + ': unreadable reply [' + str(raw) + ']')
    return -1
  end
  var v = 0
  var k = 0
  while k < nbytes
    var b = at + size(positive_prefix) + k * 2
    v = v * 256 + int('0x' + h[b .. b + 1])
    k += 1
  end
  return v
end

# 11-bit OBD request to the engine computer (0x7E0 -> 0x7E8).
def obd_pid_value(request, positive_prefix, nbytes)
  var raw = uds(0x7E0, 0x7E8, request)
  return obd_parse_pid(raw, request, positive_prefix, nbytes)
end

# 29-bit OBD request to the engine computer (e.g. 0x18DA10F1 -> 0x18DAF110).
def obd_pid_value_29(tx, rx, request, positive_prefix, nbytes)
  var raw = uds_ext(tx, rx, request)
  return obd_parse_pid(raw, request + ' (29-bit)', positive_prefix, nbytes)
end

# Logs one reading and says whether it allows actuation.
def obd_rpm_ok(label, rpm_raw)
  if rpm_raw == nil
    log(label + ': no reply (ECM asleep / ignition OFF)')
  elif rpm_raw < 0
    log('BLOCKED: RPM reply unreadable — failing closed')
    return false
  elif rpm_raw > 0
    log('BLOCKED: engine running (RPM=' + str(rpm_raw / 4) + ')')
    return false
  else
    log(label + ': 0')
  end
  return true
end

def obd_speed_ok(label, spd)
  if spd == nil
    log(label + ': no reply (ECM asleep / ignition OFF)')
  elif spd < 0
    log('BLOCKED: speed reply unreadable — failing closed')
    return false
  elif spd > 0
    log('BLOCKED: vehicle moving (' + str(spd) + ' km/h)')
    return false
  else
    log(label + ': 0 km/h')
  end
  return true
end

def is_safe_to_actuate()
  if !obd_rpm_ok('OBD RPM', obd_pid_value('01 0C', '410C', 2))
    return false
  end
  return obd_speed_ok('OBD Speed', obd_pid_value('01 0D', '410D', 1))
end

def is_safe_to_actuate_dual(tx29, rx29)
  if !obd_rpm_ok('OBD RPM', obd_pid_value('01 0C', '410C', 2))
    return false
  end
  if !obd_rpm_ok('OBD RPM (29-bit)', obd_pid_value_29(tx29, rx29, '01 0C', '410C', 2))
    return false
  end
  if !obd_speed_ok('OBD Speed', obd_pid_value('01 0D', '410D', 1))
    return false
  end
  return obd_speed_ok('OBD Speed (29-bit)', obd_pid_value_29(tx29, rx29, '01 0D', '410D', 1))
end
# <<< lib:obd_interlock

def tx_750(tag, hex8)
  if !can_tx(0x750, false, hex8)
    log('BLOCKED: nothing sent, WiCAN may not transmit on CAN (set CAN Interface on, Normal, 500 kbit/s)')
    return nil
  end
  var rsp = can_rx(0x758, 350)  # raw frame: obd_isotp_rx() drops 0x58-led replies
  log('[' + tag + '] TX ' + hex8 + ' -> 0x758 ' + (rsp != nil ? str(rsp) : 'none'))
  emit('probe', tag, hex8, rsp != nil ? str(rsp) : 'none')
  return rsp
end

def frame_for(byte_index, bit)
  var v = string.format('%02X', 1 << bit)
  if byte_index == 1
    return '4005301100' + v + '0000'
  end
  return '400530110000' + v + '00'
end

if !ARMED
  log('veh_probe_body: not armed (set ARMED = true, re-upload, stand by the car)')
  return
end
if BYTE != 1 && BYTE != 2
  log('veh_probe_body: BYTE must be 1 or 2')
  return
end
if !is_safe_to_actuate()
  emit('script', 'blocked', 'reason', 'engine_or_speed')
  return
end

var i = 0
while i < COUNT
  var bit = BIT + i
  if bit > 7
    break
  end
  var tag = 'c' + str(BYTE) + '_bit' + str(bit)
  log('>>> ' + tag + ' (mask 0x' + string.format('%02X', 1 << bit) + ') — watch the car')
  tx_750(tag, frame_for(BYTE, bit))
  sleep_ms(PULSE_MS)
  tx_750(tag + '_release', RELEASE)
  sleep_ms(GAP_MS)
  i += 1
end
log('veh_probe_body: done')
