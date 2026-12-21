#!/bin/bash
# Pixel check for the real title artwork when live playback devices are absent.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cp Editroom/Resources/ClassroomGold.png "$out"/
{
echo 'import SwiftUI
import AVFoundation
struct CaptionBlock { let text:String }'
sed -n '/^struct RGBA:/,/^}/p; /^struct TextStyle:/,/^}/p; /^struct TextShadow:/,/^}/p; /^struct TextOutline:/,/^}/p' Editroom/Model/Project.swift
sed -n '1,/^extension RGBA {/p; /^extension RGBA {/,/^}/{ /^extension RGBA {/!p; }' Editroom/UI/Theme.swift
cat Editroom/UI/EditorTypeface.swift
echo 'enum TextRenderer {'
sed -n '/    static func font(_ style: TextStyle/,/^    }/p' Editroom/Engine/CompositionBuilder.swift
echo '}'
sed -n '/^enum CourseClaim {/,/^}/p' Editroom/Engine/CourseRecommendations.swift
sed '/@MainActor private static var recent/,$d' Editroom/Magic/HeadlinePlanner.swift
echo '}'
sed -n '/^enum ClassroomLayout/,/^extension FirstFrameCover/{ /^extension FirstFrameCover/!p; }; /^private enum CoverArtwork/,/^}/p' Editroom/UI/CoverDesigner.swift
cat <<'SWIFT'
let test = "为什么同样努力结果却不同？"
let quote = HeadlinePlan.excerptTitle(test,proposal:nil)!
let root = URL(fileURLWithPath:CommandLine.arguments[1])
let image = NSImage(contentsOf:root.appendingPathComponent("ClassroomGold.png"))!
let size = CGSize(width:720,height:1280)
for (name,title) in [("provisional",quote),("corrected","两个人同样努力\n结果为什么不同？"),("blank","")] {
    let frame = CoverArtwork.jpeg(image,canvas:size,title:title,style:.classroomDefault,classroom:true,plateOnly:true)!
    try frame.write(to: root.appendingPathComponent(name + ".jpg"))
    print(name,frame.count)
}
SWIFT
} > "$out"/check.swift
swiftc "$out"/check.swift -o "$out"/check
"$out"/check "$out"
python3 - "$out" <<'VERIFY'
from pathlib import Path
import sys,subprocess
root=Path(sys.argv[1])
def read(name):
    return subprocess.check_output(["ffmpeg","-v","error","-i",str(root/(name+".jpg")),"-vf","crop=720:336:0:0,format=gray","-f","rawvideo","-"])
blank=read("blank")
for name in ["provisional","corrected"]:
    pixels=read(name)
    assert len(pixels)==len(blank)==720*336
    dark=[i for i,v in enumerate(pixels) if v<80 and blank[i]-v>65]
    assert len(dark)>2500 and min(i%720 for i in dark)>2 and max(i%720 for i in dark)<717
    assert min(dark)//720>70 and max(dark)//720<335
    print("PASS",name,"title ink inside header",len(dark))
VERIFY
