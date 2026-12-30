# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — door LOCK-STATE read probe.
#
# Purpose: find which byte of the body ECU's data reports the real door lock
# state, so the app can show "locked" from the car instead of "last command
# sent". It only READS: KWP ReadDataByLocalIdentifier (0x21) for 48 local
# identifiers (LIDs) starting at START, and logs every positive (0x61) reply as
#   lockprobe 21 <LID>: <reply hex>
# Nothing is actuated; no output-control (0x30) frame is ever sent.
#
# This script reads 0x01-0x30; veh_probe_lockstate_31, _61, _91 and _c1 read
# the next ranges. The app's Bring-Up Checklist runs all five with the doors
# locked, unlocked and locked again, and compares them: a byte that is the same
# in both locked reads but different in the unlocked one follows the lock state.
#
# 2015 Corolla (2026-12-30): 09 0A 0B 0D 11 12 13 14 15 20 answer in 0x01-0x30
# and no byte that was read followed the locks.
#
# SAFETY: it transmits (read requests) on 0x750 only, so it carries the same
# fail-closed RPM/speed gate as veh_unlock_safe. Run it parked, engine off.

var START = 0x01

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

# >>> lib:toyota_lockstate (generated from berry_scripts/_lib/toyota_lockstate.be — do not edit)
# --- Toyota body-ECU lock-state reads (KWP 21, read-only) --------------------
# Single source of truth: berry_scripts/_lib/toyota_lockstate.be. Copied into the
# veh_probe_lockstate*.be scripts by tools/build_berry_packs.py. The including
# script must `import string` and have the obd_interlock region BEFORE this one.
#
# Frame layout (extended addressing, as the other 0x750 scripts):
#   40 02 21 <LID> 00 00 00 00   -> reply on 0x758: .. 61 <LID> <data...>
# Replies are read as raw frames (can_rx): obd_isotp_rx() drops them, because
# they lead with an address byte. A reply of up to 11 bytes is read whole (one
# more frame); of a longer one only the first 3 data bytes are kept, and the
# rest is declined with a flow-control "overflow" frame.
#
# Runtime: 48 reads x (100 + 30) ms + ~2 s interlock = ~8.3 s worst case.

var RX_MS = 100    # wait per read
var REST_MS = 30   # wait for the second frame of a reply

# -1 = WiCAN did not transmit, 0 = silent, 1 = answered, 2 = refused (7F 21),
# 3 = odd reply
def read_lid(lid)
  var lh = string.format('%02X', lid)
  if !can_tx(0x750, false, '400221' + lh + '00000000')
    return -1
  end
  var rsp = can_rx(0x758, RX_MS)
  if rsp == nil
    return 0
  end
  var h = compact_hex(str(rsp))
  if size(h) >= 6 && h[2] == '1'
    if h[3] == '0' && h[4] == '0' && string.find('6789AB', h[5]) >= 0
      can_tx(0x750, false, '4030000000000000')
      var rest = can_rx(0x758, REST_MS)
      if rest != nil
        var r = compact_hex(str(rest))
        if size(r) > 4 && r[2] == '2'
          h += r[4..]
        end
      end
    else
      can_tx(0x750, false, '4032000000000000')
    end
  end
  if string.find(h, '61' + lh) >= 0
    log('lockprobe 21 ' + lh + ': ' + h)
    return 1
  end
  if string.find(h, '7F21') >= 0
    return 2
  end
  log('lockprobe 21 ' + lh + ' (odd reply): ' + h)
  return 3
end

# Reads the 48 LIDs from first on. Call only after is_safe_to_actuate().
def read_lids(first)
  var counts = [0, 0, 0, 0]
  var last = first
  var i = 0
  while i < 48
    var lid = first + i
    if lid > 0xFF
      break
    end
    var r = read_lid(lid)
    if r < 0
      log('BLOCKED: nothing sent, WiCAN may not transmit on CAN (set CAN Interface on, Normal, 500 kbit/s)')
      return
    end
    counts[r] = counts[r] + 1
    last = lid
    i += 1
  end
  log(string.format('lockprobe: done LIDs 0x%02X-0x%02X: %d answered, %d refused, %d silent, %d odd',
      first, last, counts[1], counts[2], counts[0], counts[3]))
  if last < 0xFF
    log(string.format('lockprobe: next START = 0x%02X', last + 1))
  end
end
# <<< lib:toyota_lockstate

if !is_safe_to_actuate()
  emit('script', 'blocked', 'reason', 'engine_or_speed')
  return
end
read_lids(START)
