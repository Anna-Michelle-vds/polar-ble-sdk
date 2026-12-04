import Foundation
import PolarBleSdk

/// Writes one recording to Documents/h10_<yyyyMMdd_HHmmss>/, visible in the Files app
/// (On My iPhone > H10 ECG + RR):
///
/// - ecg.csv     every ECG sample: phone_time_ms, sensor_timestamp_ns, ecg_uV
/// - rr.csv      every RR interval: phone_time_ms, hr_bpm, rr_ms, skin_contact
/// - events.csv  everything that affects completeness: start/stop, ECG gaps, disconnects, stream errors
///
/// ECG timestamps are the sensor's own clock in nanoseconds since 2000-01-01 (Polar epoch).
/// RR rows are stamped with the phone clock on arrival, since the HR service carries no timestamp.
///
/// All writes throw: a failed write must stop the recording visibly, never silently.
final class CsvRecorder {
    let ecgURL: URL
    let rrURL: URL
    let eventsURL: URL
    var files: [URL] { [ecgURL, rrURL, eventsURL] }

    private let ecg: FileHandle
    private let rr: FileHandle
    private let events: FileHandle
    private var closed = false

    init() throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("h10_\(formatter.string(from: Date()))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        ecgURL = dir.appendingPathComponent("ecg.csv")
        rrURL = dir.appendingPathComponent("rr.csv")
        eventsURL = dir.appendingPathComponent("events.csv")
        try "phone_time_ms,sensor_timestamp_ns,ecg_uV\n".write(to: ecgURL, atomically: true, encoding: .utf8)
        try "phone_time_ms,hr_bpm,rr_ms,skin_contact\n".write(to: rrURL, atomically: true, encoding: .utf8)
        try "phone_time_ms,event,detail\n".write(to: eventsURL, atomically: true, encoding: .utf8)

        ecg = try FileHandle(forWritingTo: ecgURL)
        rr = try FileHandle(forWritingTo: rrURL)
        events = try FileHandle(forWritingTo: eventsURL)
        try ecg.seekToEnd()
        try rr.seekToEnd()
        try events.seekToEnd()
    }

    func writeEcg(_ data: PolarEcgData) throws {
        let now = Self.nowMs()
        var lines = ""
        for sample in data {
            lines += "\(now),\(sample.timeStamp),\(sample.voltage)\n"
        }
        try append(lines, to: ecg)
    }

    /// One row per RR interval. A row with empty rr_ms is an HR update without a new beat.
    func writeHr(hr: Int, rrsMs: [Int], contact: Bool?) throws {
        let now = Self.nowMs()
        let contactText = contact.map { String($0) } ?? ""
        var lines = ""
        if rrsMs.isEmpty {
            lines = "\(now),\(hr),,\(contactText)\n"
        } else {
            for rrMs in rrsMs {
                lines += "\(now),\(hr),\(rrMs),\(contactText)\n"
            }
        }
        try append(lines, to: rr)
    }

    func writeEvent(_ event: String, _ detail: String = "") throws {
        let quoted = "\"" + detail.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        try append("\(Self.nowMs()),\(event),\(quoted)\n", to: events)
    }

    func close() {
        guard !closed else { return }
        closed = true
        try? ecg.synchronize()
        try? rr.synchronize()
        try? events.synchronize()
        try? ecg.close()
        try? rr.close()
        try? events.close()
    }

    private func append(_ text: String, to handle: FileHandle) throws {
        guard !closed else { return }
        guard let data = text.data(using: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        try handle.write(contentsOf: data)
    }

    private static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}
