# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Safe Trunk / Hatch Pop
# Refuses to fire if Engine RPM > 0 or Vehicle Speed > 0, or if the ECM reply
# cannot be parsed (fail closed). No reply at all = ECM asleep = parked.

import string

var TRUNK_FRAME = '4005301100008000'

# >>> lib:obd_interlock (generated from berry_scripts/_lib/obd_interlock.be — do not edit)
# --- OBD-II RPM / speed interlock (fail CLOSED) -----------------------------
# Single source of truth: berry_scripts/_lib/obd_interlock.be. Copied into each
# script between the lib:obd_interlock markers by tools/build_berry_packs.py.
# The including script must `import string` BEFORE this region.
# uds() reply format is normalised (spaces/colons/newlines removed, upper-case)
# so a header, missing spaces or an NRC can never be mistaken for "no reply".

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

# Returns nil  -> no reply at all (ECM asleep / ignition OFF)
#         -1   -> reply present but unreadable / negative  (caller BLOCKS)
#         >= 0 -> raw PID data bytes as an integer
def obd_pid_value(request, positive_prefix, nbytes)
  var raw = uds(0x7E0, 0x7E8, request)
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

def is_safe_to_actuate()
  var rpm_raw = obd_pid_value('01 0C', '410C', 2)
  if rpm_raw == nil
    log('OBD RPM: no reply (ECM asleep / ignition OFF)')
  elif rpm_raw < 0
    log('BLOCKED: RPM reply unreadable — failing closed')
    return false
  elif rpm_raw > 0
    log('BLOCKED: engine running (RPM=' + str(rpm_raw / 4) + ')')
    return false
  else
    log('OBD RPM: 0')
  end

  var spd = obd_pid_value('01 0D', '410D', 1)
  if spd == nil
    log('OBD Speed: no reply (ECM asleep / ignition OFF)')
  elif spd < 0
    log('BLOCKED: speed reply unreadable — failing closed')
    return false
  elif spd > 0
    log('BLOCKED: vehicle moving (' + str(spd) + ' km/h)')
    return false
  else
    log('OBD Speed: 0 km/h')
  end

  return true
end
# <<< lib:obd_interlock

def send_750_and_log(tag, hex8)
  obd_claim(0x750, 0x758)
  can_tx(0x750, false, hex8)
  var rsp = obd_isotp_rx(350)
  obd_release()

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
  end
  return rsp
end

if !is_safe_to_actuate()
  emit('script', 'blocked', 'reason', 'engine_or_speed')
  return
end

send_750_and_log('trunk_1', TRUNK_FRAME)
sleep_ms(250)
send_750_and_log('trunk_2', TRUNK_FRAME)
log('veh_trunk: sent')
emit('script', 'done', 'value', 'veh_trunk_ok')
