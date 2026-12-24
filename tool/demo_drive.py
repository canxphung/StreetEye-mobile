#!/usr/bin/env python3
"""Drives the Android emulator's GPS along a StreetEye route, for demos and manual tests.

The default trip is the seeded `bk` demo region (backend data/demo.json): from the
Bach Khoa gate on Ly Thuong Kiet to 300 To Hien Thanh, 1.3 km, with a pothole, a
roadwork, a flood and a landmark turn cue on the way. A bump is simulated over the
pothole so the trip review (E1) has a bump to confirm.

    python3 tool/demo_drive.py            # park at the start, press Enter to drive
    python3 tool/demo_drive.py --speed 40
    python3 tool/demo_drive.py --to 10.7725,106.6980 --bump-at 300

While driving, type a command and press Enter:
    b  bump now      p  pause / resume      +  /  -  speed ±5 km/h      q  quit

The app plans its route from its own GPS fix, so start this script first, then
tap the locate button on the map (B2) before searching for the destination.

Heading and speed go through the emulator's gRPC API (`pip install grpcio`).
Without grpcio the script falls back to `adb emu geo fix`, which sends no heading:
the route still plays, but hazard alerts and turn cues need a heading and stay quiet.
Reads STREETEYE_API from dart_defines.local.json, or from --api / $STREETEYE_API.
"""

from __future__ import annotations

import argparse
import glob
import json
import math
import os
import queue
import re
import shutil
import struct
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# Keep in step with the `bk` region in the backend's data/demo.json.
DEMO_FROM = (10.7725, 106.65751)  # Bach Khoa gate, southbound lane of Ly Thuong Kiet
DEMO_TO = (10.777303, 106.664643)  # "300 Tô Hiến Thành" as VietMap places it
DEMO_BUMPS = [120.0]  # the seeded pothole
DEMO_SEARCH = '300 Tô Hiến Thành'

KNOT = 0.514444  # m/s. The emulator reads GpsState.speed as knots, whatever its proto says.
BUMP_SCALE = 3.2  # times gravity along gravity: over the app's 2.5 g threshold
BUMP_SECONDS = 0.15


def parse_point(text: str) -> tuple[float, float]:
    try:
        lat, lng = (float(v) for v in text.split(','))
    except ValueError:
        raise argparse.ArgumentTypeError('use LAT,LNG, e.g. 10.7725,106.65751') from None
    if not (-90 <= lat <= 90 and -180 <= lng <= 180):
        raise argparse.ArgumentTypeError('latitude or longitude out of range')
    return lat, lng


def haversine(a: tuple[float, float], b: tuple[float, float]) -> float:
    la1, la2 = math.radians(a[0]), math.radians(b[0])
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin(math.radians(b[1] - a[1]) / 2) ** 2
    return 6371000 * 2 * math.atan2(math.sqrt(h), math.sqrt(1 - h))


def bearing(a: tuple[float, float], b: tuple[float, float]) -> float:
    la1, la2 = math.radians(a[0]), math.radians(b[0])
    d = math.radians(b[1] - a[1])
    y = math.sin(d) * math.cos(la2)
    x = math.cos(la1) * math.sin(la2) - math.sin(la1) * math.cos(la2) * math.cos(d)
    return (math.degrees(math.atan2(y, x)) + 360) % 360


class Route:
    """A polyline of (lat, lng) points walked by distance."""

    def __init__(self, points: list[tuple[float, float]]):
        self.points = [p for i, p in enumerate(points) if i == 0 or haversine(points[i - 1], p) > 0.05]
        self.cum = [0.0]
        for a, b in zip(self.points, self.points[1:]):
            self.cum.append(self.cum[-1] + haversine(a, b))
        self.length = self.cum[-1]

    def at(self, s: float) -> tuple[tuple[float, float], float]:
        """Position and heading `s` metres along the route."""
        s = max(0.0, min(s, self.length))
        k = next((k for k in range(1, len(self.points)) if self.cum[k] >= s), len(self.points) - 1)
        a, b = self.points[k - 1], self.points[k]
        span = self.cum[k] - self.cum[k - 1]
        t = 0.0 if span == 0 else (s - self.cum[k - 1]) / span
        return (a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])), bearing(a, b)


def load_api(arg: str | None) -> str:
    api = arg or os.environ.get('STREETEYE_API')
    defines = ROOT / 'dart_defines.local.json'
    if not api and defines.exists():
        api = json.loads(defines.read_text(encoding='utf-8')).get('STREETEYE_API')
    if not api:
        sys.exit('No backend URL: set STREETEYE_API in dart_defines.local.json, $STREETEYE_API or --api.')
    return api.rstrip('/')


def fetch_route(api: str, start: tuple[float, float], end: tuple[float, float]) -> Route:
    body = json.dumps({'origin': {'latitude': start[0], 'longitude': start[1]},
                       'destination': {'latitude': end[0], 'longitude': end[1]}}).encode()
    request = urllib.request.Request(api + '/api/v1/maps/route', body, {'Content-Type': 'application/json'})
    try:
        # Render's free tier can take a minute to wake up.
        with urllib.request.urlopen(request, timeout=90) as response:
            data = json.load(response)
    except urllib.error.HTTPError as error:
        sys.exit(f'The backend refused the route: HTTP {error.code}.')
    except (urllib.error.URLError, TimeoutError) as error:
        sys.exit(f'Could not reach the backend: {error}.')
    coordinates = data['paths'][0]['points']['coordinates']
    return Route([(lat, lng) for lng, lat in coordinates])


def sdk_tool(*parts: str) -> str:
    sdk = os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT') or str(Path.home() / 'Android' / 'Sdk')
    path = Path(sdk, *parts)
    return str(path) if path.exists() else (shutil.which(parts[-1]) or parts[-1])


class Emulator:
    """GPS and accelerometer of one running emulator, over gRPC when possible."""

    def __init__(self, serial: str):
        self.serial = serial
        self.adb = sdk_tool('platform-tools', 'adb')
        self._grpc = self._connect_grpc(serial)
        self.has_heading = self._grpc is not None
        self.gravity = self._read_gravity()

    def _connect_grpc(self, serial: str):
        try:
            import grpc  # noqa: PLC0415 - optional dependency
        except ImportError:
            return None
        port = serial.rsplit('-', 1)[-1]
        roots = [os.environ.get('XDG_RUNTIME_DIR', f'/run/user/{os.getuid()}' if hasattr(os, 'getuid') else ''),
                 str(Path.home() / 'Library' / 'Caches' / 'TemporaryItems'),
                 os.path.join(os.environ.get('LOCALAPPDATA', ''), 'Temp')]
        for ini in (f for root in roots if root for f in glob.glob(os.path.join(root, 'avd', 'running', 'pid_*.ini'))):
            cfg = dict(line.strip().split('=', 1) for line in open(ini, encoding='utf-8') if '=' in line)
            if cfg.get('port.serial') != port or 'grpc.port' not in cfg:
                continue
            channel = grpc.insecure_channel(f"localhost:{cfg['grpc.port']}")
            metadata = [('authorization', 'Bearer ' + cfg['grpc.token'])] if cfg.get('grpc.token') else []

            def call(method: str, payload: bytes, channel=channel, metadata=metadata) -> None:
                rpc = channel.unary_unary(f'/android.emulation.control.EmulatorController/{method}',
                                          request_serializer=lambda b: b, response_deserializer=lambda b: b)
                rpc(payload, metadata=metadata, timeout=5)
            return call
        return None

    def _console(self, *args: str) -> str:
        result = subprocess.run([self.adb, '-s', self.serial, 'emu', *args], capture_output=True, text=True, timeout=10)
        if result.returncode != 0 or 'KO' in result.stdout:
            raise RuntimeError(f"adb emu {' '.join(args)} failed: {(result.stdout + result.stderr).strip()}")
        return result.stdout

    def _read_gravity(self) -> tuple[float, float, float]:
        match = re.search(r'acceleration\s*=\s*([-\d.]+):([-\d.]+):([-\d.]+)', self._console('sensor', 'get', 'acceleration'))
        return tuple(float(v) for v in match.groups()) if match else (0.0, 9.80665, 0.0)

    @staticmethod
    def _double(field: int, value: float) -> bytes:
        return bytes([(field << 3) | 1]) + struct.pack('<d', value)

    def set_gps(self, point: tuple[float, float], speed_mps: float, heading: float) -> None:
        if self._grpc:
            # GpsState: latitude=2, longitude=3, speed=4, bearing=5, altitude=6, satellites=7 (varint).
            payload = (self._double(2, point[0]) + self._double(3, point[1]) + self._double(4, speed_mps / KNOT)
                       + self._double(5, heading) + self._double(6, 10.0) + bytes([7 << 3, 8]))
            self._grpc('setGps', payload)
        else:
            self._console('geo', 'fix', f'{point[1]:.7f}', f'{point[0]:.7f}', '10', '8', f'{speed_mps / KNOT:.2f}')

    def set_acceleration(self, x: float, y: float, z: float) -> None:
        if self._grpc:
            # SensorValue{target=ACCELERATION(0), value=3: ParameterValue{data=1: packed floats}}.
            floats = struct.pack('<3f', x, y, z)
            inner = bytes([(1 << 3) | 2, len(floats)]) + floats
            self._grpc('setSensor', bytes([(3 << 3) | 2, len(inner)]) + inner)
        else:
            self._console('sensor', 'set', 'acceleration', f'{x}:{y}:{z}')

    def bump(self) -> None:
        gx, gy, gz = self.gravity
        try:
            self.set_acceleration(gx * BUMP_SCALE, gy * BUMP_SCALE, gz * BUMP_SCALE)
            time.sleep(BUMP_SECONDS)
        finally:
            self.set_acceleration(gx, gy, gz)


def read_commands(commands: queue.Queue) -> None:
    # Without a terminal (stdin closed) there are no commands: Ctrl+C still stops the drive.
    for line in sys.stdin:
        commands.put(line.strip().lower())


def apply_detour(route: Route, offset_m: float = 80.0) -> Route:
    """Offsets the middle section of `route` perpendicular by `offset_m` metres (C21)."""
    if len(route.points) < 3 or route.length < 200:
        return route
    start_s = route.length * 0.35
    end_s = route.length * 0.55
    out: list[tuple[float, float]] = []
    for idx, pt in enumerate(route.points):
        s = route.cum[idx]
        if start_s <= s <= end_s:
            prev_pt = route.points[max(0, idx - 1)]
            next_pt = route.points[min(len(route.points) - 1, idx + 1)]
            brg = math.radians(bearing(prev_pt, next_pt) + 90.0)
            dlat = (math.cos(brg) * offset_m) / 111320.0
            dlng = (math.sin(brg) * offset_m) / (111320.0 * math.cos(math.radians(pt[0])))
            out.append((pt[0] + dlat, pt[1] + dlng))
        else:
            out.append(pt)
    return Route(out)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--from', dest='start', type=parse_point, help='start LAT,LNG (default: Bach Khoa gate)')
    parser.add_argument('--to', dest='end', type=parse_point, help='destination LAT,LNG (default: 300 To Hien Thanh)')
    parser.add_argument('--speed', type=float, default=30.0, help='km/h, default 30 (bumps need more than 15)')
    parser.add_argument('--bump-at', type=float, action='append', metavar='METRES',
                        help='simulate a bump this far along the route; repeatable (default trip: over the pothole)')
    parser.add_argument('--detour', action='store_true',
                        help='swing ~80 m off-route mid-trip to trigger C21 rerouting')
    parser.add_argument('--serial', default=os.environ.get('ANDROID_SERIAL', 'emulator-5554'))
    parser.add_argument('--api', help='backend origin; default STREETEYE_API from dart_defines.local.json')
    parser.add_argument('--no-wait', action='store_true', help='drive at once instead of waiting for Enter')
    args = parser.parse_args()

    demo = args.start is None and args.end is None
    start, end = args.start or DEMO_FROM, args.end or DEMO_TO
    bumps = sorted(args.bump_at if args.bump_at is not None else (DEMO_BUMPS if demo else []))

    try:
        emulator = Emulator(args.serial)
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as error:
        sys.exit(f'No emulator {args.serial}: {error}')
    if not emulator.has_heading:
        print('! grpcio is missing, so no heading is sent and hazard alerts and turn cues stay quiet: pip install grpcio')

    print('Fetching the route from the backend...')
    route = fetch_route(load_api(args.api), start, end)
    if args.detour:
        route = apply_detour(route)
        print('Detour enabled: swinging ~80 m off-route mid-trip (C21).')
    print(f'Route: {route.length:.0f} m, {len(route.points)} points, about {route.length / (args.speed / 3.6) / 60:.1f} min'
          f' at {args.speed:.0f} km/h.')

    commands: queue.Queue[str] = queue.Queue()
    threading.Thread(target=read_commands, args=(commands,), daemon=True).start()

    _, first_heading = route.at(0)
    emulator.set_gps(route.points[0], 0.0, first_heading)
    if not args.no_wait:
        print('\nParked at the start. In the app:')
        print('  1. On the map, tap the locate button (bottom right) so the app takes this position.')
        target = f'"{DEMO_SEARCH}"' if demo else 'the destination'
        print(f'  2. Search {target}, pick it, tap "Bắt đầu đi".')
        print('  3. Press Enter here to drive.')
        while True:
            try:
                command = commands.get(timeout=1)
                if command == 'q':
                    return
                break
            except queue.Empty:
                emulator.set_gps(route.points[0], 0.0, first_heading)  # keep the fix fresh

    print('Driving. Commands: b bump, p pause, + / - speed, q quit.')
    speed, paused, s = args.speed, False, 0.0
    last = time.monotonic()
    while True:
        while not commands.empty():
            command = commands.get()
            if command == 'q':
                print('\nStopped.')
                return
            if command == 'p':
                paused = not paused
            elif command in ('+', '-'):
                speed = max(5.0, speed + (5 if command == '+' else -5))
            elif command == 'b':
                emulator.bump()
                print(f'\n  bump at {s:.0f} m' + ('' if speed > 15 and not paused else ' (the app ignores it below 15 km/h)'))
        now = time.monotonic()
        if not paused:
            s = min(route.length, s + speed / 3.6 * (now - last))
        last = now
        point, heading = route.at(s)
        emulator.set_gps(point, 0.0 if paused else speed / 3.6, heading)
        while bumps and s >= bumps[0]:
            bumps.pop(0)
            emulator.bump()
            print(f'\n  bump at {s:.0f} m')
        print(f"\r  {s:5.0f} / {route.length:.0f} m  {'paused' if paused else f'{speed:.0f} km/h'}   ", end='', flush=True)
        if s >= route.length:
            emulator.set_gps(point, 0.0, heading)
            print('\nArrived. End the trip in the app ("Kết thúc").')
            return
        time.sleep(1.0)


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        print()
