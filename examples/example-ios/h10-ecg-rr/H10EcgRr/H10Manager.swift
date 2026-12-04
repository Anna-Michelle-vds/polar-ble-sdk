import Foundation
import CoreBluetooth
import UIKit
import PolarBleSdk

/// 5 seconds of ECG at the H10's 130 Hz.
let ecgWindowSamples = 130 * 5

struct FoundDevice: Identifiable {
    let id: String      // Polar device ID
    let name: String
    let rssi: Int
}

/// Owns the single PolarBleApi instance and streams from a Polar H10:
/// - ECG in microvolts via the Polar PMD service (`startEcgStreaming`)
/// - HR + RR intervals via the standard BLE Heart Rate service (`startHrStreaming`)
@MainActor
final class H10Manager: ObservableObject {

    private static let requiredFeatures: Set<PolarBleSdkFeature> = [
        .feature_hr,
        .feature_polar_online_streaming,
    ]
    private static let rrHistory = 20
    /// Shortfall (in samples) between a batch's time span and its sample count that counts as a gap.
    private static let minMissingSamplesForGap = 3

    @Published private(set) var status = "Idle"
    @Published private(set) var isBluetoothOn = false
    @Published private(set) var isSearching = false
    @Published private(set) var foundDevices: [FoundDevice] = []
    @Published private(set) var connectedDeviceId: String?
    @Published private(set) var isStreaming = false
    @Published private(set) var battery: UInt?
    @Published private(set) var hr: Int?
    @Published private(set) var contact: Bool?
    @Published private(set) var recentRrMs: [Int] = []
    @Published private(set) var rrCount = 0
    @Published private(set) var ecgWindowUv: [Int32] = []
    @Published private(set) var ecgSampleRate: UInt32?
    @Published private(set) var ecgSampleCount = 0
    /// Since streaming or recording started (whichever was later), so it matches the file.
    @Published private(set) var ecgGapCount = 0
    @Published private(set) var ecgMissingSamples = 0
    @Published private(set) var isRecording = false
    @Published private(set) var lastRecordingFiles: [URL] = []
    @Published var errorMessage: String?

    private var api: PolarBleApi
    private var readyFeatures = Set<PolarBleSdkFeature>()
    private var searchTask: Task<Void, Never>?
    private var setupTask: Task<Void, Never>?
    private var ecgTask: Task<Void, Never>?
    private var hrTask: Task<Void, Never>?
    private var recorder: CsvRecorder?
    private var lastEcgBatchEndNs: UInt64?

    init() {
        api = PolarBleApiDefaultImpl.polarImplementation(
            DispatchQueue.main,
            features: Self.requiredFeatures.union([.feature_battery_info])
        )
        api.polarFilter(true)
        api.observer = self
        api.powerStateObserver = self
        api.deviceFeaturesObserver = self
        api.deviceInfoObserver = self
        isBluetoothOn = api.isBlePowered
    }

    // MARK: - Search and connect

    func toggleSearch() {
        if searchTask != nil {
            stopSearch()
            return
        }
        foundDevices = []
        errorMessage = nil
        isSearching = true
        searchTask = Task {
            do {
                for try await device in api.searchForDevice(withRequiredDeviceNamePrefix: "Polar H10") {
                    if !foundDevices.contains(where: { $0.id == device.deviceId }) {
                        foundDevices.append(FoundDevice(id: device.deviceId, name: device.name, rssi: device.rssi))
                    }
                }
            } catch is CancellationError {
                // Stopped by the user.
            } catch {
                errorMessage = "Search failed: \(error)"
            }
            if !Task.isCancelled {
                isSearching = false
                searchTask = nil
            }
        }
    }

    private func stopSearch() {
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
    }

    func connect(_ deviceId: String) {
        stopSearch()
        errorMessage = nil
        do {
            try api.connectToDevice(deviceId.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            errorMessage = "Connect failed: \(error)"
        }
    }

    func disconnect() {
        guard let id = connectedDeviceId else { return }
        stopStreams(reason: "user_disconnected")
        do {
            try api.disconnectFromDevice(id)
        } catch {
            errorMessage = "Disconnect failed: \(error)"
        }
    }

    // MARK: - Streaming

    /// Called once both required features are ready. Never call a feature API before that.
    private func startStreams(_ deviceId: String) {
        guard setupTask == nil else { return }
        setupTask = Task {
            do {
                // Ask the device which ECG settings it offers right now (H10: 130 Hz, 14 bit).
                let settings = try await api.requestStreamSettings(deviceId, feature: .ecg).maxSettings()
                ecgSampleRate = settings.settings[.sampleRate]?.first
                resetGapTracking()
                lastEcgBatchEndNs = nil
                status = "Streaming"
                isStreaming = true
                UIApplication.shared.isIdleTimerDisabled = true

                ecgTask = Task { await runEcg(deviceId, settings: settings) }
                hrTask = Task { await runHr(deviceId) }
            } catch is CancellationError {
            } catch {
                errorMessage = "ECG settings: \(error)"
            }
        }
    }

    private func runEcg(_ deviceId: String, settings: PolarSensorSetting) async {
        do {
            for try await batch in api.startEcgStreaming(deviceId, settings: settings) {
                checkEcgContinuity(batch)
                write { try $0.writeEcg(batch) }
                var window = ecgWindowUv
                window.append(contentsOf: batch.map { $0.voltage })
                if window.count > ecgWindowSamples {
                    window.removeFirst(window.count - ecgWindowSamples)
                }
                ecgWindowUv = window
                ecgSampleCount += batch.count
            }
            if !Task.isCancelled {
                logEvent("ecg_stream_ended", "stream finished without error; no more ECG data")
            }
        } catch is CancellationError {
        } catch {
            errorMessage = "ECG stream: \(error)"
            logEvent("ecg_stream_error", "\(error)")
        }
    }

    /// The SDK only timestamps the last sample of each frame and spreads the frame's samples
    /// evenly back to the previous frame. A lost frame therefore does not show as one jump
    /// between samples: the next batch covers more time than its sample count can fill.
    /// So the check compares each batch's time span with the number of samples in it.
    private func checkEcgContinuity(_ batch: PolarEcgData) {
        guard let batchEnd = batch.last?.timeStamp else { return }
        defer { lastEcgBatchEndNs = batchEnd }
        guard let previousEnd = lastEcgBatchEndNs, let rate = ecgSampleRate, rate > 0 else { return }

        guard batchEnd > previousEnd else {
            logEvent("ecg_timestamp_not_increasing", "previous_batch_end_ns=\(previousEnd) batch_end_ns=\(batchEnd)")
            return
        }
        let spanNs = batchEnd - previousEnd
        let nominalNs = 1_000_000_000.0 / Double(rate)
        let missing = Int((Double(spanNs) / nominalNs).rounded()) - batch.count
        // A lost frame is roughly 70 samples; normal timing jitter is well under 1 sample.
        guard missing >= Self.minMissingSamplesForGap else { return }

        ecgGapCount += 1
        ecgMissingSamples += missing
        logEvent(
            "ecg_gap",
            "from_ns=\(previousEnd) to_ns=\(batchEnd) duration_ms=\(spanNs / 1_000_000) " +
            "samples_received=\(batch.count) samples_missing_est=\(missing) " +
            "note=timestamps of the \(batch.count) received samples are spread over the whole gap by the SDK"
        )
    }

    private func resetGapTracking() {
        ecgGapCount = 0
        ecgMissingSamples = 0
    }

    private func runHr(_ deviceId: String) async {
        do {
            for try await samples in api.startHrStreaming(deviceId) {
                for s in samples {
                    let skinContact: Bool? = s.contactStatusSupported ? s.contactStatus : nil
                    write { try $0.writeHr(hr: Int(s.hr), rrsMs: s.rrsMs, contact: skinContact) }
                    hr = Int(s.hr)
                    contact = skinContact
                    recentRrMs = Array((recentRrMs + s.rrsMs).suffix(Self.rrHistory))
                    rrCount += s.rrsMs.count
                }
            }
            if !Task.isCancelled {
                logEvent("hr_stream_ended", "stream finished without error; no more HR/RR data")
            }
        } catch is CancellationError {
        } catch {
            errorMessage = "HR/RR stream: \(error)"
            logEvent("hr_stream_error", "\(error)")
        }
    }

    /// Cancelling the tasks terminates the SDK streams, which stops them on the sensor.
    private func stopStreams(reason: String) {
        setupTask?.cancel()
        ecgTask?.cancel()
        hrTask?.cancel()
        setupTask = nil
        ecgTask = nil
        hrTask = nil
        lastEcgBatchEndNs = nil
        isStreaming = false
        UIApplication.shared.isIdleTimerDisabled = false
        if isRecording { stopRecording(reason: reason) }
    }

    // MARK: - Recording

    func toggleRecording() {
        if isRecording {
            stopRecording(reason: "stopped_by_user")
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        do {
            let newRecorder = try CsvRecorder()
            try newRecorder.writeEvent(
                "recording_started",
                "device=\(connectedDeviceId ?? "?") ecg_sample_rate_hz=\(ecgSampleRate.map { "\($0)" } ?? "?")"
            )
            recorder = newRecorder
            isRecording = true
            resetGapTracking()
            errorMessage = nil
        } catch {
            errorMessage = "Could not start recording: \(error.localizedDescription)"
        }
    }

    private func stopRecording(reason: String) {
        guard let current = recorder else { return }
        // Summary line, so a file can be judged complete without re-analysing it.
        try? current.writeEvent(
            "recording_stopped",
            "reason=\(reason) ecg_gaps=\(ecgGapCount) ecg_samples_missing_est=\(ecgMissingSamples)"
        )
        current.close()
        lastRecordingFiles = current.files
        recorder = nil
        isRecording = false
    }

    /// Every write goes through here. If a write fails (e.g. storage full) the recording
    /// stops and the user is told; it never keeps running while silently losing data.
    private func write(_ body: (CsvRecorder) throws -> Void) {
        guard let current = recorder else { return }
        do {
            try body(current)
        } catch {
            recordingFailed(error)
        }
    }

    private func logEvent(_ event: String, _ detail: String = "") {
        write { try $0.writeEvent(event, detail) }
    }

    private func recordingFailed(_ error: Error) {
        guard let failed = recorder else { return }
        recorder = nil
        isRecording = false
        failed.close()
        lastRecordingFiles = failed.files
        errorMessage = "Recording stopped: could not write to the file (\(error.localizedDescription)). " +
            "Everything written before this point is saved."
    }

    // MARK: - Observer handling (main actor)

    fileprivate func handleConnected(_ deviceId: String) {
        readyFeatures = []
        connectedDeviceId = deviceId
        status = "Connected, waiting for features..."
        errorMessage = nil
    }

    fileprivate func handleDisconnected(reason: String) {
        logEvent("disconnected", "reason=\(reason); data sent while disconnected is lost")
        stopStreams(reason: "disconnected")
        readyFeatures = []
        connectedDeviceId = nil
        hr = nil
        contact = nil
        battery = nil
        status = "Disconnected"
    }

    fileprivate func handleFeatureReady(_ deviceId: String, _ feature: PolarBleSdkFeature) {
        readyFeatures.insert(feature)
        if Self.requiredFeatures.isSubset(of: readyFeatures) {
            startStreams(deviceId)
        }
    }
}

// MARK: - SDK observers (delivered on the SDK queue, hopped to the main actor)

extension H10Manager: PolarBleApiObserver {
    nonisolated func deviceConnecting(_ polarDeviceInfo: PolarDeviceInfo) {
        let id = polarDeviceInfo.deviceId
        Task { @MainActor in self.status = "Connecting to \(id)..." }
    }

    nonisolated func deviceConnected(_ polarDeviceInfo: PolarDeviceInfo) {
        let id = polarDeviceInfo.deviceId
        Task { @MainActor in self.handleConnected(id) }
    }

    nonisolated func deviceDisconnected(_ polarDeviceInfo: PolarDeviceInfo, info: PolarBleDisconnectInfo) {
        let reason = "\(info.reason)"
        Task { @MainActor in self.handleDisconnected(reason: reason) }
    }
}

extension H10Manager: PolarBleApiPowerStateObserver {
    nonisolated func blePowerOn() {
        Task { @MainActor in self.isBluetoothOn = true }
    }

    nonisolated func blePowerOff() {
        Task { @MainActor in self.isBluetoothOn = false }
    }
}

extension H10Manager: PolarBleApiDeviceFeaturesObserver {
    nonisolated func bleSdkFeatureReady(_ identifier: String, feature: PolarBleSdkFeature) {
        Task { @MainActor in self.handleFeatureReady(identifier, feature) }
    }
}

extension H10Manager: PolarBleApiDeviceInfoObserver {
    nonisolated func batteryLevelReceived(_ identifier: String, batteryLevel: UInt) {
        Task { @MainActor in self.battery = batteryLevel }
    }

    nonisolated func batteryChargingStatusReceived(_ identifier: String, chargingStatus: BleBasClient.ChargeState) {}
    nonisolated func disInformationReceived(_ identifier: String, uuid: CBUUID, value: String) {}
    nonisolated func disInformationReceivedWithKeysAsStrings(_ identifier: String, key: String, value: String) {}
}
