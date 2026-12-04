# Polar H10: ECG + RR intervals (iOS)

Minimal SwiftUI app that connects to a Polar H10 and streams:

- **ECG**: raw ECG in microvolts at 130 Hz (Polar PMD service, `startEcgStreaming`)
- **HR + RR intervals**: heart rate and RR intervals in ms (BLE Heart Rate service, `startHrStreaming`)

It shows live HR, the last 20 RR intervals and a 5-second ECG trace, and can record both to CSV.

Uses Polar BLE SDK **9.0.0** via Swift Package Manager (Swift Concurrency API).

## Requirements

- A Mac with a recent Xcode (the SDK's SwiftProtobuf dependency needs a current toolchain; Polar's own iOS sample targets Xcode 26+).
- An iPhone with iOS 16 or later. Bluetooth does not work in the Simulator.
- An Apple development team for signing (a free personal team works).

## Build and run

### Option A: XcodeGen (project is generated from `project.yml`)

```sh
brew install xcodegen
cd examples/example-ios/h10-ecg-rr
xcodegen generate
open H10EcgRr.xcodeproj
```

### Option B: plain Xcode

1. File > New > Project > iOS App, name `H10EcgRr`, interface SwiftUI, deployment target iOS 16.
2. File > Add Package Dependencies: `https://github.com/polarofficial/polar-ble-sdk.git`, Exact Version `9.0.0`, add the `PolarBleSdk` library.
3. Delete the generated `ContentView.swift` and `<Name>App.swift`, then drag in the four `.swift` files from `H10EcgRr/`.
4. Add to the target's Info tab: `NSBluetoothAlwaysUsageDescription`, `UIFileSharingEnabled = YES`, `LSSupportsOpeningDocumentsInPlace = YES`, and Background Modes > "Uses Bluetooth LE accessories" (see `H10EcgRr/Info.plist`).

Then select your team under Signing & Capabilities, pick your iPhone and Run.

### Using it

1. Wet the strap electrodes and put the H10 on. ECG and RR only flow with skin contact.
2. Allow Bluetooth when asked.
3. Tap **Search for H10** and tap your sensor, or type the device ID printed on it and tap **Connect**.

Streaming starts automatically once the SDK reports both `feature_hr` and `feature_polar_online_streaming` ready. The screen stays awake while streaming.

## CSV output

**Record to CSV** writes to `Documents/h10_<yyyyMMdd_HHmmss>/`, visible in the Files app under On My iPhone > H10 ECG + RR. After stopping, the share button opens the share sheet (AirDrop, Mail, Save to Files).

| File | Columns |
|---|---|
| `ecg.csv` | `phone_time_ms, sensor_timestamp_ns, ecg_uV` |
| `rr.csv`  | `phone_time_ms, hr_bpm, rr_ms, skin_contact` |
| `events.csv` | `phone_time_ms, event, detail` |

### Is a recording complete?

Check `events.csv`. The last row, `recording_stopped`, gives the reason and the totals (`ecg_gaps`, `ecg_samples_missing_est`). A recording with `ecg_gaps=0` and no `disconnected` or `*_stream_error` rows has no detected ECG loss.

| Event | Meaning |
|---|---|
| `recording_started` | Device ID and ECG sample rate. |
| `ecg_gap` | ECG data was lost. Gives the time range, received and estimated missing samples. |
| `ecg_timestamp_not_increasing` | Sensor timestamp went backwards or repeated. |
| `disconnected` | Connection lost, with the SDK's reason. Data sent while disconnected is lost; the recording stops. |
| `ecg_stream_error`, `hr_stream_error` | A stream failed; no more data of that type in this file. |
| `ecg_stream_ended`, `hr_stream_ended` | A stream ended without an error. |
| `recording_stopped` | Reason (`stopped_by_user`, `user_disconnected`, `disconnected`) and gap totals. |

If writing to a file fails (for example, storage full), the recording stops immediately and the app shows an error. Everything written before that point is kept. The app does not keep running while silently dropping data.

**How gaps are detected.** The H10 sends ECG in frames of about 70 samples, and only the last sample has a real timestamp. The SDK spreads a frame's samples evenly between the previous frame's timestamp and this one. So after a lost frame, the next frame's samples are stretched over the whole gap instead of leaving a hole. The app therefore compares each frame's time span with its sample count. If the span should hold 3 or more samples more than arrived, it logs an `ecg_gap`. For analysis, treat the samples of a gap frame as belonging at the end of the range (`to_ns`, going back at 1/130 s per sample), not at their stretched timestamps.

RR intervals have no separate gap check. A disconnect or `hr_stream_error` in `events.csv` marks where RR data is missing.

- `sensor_timestamp_ns` is the H10's own clock, in nanoseconds since 2000-01-01 (Polar epoch).
- `phone_time_ms` is when the packet arrived on the phone (Unix ms). Use it to align ECG and RR roughly; ECG arrives in batches of about 70 samples, so use the sensor timestamp for exact ECG timing.
- The HR service sends 0 to several RR values per notification. A row with an empty `rr_ms` is an HR update with no new beat.

## Code

- [H10Manager.swift](H10EcgRr/H10Manager.swift): owns the single `PolarBleApi` instance, SDK observers, feature readiness, and the two stream tasks.
- [CsvRecorder.swift](H10EcgRr/CsvRecorder.swift): CSV writing.
- [ContentView.swift](H10EcgRr/ContentView.swift): UI and ECG plot.
- [H10EcgRrApp.swift](H10EcgRr/H10EcgRrApp.swift): app entry.
