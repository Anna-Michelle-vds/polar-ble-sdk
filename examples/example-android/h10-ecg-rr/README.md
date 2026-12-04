# Polar H10: ECG + RR intervals

Minimal Android app (Kotlin, Jetpack Compose) that connects to a Polar H10 and streams:

- **ECG**: raw ECG in microvolts at 130 Hz (Polar PMD service, `startEcgStreaming`)
- **HR + RR intervals**: heart rate and RR intervals in ms (BLE Heart Rate service, `startHrStreaming`)

It shows live HR, the last 20 RR intervals and a 5-second ECG trace, and can record both to CSV.

## Build and run

1. Open this folder (`examples/example-android/h10-ecg-rr`) in Android Studio, or run `./gradlew installDebug`.
2. Requires an Android 13+ phone (the SDK needs `minSdk 33`).
3. Wet the strap electrodes and put the H10 on. ECG and RR only flow with skin contact.
4. Grant Bluetooth permissions, then tap **Search for H10** (or type the device ID printed on the sensor) and connect.

Streaming starts automatically once the SDK reports both `FEATURE_HR` and `FEATURE_POLAR_ONLINE_STREAMING` ready.

By default the app uses `com.github.polarofficial:polar-ble-sdk:9.0.0` from JitPack. Set `localSdk=true` in `gradle.properties` to build against the SDK source in this repository.

## CSV output

**Record to CSV** writes to `Android/data/com.somnox.h10ecgrr/files/h10_<yyyyMMdd_HHmmss>/`:

| File | Columns |
|---|---|
| `ecg.csv` | `phone_time_ms, sensor_timestamp_ns, ecg_uV` |
| `rr.csv`  | `phone_time_ms, hr_bpm, rr_ms, skin_contact` |

Copy them off with `adb pull /sdcard/Android/data/com.somnox.h10ecgrr/files/`.

Notes:
- `sensor_timestamp_ns` is the H10's own clock, in nanoseconds since 2000-01-01 (Polar epoch).
- `phone_time_ms` is when the packet arrived on the phone (Unix ms). Use it to align ECG and RR roughly; ECG arrives in batches of about 70 samples, so use the sensor timestamp for exact ECG timing.
- The HR service sends 0 to several RR values per notification. A row with an empty `rr_ms` means an HR update with no new beat.

## Code

- [H10ViewModel.kt](app/src/main/java/com/somnox/h10ecgrr/H10ViewModel.kt): owns the single `PolarBleApi` instance, connection callbacks, feature readiness, and the two streams.
- [CsvRecorder.kt](app/src/main/java/com/somnox/h10ecgrr/CsvRecorder.kt): CSV writing.
- [MainActivity.kt](app/src/main/java/com/somnox/h10ecgrr/MainActivity.kt): permissions and UI.
