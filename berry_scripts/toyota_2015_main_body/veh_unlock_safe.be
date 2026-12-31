# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Dark-Lot Safe Walk-Up Unlock
# 1. Checks Engine ECM (0x7E0/0x7E8) for RPM (01 0C) and Speed (01 0D).
#    - Parked / Ignition OFF: ECM asleep (no reply) -> safe to proceed.
#    - Engine Running or Moving (RPM > 0 or Speed > 0) -> ABORT immediately.
#    - Any reply that cannot be parsed (format, header, NRC) -> ABORT (fail closed).
# 2. Turns on welcome exterior headlights, unlocks the DRIVER DOOR ONLY, and
#    releases the lights cleanly inside WiCAN PRO's default 10-second Berry
#    runtime budget. The other doors stay locked (veh_unlock opens them all).
#
# The driver-door frame was confirmed by the owner on a 2015 Corolla
# (2026-12-30, veh_probe_driver_door after an app lock). It is sent again only
# when nothing answered, exactly as in that test: on some cars a second
# driver-door unlock opens the other doors too.
# After locking with the KEY FOB this car ignores unlock frames: lock with
# veh_lock for walk-up to work.

import string

var UNLOCK_FRAME   = '4005301100200000'  # Driver door only (all doors: 4005301100400000)
var LIGHTS_ON      = '4005301500400000'
var LIGHTS_OFF     = '4005301500000000'
var LIGHTS_HOLD_MS = 4000                # Worst case ~8.35 s incl. 2 OBD timeouts + 5x 350 ms rx (10 s budget)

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

# Returns nil when WiCAN refused to transmit, '' when nothing answered,
# otherwise the raw reply. The reply is read as a raw frame:
# obd_isotp_rx() drops 0x758 replies, because they lead with the 0x58 address
# byte and it only knows normal ISO-TP addressing.
def send_750_and_log(tag, hex8)
  if !can_tx(0x750, false, hex8)
    log('0x750 [' + tag + '] not sent: WiCAN refused the frame')
    return nil
  end
  var rsp = can_rx(0x758, 350)

  if rsp != nil
    if string.find(rsp, '7F 30') >= 0
      log('0x758 [' + tag + '] NEGATIVE: ' + rsp)
    elif string.find(rsp, '70') >= 0
      log('0x758 [' + tag + '] POSITIVE: ' + rsp)
    else
      log('0x758 [' + tag + '] RX: ' + rsp)
    end
  else
    log('0x758 [' + tag + '] RX: none')
    return ''
  end
  return rsp
end

if !is_safe_to_actuate()
  emit('script', 'blocked', 'reason', 'engine_or_speed')
  return
end

# An answer means the body ECU is awake: unlock at once. Only a silent (still
# sleeping) one gets the pause and the second wake-up frame first.
var awake = send_750_and_log('lights_wake', LIGHTS_ON)
if awake == nil || awake == ''
  sleep_ms(200)
  send_750_and_log('lights_on', LIGHTS_ON)
  sleep_ms(150)
end

var first = send_750_and_log('unlock_1', UNLOCK_FRAME)
var sent = first != nil
if first == nil || first == ''
  sleep_ms(250)
  sent = send_750_and_log('unlock_2', UNLOCK_FRAME) != nil || sent
end
if sent
  log('veh_unlock_safe: welcome lights + unlock complete')
  sleep_ms(LIGHTS_HOLD_MS)
else
  log('BLOCKED: unlock not sent, WiCAN may not transmit on CAN (set CAN Interface on, Normal, 500 kbit/s)')
end
send_750_and_log('lights_off', LIGHTS_OFF)
if sent
  emit('script', 'done', 'value', 'veh_unlock_safe_ok')
end
