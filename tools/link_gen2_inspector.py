#!/usr/bin/env python3
"""
OpenCaddie — Arccos Link Gen 2 BLE GATT Inspector & Packet Logger (Windows/macOS/Linux)

Usage:
  pip install bleak
  python tools/link_gen2_inspector.py --scan
  python tools/link_gen2_inspector.py --address AA:BB:CC:DD:EE:FF --duration 120 --out capture.json
  python tools/link_gen2_inspector.py --address AA:BB:CC:DD:EE:FF --write <char-uuid> "01 02 03"

Exports a JSON report matching the iOS BleGattInspector schema so captured UUIDs
and byte layouts can be patched directly into Resources/link_gen2_protocol.json.
"""

from __future__ import annotations

import argparse
import asyncio
import datetime as dt
import json
import sys
from typing import Any

try:
    from bleak import BleakClient, BleakScanner
except ImportError:
    print("Missing dependency: bleak. Install with:\n  pip install bleak", file=sys.stderr)
    sys.exit(1)

HINT_SUBSTRINGS = ("arccos", "link", "caddie", "2acqz")
KNOWN_SERVICES = {
    "00001800-0000-1000-8000-00805f9b34fb": "Generic Access",
    "00001801-0000-1000-8000-00805f9b34fb": "Generic Attribute",
    "0000180a-0000-1000-8000-00805f9b34fb": "Device Information",
    "0000180f-0000-1000-8000-00805f9b34fb": "Battery Service",
    "0000fe59-0000-1000-8000-00805f9b34fb": "Nordic Secure DFU",
    "00001530-1212-efde-1523-785feabcd123": "Nordic Legacy DFU",
    "6e400001-b5a3-f393-e0a9-e50e24dcca9e": "Nordic UART Service (NUS)",
}


def now_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).isoformat()


def hex_str(data: bytes | bytearray) -> str:
    return " ".join(f"{b:02X}" for b in data)


def parse_hex(raw: str) -> bytes:
    cleaned = raw.replace("0x", "").replace(" ", "").replace("-", "").replace(":", "")
    return bytes.fromhex(cleaned)


async def scan_devices(timeout: float) -> list[Any]:
    print(f"Scanning BLE peripherals for {timeout:.0f}s...")
    discovered = await BleakScanner.discover(timeout=timeout, return_adv=True)
    rows = []
    for addr, (dev, adv) in discovered.items():
        name = dev.name or adv.local_name or "Unnamed"
        uuids = [u.lower() for u in (adv.service_uuids or [])]
        likely = any(h in name.lower() for h in HINT_SUBSTRINGS) or any(
            u.startswith("0000fe59") or u.startswith("00001530") or u.startswith("6e400001")
            for u in uuids
        )
        rows.append((not likely, -(adv.rssi or -999), name, addr, adv.rssi, uuids))
    rows.sort()

    print(f"\nFound {len(rows)} devices:")
    print(f"{'MATCH':<6} {'RSSI':<6} {'ADDRESS':<20} {'NAME':<28} SERVICES")
    print("-" * 92)
    for not_likely, _, name, addr, rssi, uuids in rows:
        tag = "*" if not not_likely else ""
        print(f"{tag:<6} {str(rssi):<6} {addr:<20} {name[:27]:<28} {', '.join(uuids)}")
    return rows


async def inspect_device(address: str, duration: int, out_path: str, writes: list[tuple[str, str]]) -> None:
    packets: list[dict[str, Any]] = []
    markers: list[dict[str, Any]] = []
    services_report: list[dict[str, Any]] = []

    print(f"Connecting to {address}...")
    async with BleakClient(address) as client:
        dev_name = address
        print(f"Connected: {client.is_connected}")

        notify_chars = []
        for svc in client.services:
            svc_entry = {
                "uuid": svc.uuid,
                "label": KNOWN_SERVICES.get(svc.uuid.lower(), "Custom Service"),
                "characteristics": [],
            }
            print(f"\nService {svc.uuid} ({svc_entry['label']})")
            for ch in svc.characteristics:
                props = list(ch.properties)
                val_hex = None
                val_utf8 = None
                if "read" in props:
                    try:
                        raw = await client.read_gatt_char(ch.uuid)
                        val_hex = hex_str(raw)
                        try:
                            val_utf8 = raw.decode("utf-8")
                        except UnicodeDecodeError:
                            val_utf8 = None
                    except Exception as exc:
                        val_hex = f"<read-error: {exc}>"

                descs = []
                for d in ch.descriptors:
                    d_hex = None
                    try:
                        d_raw = await client.read_gatt_descriptor(d.handle)
                        d_hex = hex_str(d_raw)
                    except Exception:
                        pass
                    descs.append({"uuid": d.uuid, "valueHex": d_hex})

                svc_entry["characteristics"].append({
                    "uuid": ch.uuid,
                    "serviceUUID": svc.uuid,
                    "properties": props,
                    "isNotifying": False,
                    "lastValueHex": val_hex,
                    "lastValueUTF8": val_utf8,
                    "descriptors": descs,
                })
                print(f"  Char {ch.uuid}  props={props}  value={val_hex or '-'}")
                if "notify" in props or "indicate" in props:
                    notify_chars.append(ch.uuid)
            services_report.append(svc_entry)

        def make_handler(char_uuid: str):
            def _handler(_sender: Any, data: bytearray) -> None:
                entry = {
                    "id": f"pkt-{len(packets) + 1}",
                    "timestamp": now_iso(),
                    "direction": "RX",
                    "characteristicUUID": char_uuid,
                    "hex": hex_str(data),
                    "byteCount": len(data),
                    "note": "",
                }
                packets.append(entry)
                print(f"[{entry['timestamp']}] RX {char_uuid} ({len(data)}B): {entry['hex']}")
            return _handler

        for uuid in notify_chars:
            try:
                await client.start_notify(uuid, make_handler(uuid))
                print(f"Subscribed to notify: {uuid}")
            except Exception as exc:
                print(f"Could not subscribe to {uuid}: {exc}")

        for char_uuid, payload_hex in writes:
            payload = parse_hex(payload_hex)
            await client.write_gatt_char(char_uuid, payload)
            entry = {
                "id": f"pkt-{len(packets) + 1}",
                "timestamp": now_iso(),
                "direction": "TX",
                "characteristicUUID": char_uuid,
                "hex": hex_str(payload),
                "byteCount": len(payload),
                "note": "CLI write",
            }
            packets.append(entry)
            print(f"[{entry['timestamp']}] TX {char_uuid}: {entry['hex']}")

        print(f"\nLogging notifications for {duration}s. Press pin button or tap a club sensor now!")
        print("Type a label + Enter to insert a marker (e.g. 'pin button', 'tapped driver'), or wait for timeout.")

        loop = asyncio.get_running_loop()

        async def read_stdin() -> None:
            while True:
                line = await loop.run_in_executor(None, sys.stdin.readline)
                label = line.strip()
                if not label:
                    continue
                marker = {"timestamp": now_iso(), "label": label}
                markers.append(marker)
                print(f"[MARK] {marker['timestamp']} — {label}")

        stdin_task = asyncio.create_task(read_stdin())
        try:
            await asyncio.sleep(duration)
        finally:
            stdin_task.cancel()

        for uuid in notify_chars:
            try:
                await client.stop_notify(uuid)
            except Exception:
                pass

    report = {
        "capturedAt": now_iso(),
        "platform": sys.platform,
        "deviceName": dev_name,
        "deviceIdentifier": address,
        "services": services_report,
        "packets": packets,
        "userMarkers": markers,
    }
    with open(out_path, "w", encoding="utf-8") as fh:
        json.dump(report, fh, indent=2)
    print(f"\nSaved {len(packets)} packets and {len(markers)} markers to {out_path}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Arccos Link Gen 2 BLE GATT Inspector")
    parser.add_argument("--scan", action="store_true", help="Scan for nearby BLE devices")
    parser.add_argument("--timeout", type=float, default=10.0, help="Scan timeout seconds")
    parser.add_argument("--address", type=str, help="BLE device address/UUID to inspect")
    parser.add_argument("--duration", type=int, default=90, help="Packet capture duration seconds")
    parser.add_argument("--write", nargs=2, action="append", metavar=("CHAR_UUID", "HEX"), default=[],
                        help="Send a hex payload to a characteristic after subscribing")
    parser.add_argument("--out", type=str, default="link_gen2_capture.json", help="Output JSON report path")
    args = parser.parse_args()

    if args.scan or not args.address:
        asyncio.run(scan_devices(args.timeout))
        if not args.address:
            return

    asyncio.run(inspect_device(args.address, args.duration, args.out, args.write))


if __name__ == "__main__":
    main()
