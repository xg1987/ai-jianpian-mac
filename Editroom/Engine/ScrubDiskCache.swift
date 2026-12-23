import Foundation
import Darwin

/// Regenerable timeline preview pages only. Original media, projects and models
/// are never part of this directory. A lease locks a temporary file until it
/// has been fully written and atomically published, including across processes.
struct ScrubDiskCache {
    static let shared = ScrubDiskCache(folder:
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIJianpianMac/Scrub", isDirectory: true))

    struct Limits {
        var bytes: Int64 = 2_000_000_000
        var pageBytes: Int64 = 512_000_000
        var minimumFree: Int64 = 5_000_000_000
        var retention: TimeInterval = 7 * 24 * 60 * 60
        // Older versions did not lock their temporary files. Allow a grace
        // period for an older instance that may still be generating previews.
        var legacyGrace: TimeInterval = 24 * 60 * 60
    }

    let folder: URL
    var limits = Limits()
    var availableBytes: (URL) -> Int64? = { url in
        guard let bytes = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity else { return nil }
        return Int64(bytes)
    }

    private static let current: Set<String> = ["scrubPTS", "scrubPTSalpha"]
    private static let obsolete: Set<String> = ["scrub709", "scrub709alpha", "scrubhd", "scrub10", "strip"]
    private static let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]

    private struct Entry {
        let url: URL
        let bytes: Int64
        let date: Date
        let kind: Kind
        enum Kind { case page, obsolete, lease, legacyPartial(pid_t?) }
    }

    private func kind(_ url: URL) -> Entry.Kind? {
        let ext = url.pathExtension
        if Self.current.contains(ext) { return .page }
        if Self.obsolete.contains(ext) { return .obsolete }
        guard ext == "part" else { return nil }
        let stem = url.deletingPathExtension()
        if stem.pathExtension == "lease" {
            let uuid = stem.deletingPathExtension()
            let page = uuid.deletingPathExtension()
            if UUID(uuidString: uuid.pathExtension) != nil, Self.current.contains(page.pathExtension) {
                return .lease
            }
        }
        let base = stem.deletingPathExtension()
        if Self.current.contains(stem.pathExtension) || Self.obsolete.contains(stem.pathExtension) {
            return .legacyPartial(nil)
        }
        guard Self.current.contains(base.pathExtension) || Self.obsolete.contains(base.pathExtension) else { return nil }
        if let pid = pid_t(stem.pathExtension), pid > 0 { return .legacyPartial(pid) }
        if UUID(uuidString: stem.pathExtension) != nil { return .legacyPartial(nil) }
        return nil
    }

    private func entries() -> [Entry]? {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(Self.keys)) else { return nil }
        return files.compactMap { url in
            guard let kind = kind(url), let values = try? url.resourceValues(forKeys: Self.keys),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size >= 0 else { return nil }
            return Entry(url: url, bytes: Int64(size), date: values.contentModificationDate ?? .distantPast, kind: kind)
        }
    }

    /// A short, cross-process lock protects enumeration, reservation and rename.
    /// Decoding never takes place under this lock.
    private func locked<T>(_ work: () -> T) -> T? {
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch { return nil }
        let path = folder.appendingPathComponent(".maintenance.lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return nil }
        defer { flock(fd, LOCK_UN) }
        return work()
    }

    private func remove(_ url: URL) -> Bool {
        do { try FileManager.default.removeItem(at: url); return true }
        catch { return false }
    }

    /// Keep active mmap-backed preview pages on disk, so capacity accounting
    /// includes them. Unlinking them while mapped would hide physical usage.
    private func withoutReader<T>(_ url: URL, _ work: () -> T) -> T? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return nil }
        return work()
    }

    private func removePage(_ url: URL) -> Bool {
        withoutReader(url) { remove(url) } ?? false
    }

    final class ReadLease {
        private let fd: Int32
        init(_ fd: Int32) { self.fd = fd }
        deinit { close(fd) }
    }

    func read(_ file: URL) -> (Data, ReadLease)? {
        guard file.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL,
              Self.current.contains(file.pathExtension) else { return nil }
        return locked { () -> (Data, ReadLease)? in
            let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            guard flock(fd, LOCK_SH | LOCK_NB) == 0,
                  let bytes = try? Data(contentsOf: file, options: .alwaysMapped) else {
                close(fd)
                return nil
            }
            return (bytes, ReadLease(fd))
        } ?? nil
    }

    /// A new-format .part with no writer holding its file lock is abandoned,
    /// even if it was created seconds ago. Never remove a locked, paused writer.
    private func reclaimLease(_ entry: Entry) -> Bool {
        let fd = open(entry.url.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
        return remove(entry.url)
    }

    private func reclaimLegacy(_ entry: Entry, pid: pid_t?, now: Date) -> Bool {
        if let pid {
            // kill(pid, 0) tests existence without signalling the process.
            if kill(pid, 0) == 0 || errno != ESRCH { return false }
            return remove(entry.url)
        }
        // Old unleased UUID/name-only files may belong to another old instance.
        guard now.timeIntervalSince(entry.date) >= limits.legacyGrace else { return false }
        return remove(entry.url)
    }

    /// Count both completed files and outstanding write reservations. In case
    /// of low disk space, evict extra cold pages and refuse new writes if space
    /// still cannot be reserved. Failed removals are never counted as freed.
    private func maintainLocked(reserve: Int64, clear: Bool, now: Date) -> Bool {
        guard let files = entries() else { return false }
        var used: Int64 = 0
        var pending: Int64 = 0
        var pages: [Entry] = []
        for entry in files {
            switch entry.kind {
            case .lease:
                if !reclaimLease(entry) {
                    used += max(entry.bytes, limits.pageBytes)
                    pending += max(0, limits.pageBytes - entry.bytes)
                }
            case .legacyPartial(let pid):
                if !reclaimLegacy(entry, pid: pid, now: now) { used += entry.bytes }
            case .obsolete:
                if !remove(entry.url) { used += entry.bytes }
            case .page:
                if (clear || now.timeIntervalSince(entry.date) >= limits.retention), removePage(entry.url) { continue }
                used += entry.bytes
                pages.append(entry)
            }
        }
        let freeNeeded = limits.minimumFree + pending + reserve
        func hasSpace() -> Bool {
            // Without a capacity reading, don't discard healthy pages on
            // maintenance alone; no additional writer may be admitted.
            guard let available = availableBytes(folder) else { return reserve == 0 }
            return available >= freeNeeded
        }
        for page in pages.sorted(by: { $0.date < $1.date }) {
            guard used + reserve > limits.bytes || !hasSpace() else { break }
            if removePage(page.url) { used -= page.bytes }
        }
        return used + reserve <= limits.bytes && hasSpace()
    }

    /// Called at launch, periodically and before each new write.
    @discardableResult
    func maintain(clear: Bool = false, now: Date = Date()) -> Bool {
        locked { maintainLocked(reserve: 0, clear: clear, now: now) } ?? false
    }

    func sizeBytes() -> Int64 {
        entries()?.reduce(0) { $0 + $1.bytes } ?? 0
    }

    func recordUse(_ file: URL) {
        // Use the cache's own mtime for LRU, not filesystem atime of a mmap.
        guard file.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL,
              Self.current.contains(file.pathExtension),
              let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey]),
              values.isSymbolicLink != true,
              let date = values.contentModificationDate,
              Date().timeIntervalSince(date) > 600 else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    }

    final class Lease {
        let partial: URL
        let destination: URL
        let handle: FileHandle
        init(partial: URL, destination: URL, fd: Int32) {
            self.partial = partial
            self.destination = destination
            handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
        // Unlink while the write lease is still held; no orphan on ordinary
        // errors/cancellation, and a process crash releases the kernel lock.
        deinit {
            try? FileManager.default.removeItem(at: partial)
            try? handle.close()
        }
    }

    func begin(_ destination: URL) -> Lease? {
        guard destination.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL,
              Self.current.contains(destination.pathExtension) else { return nil }
        return locked { () -> Lease? in
            guard maintainLocked(reserve: limits.pageBytes, clear: false, now: Date()),
                  let files = entries() else { return nil }
            // Don't decode the same page twice in two instances.
            let prefix = destination.lastPathComponent + "."
            if files.contains(where: {
                $0.url.pathExtension == "part" && $0.url.lastPathComponent.hasPrefix(prefix)
            }) { return nil }
            let partial = destination.appendingPathExtension(UUID().uuidString + ".lease.part")
            let fd = open(partial.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return nil }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                close(fd)
                _ = remove(partial)
                return nil
            }
            return Lease(partial: partial, destination: destination, fd: fd)
        } ?? nil
    }

    func canWrite(_ total: Int64, nextBytes: Int64 = 0) -> Bool {
        total >= 0 && total <= limits.pageBytes && nextBytes >= 0 && nextBytes <= total &&
            (availableBytes(folder) ?? -1) >= limits.minimumFree + nextBytes
    }

    func publish(_ lease: Lease) -> Bool {
        // All bytes (including the index) must fit in the pre-reserved limit.
        guard let size = try? lease.partial.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, Int64(size) <= limits.pageBytes else { return false }
        return locked {
            // Same-volume rename replaces one cache page atomically. The
            // lease still holds its lock until rename succeeds or it is freed.
            let moved: Bool
            if FileManager.default.fileExists(atPath: lease.destination.path) {
                moved = withoutReader(lease.destination) {
                    rename(lease.partial.path, lease.destination.path) == 0
                } ?? false
            } else {
                moved = rename(lease.partial.path, lease.destination.path) == 0
            }
            guard moved else { return false }
            // Release the writer before the caller opens a shared read lease.
            try? lease.handle.close()
            _ = maintainLocked(reserve: 0, clear: false, now: Date())
            return true
        } ?? false
    }
}
