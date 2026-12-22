# Simulated WiCAN PRO v6 scripting bindings for tools/test_berry_behaviour.py.
# The runner prepends this file (with @@SCENARIO@@ replaced by a JSON string) to
# the script under test and runs the result in the upstream `berry` interpreter.
# Every binding call is printed as one `@@<json list>` line the runner parses.
#
# Bindings follow https://docs.meatpi.com/wican-pro/tools/scripts/ . Things the
# firmware has that upstream Berry lacks are stubbed here: log, sleep_ms, millis,
# emit, uds*, obd_*, dtc_*, can_tx, can_rx and the uds_ok / uds_nrc / uds_pending globals.
# NOT stubbed (also missing upstream): a global `format()` (docs example uses it,
# our scripts use string.format) and `obd_rx` (does not exist) - a script
# using them fails to compile here, which is the intended signal.
import json

var __sc = json.load('@@SCENARIO@@')
var __clock = 0
var uds_ok = false
var uds_nrc = -1       # -1 = "no answer" is what the scripts assume; see README
var uds_pending = false

def __rec(l)
  print('@@' + json.dump(l))
end

def __lookup(section, key)
  if __sc.contains(section) && __sc[section].contains(key)
    return __sc[section][key]
  end
  return nil
end

# Scenario section 'uds' answers both uds() and uds_ext(). A scenario that also
# has a 'uds_ext' section answers 29-bit requests from that section ONLY, so a
# test can model a car that answers OBD on one addressing and not the other.
def __uds_common(name, tx, rx, req)
  var section = 'uds'
  if name == 'uds_ext' && __sc.contains('uds_ext')
    section = 'uds_ext'
  end
  var e = __lookup(section, str(req))
  var reply = nil
  uds_nrc = -1
  if e != nil
    if e.contains('reply')
      reply = e['reply']
    end
    if e.contains('nrc')
      uds_nrc = e['nrc']
    end
  end
  uds_ok = reply != nil
  __rec([name, tx, rx, req, reply])
  return reply
end

def uds(tx, rx, req)
  return __uds_common('uds', tx, rx, req)
end

def uds_ext(tx, rx, req)
  return __uds_common('uds_ext', tx, rx, req)
end

def uds_nrc_str(n)
  return 'NRC ' + str(n)
end

var __last_tx = ''

# Firmware (script_engine b_can_tx): true once the frame is queued, false when the
# CAN node may not talk. A true frame may still go unacknowledged on the wire.
# Scenario 'can_tx_refused': true refuses every frame.
def can_tx(id, ext, hex)
  if __sc.contains('can_tx_refused') && __sc['can_tx_refused']
    __last_tx = ''
    __rec(['can_tx_refused', id, ext, hex])
    return false
  end
  __last_tx = str(hex)
  __rec(['can_tx', id, ext, hex])
  return true
end

# One raw frame as spaced hex, or nil. Scenario 'rx_by_tx' {can_tx payload (as
# sent): 0x758 reply or null} answers per request frame (a key that is present
# wins, even with null = silence); anything else falls back to 'rx'.
def can_rx(id, ms)
  var reply = nil
  if id == 0x758 && __last_tx != ''
    if __sc.contains('rx_by_tx') && __sc['rx_by_tx'].contains(__last_tx)
      reply = __sc['rx_by_tx'][__last_tx]
    elif __sc.contains('rx')
      reply = __sc['rx']
    end
  end
  __rec(['can_rx', ms, reply])
  return reply
end

def obd_claim(tx, rx, ext)
  __rec(['obd_claim', tx, rx])
  return true
end

def obd_release()
  __rec(['obd_release'])
end

def obd_request(hexreq, ms)
  __rec(['obd_request', hexreq, ms])
  return nil
end

def obd_isotp_tx(hex, ms)
  __rec(['obd_isotp_tx', hex, ms])
end

# The firmware's ISO-TP receiver knows normal addressing only, so it drops every
# Toyota 0x758 reply (they lead with the 0x58 address byte). Always silent here.
def obd_isotp_rx(ms)
  __rec(['obd_isotp_rx', ms, nil])
  return nil
end

def dtc_scan()
  __rec(['dtc_scan'])
  return nil
end

def dtc_clear(codes, mode)
  __rec(['dtc_clear'])
end

def dtc_desc(code)
  return ''
end

def sleep_ms(ms)
  if ms > 60000
    raise 'value_error', 'sleep_ms: max 60000 ms per call'
  end
  __clock += ms
  __rec(['sleep_ms', ms])
end

def millis()
  return __clock
end

def log(msg)
  __rec(['log', str(msg)])
end

def emit(source, name, key, value)
  __rec(['emit', source, name, key, value])
end

# ---- script under test follows ----
