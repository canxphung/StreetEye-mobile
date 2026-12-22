# StreetEye Mobile (Android)

Flutter mobile client for **StreetEye** — a motorbike navigation assistant with landmark-based turn cues, directional hazard audio alerts, and crowdsourced road hazard reporting.

- **Target Platform:** Android 13 (API 33)
- **Framework:** Flutter (Dart)
- **Backend API:** Node.js / Express / TypeScript / PostgreSQL (Supabase), deployed on Render (`streeteye-api`)

---

## Prerequisites

- [Flutter SDK](https://docs.flutter.dev/get-started/install) (3.x+)
- Android Studio with **Android 13 (API 33 / Tiramisu)** SDK & Command-line Tools
- A physical Android device (with USB Debugging enabled) or an Android 13 Emulator

Verify your environment before building:
```bash
flutter doctor

```

## Run against a backend

The app reads its backend, Supabase project and VietMap tile key at build time. Copy
`dart_defines.example.json` to `dart_defines.local.json` (git-ignored), fill it in, then:

```bash
flutter run --dart-define-from-file=dart_defines.local.json
```

Without `VIETMAP_TILE_KEY` the map falls back to a drawn sample ("Bản đồ mẫu"). Use the
public tile key here, never the server's VietMap key. GitHub Actions builds the APK with the
same values from repository variables and the `VIETMAP_TILE_KEY` secret.

## Demo on the emulator

`tool/demo_drive.py` drives the emulator's GPS along a real route, so turn banners,
hazard alerts and bump recording can be shown without riding. The default trip matches the
backend's `bk` demo region: from the Bách Khoa gate to 300 Tô Hiến Thành (1.3 km), with a
pothole, a roadwork, a flood and a landmark turn cue, plus a simulated bump over the pothole.

```bash
pip install grpcio                 # sends heading and speed; without it alerts stay quiet
python3 tool/demo_drive.py         # parks at the start; follow the printed steps
```

1. Run the script, then on the app's map tap the locate button so the route starts there.
2. Search "300 Tô Hiến Thành", pick it, tap "Bắt đầu đi", then press Enter in the script.
3. While driving: `b` bump, `p` pause, `+`/`-` speed, `q` quit. The review screen lists the bump.

Before a demo, wake the Render backend by opening `/health`, and on the backend run
`npm run db:refresh-demo` if the demo points were seeded more than a day ago: they expire
after 24 hours.
