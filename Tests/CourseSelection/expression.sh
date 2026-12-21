#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
python3 - "$d" <<'PY'
from pathlib import Path
import math, struct, sys, wave
for name in ("tone","silent","burst"):
    with wave.open(str(Path(sys.argv[1])/(name+".wav")),"wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(8000)
        for second in range(31):
            level = 9000 if name=="tone" or (name=="burst" and second==0) else 0
            hz = 150 + 10*(second % 8)
            f.writeframes(b''.join(struct.pack("<h",int(level*math.sin(2*math.pi*hz*t/8000))) for t in range(8000)))
PY
for rate in 44100 48000; do
    ffmpeg -loglevel error -i "$d/tone.wav" -ar "$rate" -ac 2 "$d/tone$rate.wav"
done
cat > "$d/Test.swift" <<'SWIFT'
import Foundation
enum CourseVisualSample {
    static func summary(_ url:URL,time:ClosedRange<Double>) async -> String { "" }
}
@main struct Check {
    static func main() async {
        for name in ["tone","tone44100","tone48000","silent","burst"] {
            let file = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent(name+".wav")
            let result = await CourseExpression.analyze(file,time:0...31,text:"为什么",pauses:0)
            if name.hasPrefix("tone") {
                precondition(result.volume != nil && result.pitch != nil && result.detail.contains("4/4"), result.detail)
            } else {
                precondition(result.volume == nil && result.pitch == nil && result.bonus == 0, result.detail)
            }
            print("PASS",name,result.detail)
        }
    }
}
SWIFT
swiftc -parse-as-library Editroom/Engine/CourseExpression.swift "$d/Test.swift" -o "$d/test"
"$d/test" "$d"
