import Foundation

/// Keeps transient disk caches (old update archives, transcripts, waveforms, reversed clips) tidy.
enum CacheMaintenance {
    private static var appSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIJianpianMac", isDirectory: true)
    }

    private static var cacheDirectories: [URL] {
        return [FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("AIJianpianMac/CloudAudio")] + ["Transcripts", "Waveforms", "ReverseAudio", "Updates"].map {
            appSupport.appendingPathComponent($0, isDirectory: true)
        }
    }

    /// Removes superseded Sparkle update archives while keeping the newest archive on disk.
    static func pruneOldUpdateArchives() {
        let updates = appSupport.appendingPathComponent("Updates", isDirectory: true)
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: updates, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let zips = items.filter { $0.lastPathComponent.hasPrefix("AIJianpian-") && $0.pathExtension == "zip" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
        for old in zips.dropFirst() {
            try? fm.removeItem(at: old)
        }
    }

    static func previewSizeBytes() -> Int64 { ScrubDiskCache.shared.sizeBytes() }

    static func maintainPreviews() { ScrubDiskCache.shared.maintain() }

    static func clearPreviews() { ScrubDiskCache.shared.maintain(clear: true) }

    static func cacheSizeBytes() -> Int64 {
        let fm = FileManager.default
        var total: Int64 = previewSizeBytes()
        for dir in cacheDirectories {
            guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in enumerator {
                if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                    total += Int64(size)
                }
            }
        }
        return total
    }

    static func clearCaches() {
        clearPreviews()
        let fm = FileManager.default
        for dir in cacheDirectories {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for item in items {
                try? fm.removeItem(at: item)
            }
        }
    }
}
