#!/usr/bin/env python3
"""
Quick laptop sanity test for WiCAN PRO v6 HTTP-over-BLE (FFF0 / FFF3 / FFF4).
Requires: pip install bleak

Usage:
    python3 tools/ble_ping_test.py --path /api/info
    python3 tools/ble_ping_test.py --run-script veh_lights
"""
import argparse
import asyncio
import json
import struct
from bleak import BleakClient, BleakScanner

SVC_UUID = "0000fff0-0000-1000-8000-00805f9b34fb"
OUT_UUID = "0000fff3-0000-1000-8000-00805f9b34fb"
IN_UUID = "0000fff4-0000-1000-8000-00805f9b34fb"

MAGIC = 0x57
VERSION = 0x02
TYPE_REQ = 1
TYPE_REQ_BODY = 2
TYPE_RSP = 3
TYPE_RSP_BODY = 4


def pack_frame(ftype: int, flags: int, seq: int, payload: bytes) -> bytes:
    header = struct.pack("<BBBBHH", MAGIC, VERSION, ftype, flags, seq, len(payload))
    return header + payload


async def main():
    parser = argparse.ArgumentParser(description="WiCAN PRO v6 HTTP-over-BLE CLI tester")
    parser.add_argument("--path", default="/api/info", help="GET path starting with /api/")
    parser.add_argument("--run-script", default=None, help="Optional Berry script name to POST to /api/scripts/run")
    args = parser.parse_args()

    print("Scanning for WiCAN PRO (service FFF0)...")
    devices = await BleakScanner.discover(timeout=6.0, service_uuids=[SVC_UUID])
    if not devices:
        print("No WiCAN PRO found. Ensure BLE is enabled and no client is on WiCAN Wi-Fi AP.")
        return

    target = devices[0]
    print(f"Connecting to {target.name} ({target.address})...")

    rx_buf = bytearray()
    rsp_status = None
    rsp_body = bytearray()
    done = asyncio.Event()

    def on_notify(_sender, data: bytearray):
        nonlocal rsp_status
        rx_buf.extend(data)
        while len(rx_buf) >= 8:
            if rx_buf[0] != MAGIC or rx_buf[1] != VERSION:
                del rx_buf[0]
                continue
            _, _, ftype, flags, _seq, plen = struct.unpack("<BBBBHH", rx_buf[:8])
            if len(rx_buf) < 8 + plen:
                return
            payload = bytes(rx_buf[8 : 8 + plen])
            del rx_buf[: 8 + plen]
            if ftype == TYPE_RSP:
                head = json.loads(payload.decode("utf-8", errors="replace"))
                rsp_status = head.get("s")
            elif ftype == TYPE_RSP_BODY:
                rsp_body.extend(payload)
                if flags & 0x01:
                    done.set()

    async with BleakClient(target) as client:
        await client.start_notify(OUT_UUID, on_notify)

        if args.run_script:
            body_bytes = json.dumps({"name": args.run_script}).encode("utf-8")
            head_bytes = json.dumps({
                "m": "POST",
                "p": "/api/scripts/run",
                "ct": "application/json",
                "len": len(body_bytes),
            }).encode("utf-8")
            await client.write_gatt_char(IN_UUID, pack_frame(TYPE_REQ, 0, 1, head_bytes), response=True)
            await client.write_gatt_char(IN_UUID, pack_frame(TYPE_REQ_BODY, 0x01, 1, body_bytes), response=True)
        else:
            head_bytes = json.dumps({"m": "GET", "p": args.path}).encode("utf-8")
            await client.write_gatt_char(IN_UUID, pack_frame(TYPE_REQ, 0, 1, head_bytes), response=True)

        await asyncio.wait_for(done.wait(), timeout=10.0)
        print(f"HTTP {rsp_status}")
        print(rsp_body.decode("utf-8", errors="replace"))


if __name__ == "__main__":
    asyncio.run(main())
