import FillingCore
import Foundation

extension ClockSample {
    static var now: ClockSample {
        ClockSample(unixMs: Int64(Date.now.timeIntervalSince1970 * 1_000),
                    monotonicMs: clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1_000_000)
    }
}

enum GameStore {
    static let presets = [(9, 7), (13, 9), (17, 13)].map {
        Params(width: UInt32($0.0), height: UInt32($0.1), allowCluelessRegions: false)
    }
    static var seed: String { String(UInt64.random(in: 100_000_000_000_000...999_999_999_999_999)) }
    private static let url = URL.applicationSupportDirectory.appending(path: "autosave")

    static func load() throws -> any SessionProtocol {
        let files = FileManager.default
        if files.fileExists(atPath: url.path) {
            let saved = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            if let restored = try? Session.restore(autosave: saved, now: .now) { return restored }
            // Keep a game this version cannot open instead of saving over it.
            let kept = url.appendingPathExtension("unreadable")
            try? files.removeItem(at: kept)
            try files.moveItem(at: url, to: kept)
        }
        return try Session(params: presets[1], seed: seed)
    }

    static func write(_ value: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try value.write(to: url, atomically: true, encoding: .utf8)
    }

    static func readFile(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        // UniFFI passes the buffer length as an Int32.
        guard data.count <= Int32.max else { throw CocoaError(.fileReadTooLarge) }
        return data
    }
}
