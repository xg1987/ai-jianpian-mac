import Foundation
import Darwin

@main
enum ScrubDiskCacheTests {
    static func check(_ ok: @autoclosure () -> Bool, _ message: String) {
        if !ok() { fatalError(message) }
    }

    static func main() throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--hold" {
            let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            var cache = ScrubDiskCache(folder: folder)
            cache.limits = .init(bytes: 1_000, pageBytes: 400, minimumFree: 200)
            cache.availableBytes = { _ in 100_000 }
            guard let lease = cache.begin(folder.appendingPathComponent("crash.scrubPTS")) else { exit(2) }
            try lease.handle.write(contentsOf: Data(repeating: 3, count: 100))
            FileHandle.standardOutput.write(Data("R".utf8))
            _ = withExtendedLifetime(lease) { sleep(15) }
            return
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("scrub-test-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let dir = root.appendingPathComponent("Scrub", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        let old = now.addingTimeInterval(-8 * 86400)
        var free: Int64 = 100_000
        var cache = ScrubDiskCache(folder: dir)
        cache.limits = .init(bytes: 1_000, pageBytes: 400, minimumFree: 200, retention: 7 * 86400, legacyGrace: 86400)
        cache.availableBytes = { _ in free }

        @discardableResult
        func make(_ name: String, _ bytes: Int, date: Date = Date()) throws -> URL {
            let file = dir.appendingPathComponent(name)
            try Data(repeating: 0x42, count: bytes).write(to: file)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            return file
        }
        func exists(_ file: URL) -> Bool { fm.fileExists(atPath: file.path) }
        let original = root.appendingPathComponent("course.mp4")
        try Data([1,2,3]).write(to: original)
        try fm.createSymbolicLink(at: dir.appendingPathComponent("outside.scrubPTS"), withDestinationURL: original)
        let project = try make("unrecognized.room", 9)
        let noMatch = try make("unrecognized.part", 11, date: old)
        let legacy = try make("course.scrub709.part", 500, date: old)
        let deadPID = try make("course.scrub709.2147483647.part", 800)
        let oldCache = try make("course.scrub709", 300)
        let strip = try make("course.strip", 100)
        let freshLegacy = try make("course.scrubPTS." + UUID().uuidString + ".part", 10)
        let livePID = try make("course.scrub709.\(getpid()).part", 12, date: old)
        let newOrphan = try make("course-p0.scrubPTS." + UUID().uuidString + ".lease.part", 100)
        let expired = try make("expired-p0.scrubPTS", 200, date: old)
        let recent = try make("recent-p0.scrubPTS", 150)
        check(cache.maintain(now: now), "startup maintenance")
        for f in [legacy, deadPID, oldCache, strip, newOrphan, expired] { check(!exists(f), "orphan/old format survived: \(f.lastPathComponent)") }
        for f in [freshLegacy, livePID, recent, project, noMatch, original, dir.appendingPathComponent("outside.scrubPTS")] { check(exists(f), "unrelated/active file removed") }
        check(cache.sizeBytes() == 172, "actual recognized cache sizes only")
        print("PASS startup migration, expired pages, crash leftovers, protected legacy writers, outside files")

        // Two independent cache instances cooperate through filesystem locks.
        let first = dir.appendingPathComponent("course-p1.scrubPTS")
        var lease = cache.begin(first)
        check(lease != nil, "no reservation")
        let partial = lease!.partial
        try lease!.handle.write(contentsOf: Data(repeating: 1, count: 300))
        check(cache.begin(first) == nil, "same page built twice")
        check(cache.maintain(clear: true), "manual clear should fit the reservation")
        check(exists(partial), "active lease removed")
        check(!exists(recent), "manual clear failed")
        check(cache.publish(lease!), "publish")
        lease = nil
        check(exists(first) && !exists(partial), "atomic publish/cleanup")
        let published = try Data(contentsOf: first)
        check(published.count == 300, "published page damaged")
        print("PASS concurrent writer protection, manual clear, atomic publish")

        // Every active lease reserves its maximum size, not just bytes written.
        let a = dir.appendingPathComponent("course-p2.scrubPTS")
        let b = dir.appendingPathComponent("course-p3.scrubPTS")
        let c = dir.appendingPathComponent("course-p4.scrubPTS")
        var l1 = cache.begin(a)
        var l2 = cache.begin(b)
        check(l1 != nil && l2 != nil, "two reservations should fit after eviction")
        check(!exists(first), "LRU page not evicted for reservations")
        check(cache.begin(c) == nil, "unwritten bytes bypassed quota")
        let p1 = l1!.partial
        let p2 = l2!.partial
        l1 = nil
        l2 = nil
        check(!exists(p1) && !exists(p2), "ordinary failure left partial files")
        print("PASS disk quota includes in-progress writes and ordinary cancellation cleans up")

        free = 199
        check(!cache.canWrite(5), "disk pressure did not stop current writer")
        free = 205
        check(!cache.canWrite(10, nextBytes: 10), "write would cross emergency free space")
        free = 199
        check(cache.begin(a) == nil, "disk pressure admitted a writer")
        free = 100_000
        check(!cache.canWrite(401), "page limit ignored")
        var oversized = cache.begin(a)
        check(oversized != nil, "did not recover after low disk")
        try oversized!.handle.write(contentsOf: Data(repeating: 2, count: 401))
        check(!cache.publish(oversized!), "oversize page published")
        oversized = nil
        check(!exists(a), "uncommitted page visible")
        print("PASS insufficient disk, recovery and oversized page rejection")

        let older = try make("older.scrubPTS", 400, date: now.addingTimeInterval(-100))
        let newer = try make("newer.scrubPTS", 400, date: now.addingTimeInterval(-50))
        let newest = try make("newest.scrubPTS", 400)
        check(cache.maintain(), "eviction failed")
        check(!exists(older) && exists(newer) && exists(newest), "expected oldest page removed")
        check(cache.sizeBytes() <= cache.limits.bytes, "quota exceeded")
        check(cache.maintain(clear: true), "clear")
        check(cache.sizeBytes() == 22, "manual clear retained anything other than protected legacy writers")
        let reading = try make("in-use.scrubPTS", 700)
        var reader = cache.read(reading)
        check(reader != nil, "could not map page")
        check(cache.maintain(clear: true) && exists(reading), "clear hid a mapped file from accounting")
        check(cache.begin(a) == nil, "active mapped page bypassed quota")
        reader = nil
        check(cache.maintain(clear: true) && !exists(reading), "unused page not reclaimed")
        print("PASS mapped page stays accounted for until the last reader releases it")
        check(exists(project) && exists(original) && exists(noMatch), "user data modified")
        print("PASS LRU limit and explicit clear preserve source, project and unrelated files")

        // Force a real subprocess to die without running its Swift deinit.
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--hold", dir.path]
        let pipe = Pipe()
        child.standardOutput = pipe
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        check(pipe.fileHandleForReading.readData(ofLength: 1) == Data("R".utf8), "child did not create write lease")
        let crashed = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first {
            $0.lastPathComponent.hasPrefix("crash.scrubPTS.") && $0.pathExtension == "part"
        }!
        check(cache.maintain() && exists(crashed), "another process reclaimed an active writer")
        check(kill(child.processIdentifier, SIGKILL) == 0, "could not simulate crash")
        child.waitUntilExit()
        check(child.terminationReason == .uncaughtSignal, "child was not interrupted")
        check(cache.maintain() && !exists(crashed), "startup did not reclaim a crashed process")
        print("PASS real process interruption: active lock protected, orphan removed immediately after crash")
    }
}
