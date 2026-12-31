#!/bin/bash
# Offline path checks. No speech inference, downloads or real model files.
set -euo pipefail
if [[ -z "${QA_SCRATCH:-}" ]]; then
    exec python3 "$(dirname "$0")/../../scripts/qa_workspace.py" bash "$0" "$@"
fi
cd "$(dirname "$0")/../.."
d=$(mktemp -d "$QA_SCRATCH/paths.XXXXXXXX")
export QA_WHISPER_ROOT="$d/model fixtures"
mkdir -p "$d/home" "$QA_WHISPER_ROOT/Models" "$QA_WHISPER_ROOT/Whisper/1.9.6"
touch "$QA_WHISPER_ROOT/Models/ggml-large-v3.bin" "$QA_WHISPER_ROOT/Models/ggml-large-v3-turbo.bin"
touch "$QA_WHISPER_ROOT/Whisper/1.9.6/whisper-cli"
chmod 700 "$QA_WHISPER_ROOT/Whisper/1.9.6/whisper-cli"
sed -n '1,/^    static var installed:/p' Editroom/Engine/LocalSpeechWitness.swift > "$d/main.swift"
cat >> "$d/main.swift" <<'SWIFT'
}
let env = ProcessInfo.processInfo.environment
let home = env["CFFIXED_USER_HOME"]!
let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
precondition(support.path.hasPrefix(home + "/"))
let url = URL(fileURLWithPath:home).appendingPathComponent("empty.room")
try Data().write(to:url,options:.withoutOverwriting)
precondition(url == url.standardizedFileURL)
for turbo in [false,true] {
    let engine = LocalSpeechWitness.find(turbo:turbo)
    #if EDITROOM_QA
    precondition(engine?.model.path.hasPrefix(env["QA_WHISPER_ROOT"]! + "/Models/") == true)
    precondition(engine?.turbo == turbo)
    #else
    precondition(engine == nil)
    #endif
}
SWIFT
for mode in EDITROOM_QA NORMAL; do
    swiftc -D "$mode" -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$d/main.swift" -o "$d/probe"
    HOME="$d/home" CFFIXED_USER_HOME="$d/home" "$d/probe"
    echo "PASS $mode home isolation, project path and Whisper lookup"
    rm "$d/home/empty.room"
done
