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
