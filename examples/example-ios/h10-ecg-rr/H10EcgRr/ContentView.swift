import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var h10: H10Manager
    @State private var deviceIdInput = ""

    var body: some View {
        NavigationStack {
            List {
                statusSection
                if h10.connectedDeviceId == nil {
                    connectSection
                } else {
                    deviceSection
                    hrSection
                    ecgSection
                }
                if !h10.lastRecordingFiles.isEmpty {
                    Section("Last recording") {
                        ShareLink(items: h10.lastRecordingFiles) {
                            Label("Share ecg.csv, rr.csv and events.csv", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .navigationTitle("H10 ECG + RR")
        }
    }

    private var statusSection: some View {
        Section {
            Text("Status: \(h10.status)")
            if !h10.isBluetoothOn {
                Text("Bluetooth is off or not yet allowed.")
                    .foregroundColor(.orange)
            }
            if let error = h10.errorMessage {
                Text(error)
                    .foregroundColor(.red)
                    .onTapGesture { h10.errorMessage = nil }
            }
        }
    }

    private var connectSection: some View {
        Section("Connect") {
            TextField("Device ID (printed on the sensor)", text: $deviceIdInput)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            Button("Connect") { h10.connect(deviceIdInput) }
                .disabled(deviceIdInput.trimmingCharacters(in: .whitespaces).isEmpty)
            Button(h10.isSearching ? "Stop search" : "Search for H10") { h10.toggleSearch() }
            ForEach(h10.foundDevices) { device in
                Button {
                    h10.connect(device.id)
                } label: {
                    HStack {
                        Text(device.name)
                        Spacer()
                        Text("RSSI \(device.rssi)").foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    private var deviceSection: some View {
        Section("Device") {
            HStack {
                Text(h10.connectedDeviceId ?? "")
                Spacer()
                if let battery = h10.battery {
                    Text("Battery \(battery)%").foregroundColor(.secondary)
                }
            }
            Button(h10.isRecording ? "Stop recording" : "Record to CSV") { h10.toggleRecording() }
                .disabled(!h10.isStreaming)
            Button("Disconnect", role: .destructive) { h10.disconnect() }
        }
    }

    private var hrSection: some View {
        Section("Heart rate and RR intervals") {
            HStack {
                Text("HR: \(h10.hr.map(String.init) ?? "-") bpm").font(.title2)
                Spacer()
                switch h10.contact {
                case .some(true): Text("Skin contact OK").foregroundColor(.green)
                case .some(false): Text("No skin contact").foregroundColor(.red)
                case .none: EmptyView()
                }
            }
            Text("RR (ms), newest last. Total: \(h10.rrCount)")
                .font(.caption)
                .foregroundColor(.secondary)
            Text(h10.recentRrMs.isEmpty ? "-" : h10.recentRrMs.map(String.init).joined(separator: ", "))
                .font(.system(.body, design: .monospaced))
        }
    }

    private var ecgSection: some View {
        Section {
            EcgPlot(samples: h10.ecgWindowUv)
                .listRowInsets(EdgeInsets())
        } header: {
            Text("ECG, last 5 s (µV)")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(h10.ecgSampleRate.map { "\($0) Hz, " } ?? "")\(h10.ecgSampleCount) samples received")
                Text(gapSummary)
                    .foregroundColor(h10.ecgGapCount == 0 ? .green : .orange)
            }
        }
    }

    private var gapSummary: String {
        let scope = h10.isRecording ? " in this recording" : ""
        if h10.ecgGapCount == 0 {
            return "No gaps detected" + scope
        }
        let rate = Double(h10.ecgSampleRate ?? 130)
        let seconds = String(format: "%.1f", Double(h10.ecgMissingSamples) / rate)
        return "\(h10.ecgGapCount) gap(s), about \(h10.ecgMissingSamples) samples (\(seconds) s) missing" + scope
    }
}

struct EcgPlot: View {
    let samples: [Int32]

    var body: some View {
        Canvas { context, size in
            guard samples.count > 1, let lo = samples.min(), let hi = samples.max() else { return }
            let low = Double(lo)
            let range = max(Double(hi) - low, 1)
            let dx = size.width / Double(ecgWindowSamples - 1)
            var path = Path()
            for (i, value) in samples.enumerated() {
                let point = CGPoint(x: Double(i) * dx,
                                    y: size.height - (Double(value) - low) / range * size.height)
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(.red), lineWidth: 1.5)
        }
        .frame(height: 200)
        .background(Color(.secondarySystemBackground))
    }
}
