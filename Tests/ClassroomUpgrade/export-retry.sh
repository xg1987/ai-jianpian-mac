#!/bin/bash
# Exercise the actual producer thread, bounded queue, resume points and cancellation without a hardware decoder.
set -euo pipefail
cd "$(dirname "$0")/../.."
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
{
cat <<'SWIFT'
import AVFoundation
struct TestFrame { let time:CMTime }
func stamp(_ f:TestFrame) -> CMTime { f.time }
final class TimelineInstruction { var drawing: DrawingActivity? }
struct Timeline {
    let instructions:[Any] = [TimelineInstruction()]
    let frameDuration = CMTime(value:1001,timescale:30000)
}
struct BuiltTimeline {
    let videoComposition = Timeline()
    var endTime:CMTime { CMTimeMultiply(videoComposition.frameDuration,multiplier:12) }
}
class ReaderStub {
    enum Status { case reading, failed, cancelled }
    var status = Status.reading
    var error:Error? = nil
    func startReading() -> Bool { true }
    func cancelReading() { status = .cancelled }
}
final class OutputStub {
    var index:Int32
    let frame:CMTime
    init(at time:CMTime?, duration:CMTime) {
        // Seek one frame early. An already emitted frame must never be appended twice.
        frame = duration
        index = max(0,Int32(((time?.seconds ?? 0) / duration.seconds).rounded()) - 1)
    }
    func copyNextSampleBuffer() -> TestFrame? {
        guard index < 12 else { return nil }
        defer { index += 1 }
        return TestFrame(time:CMTimeMultiply(frame,multiplier:index))
    }
}
SWIFT
sed -e '/^    private func make(from start:/,/^    }$/c\
    private func make(from start:CMTime?) throws -> Source {\
        Source(reader:ReaderStub(),output:OutputStub(at:start,duration:built.videoComposition.frameDuration))\
    }
' -e 's/AVAssetReaderVideoCompositionOutput/OutputStub/g;s/AVAssetReader/ReaderStub/g;s/CMSampleBufferGetPresentationTimeStamp/stamp/g;s/CMSampleBuffer/TestFrame/g' Editroom/Engine/ExportFrames.swift
cat <<'SWIFT'
let built = BuiltTimeline()
let expected = (0..<12).map { CMTimeMultiply(built.videoComposition.frameDuration,multiplier:Int32($0)) }
func check(_ problems:[Int:ExportFrames.Trouble], retries:Int) throws {
    let frames = try ExportFrames(built:built,hdr:false,simulated:problems)
    defer { frames.stop() }
    try frames.start()
    var trace = [CMTime](), count = 0
    while let frame = frames.next(cancelled:{ false },restarted:{ count += 1 }) {
        trace.append(frame.time)
        precondition(trace.count <= expected.count)
    }
    precondition(trace == expected && count == retries && frames.error == nil)
}
for _ in 0..<10 {
    try check([:],retries:0)
    try check([0:.failed,4:.stuck,8:.failed,12:.failed],retries:3)
}
let dead = try ExportFrames(built:built,hdr:false,simulated:[2:.dead])
try dead.start()
var count = 0
while dead.next(cancelled:{ false },restarted:{}) != nil { count += 1 }
precondition(count == 2 && dead.error != nil && dead.restarts == 3)
dead.stop()
let cancelled = try ExportFrames(built:built,hdr:false)
try cancelled.start()
cancelled.stop()
cancelled.stop()
precondition(cancelled.next(cancelled:{ true },restarted:{}) == nil)
precondition(cancelled.error == nil && cancelled.restarts == 0)
print("PASS simulated frame stall, retry, duplicate suppression, end boundary, permanent failure and cancellation")
SWIFT
} > "$dir/main.swift"
swiftc -swift-version 5 "$dir/main.swift" -o "$dir/test"
"$dir/test"
