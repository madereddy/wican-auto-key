# SPDX-License-Identifier: MPL-2.0
# <PACK_ID> — Dark-lot walk-up unlock: OBD RPM/speed gate + welcome lights + unlock.
# PLACEHOLDER (starter pack): logs only, transmits nothing. The interlock helpers below
# are generated from berry_scripts/_lib/obd_interlock.be (tools/build_berry_packs.py):
# never edit that region by hand. Only fill in the frames after the bring-up steps in
# README.md, and keep the `is_safe_to_actuate()` call BEFORE any can_tx().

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

log('veh_unlock_safe: placeholder — no verified frames for <PACK_ID> yet')

# When filling this in, keep this shape (then set the status to "unverified" in
# vehicle.json and add the CAN ids you use to allowed_can_tx_ids):
#
#   var UNLOCK_FRAME = '................'   # 8 hex bytes, captured from the car
#   var LIGHTS_ON    = '................'
#   var LIGHTS_OFF   = '................'
#
#   if !is_safe_to_actuate()
#     emit('script', 'blocked', 'reason', 'engine_or_speed')
#     return
#   end
#   ... can_tx(0x7xx, false, LIGHTS_ON) / UNLOCK_FRAME ...
#   sleep_ms(...)                          # total worst case must stay <= 8.5 s
#   ... can_tx(0x7xx, false, LIGHTS_OFF)   # always end with lights OFF
#   emit('script', 'done', 'value', 'veh_unlock_safe_ok')
