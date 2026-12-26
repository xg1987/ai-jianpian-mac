#!/usr/bin/env python3
"""Offline native app test. Build the editor with -D HEADLINE_FIXTURE and
Tests/ClassroomDirector/HeadlineFixture.swift added to the sources. Run this file
with --prepare DIR once (requires espeak-ng and ffmpeg). From a Mac desktop run
the test app with --selftest --classroom-auto DIR/test.room EMPTY_DIR --fixture
DIR/low. Repeat with DIR/single, DIR/rejected or DIR/unavailable, always with
a fresh output directory. DIR/bad-cut must refuse to create a draft."""
import json
import pathlib
import re
import shutil
import subprocess
import sys
import uuid
import wave

def prepare(folder):
    folder.mkdir(parents=True, exist_ok=True)
    for mode in ["low", "single", "rejected", "unavailable", "bad-cut"]:
        tool = folder / mode
        shutil.copyfile(__file__, tool)
        tool.chmod(0o700)
    text = "孩子越催越不动，到底在等什么？孩子担心一动笔就被挑错。如果刚写下第一个字就有人在旁边指出错误，他还敢接着写吗？让孩子从容易的题目开始，先自己动手做一遍。做完了再一起看，留出让他想办法的时间。先问孩子哪道题想自己试，再把讲解留到他主动开口的时候。"
    audio = folder / "test.wav"
    subprocess.run(["espeak-ng", "-v", "cmn", "-s", "176", "-w", str(audio), text], check=True)
    with wave.open(str(audio)) as speaker:
        duration = speaker.getnframes() / speaker.getframerate()
    video = folder / "test.mp4"
    subprocess.run(["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24",
                    "-i", str(audio), "-t", str(duration), "-c:v", "libx264", "-preset", "veryfast",
                    "-c:a", "aac", "-af", "volume=0.1", str(video)], check=True)
    def uid():
        return str(uuid.uuid4()).upper()
    def track(kind):
        return dict(hidden=False,duckDB=0,kind=kind,id=uid(),muted=False,locked=False,solo=False,gainDB=0)
    asset = dict(id=uid(),name=video.name,path=str(video),relativePath=video.name,hasAudio=True,
                 height=360,width=640,fps=24,duration=duration,kind="video")
    excerpt = dict(assetID=asset["id"],time=[0,duration],text=text,topic="孩子越催越不动",selectionAngle="提问")
    project = dict(courseSourceID=asset["id"],courseSelection=excerpt,clips=[],assets=[asset],width=720,height=1280,
                   fps=30,settingsLocked=False,videoTracks=[track("video")],audioTracks=[track("audio")])
    (folder / "test.room").write_text(json.dumps(dict(version=1,project=project)))
    step = (duration - 0.2) / len(text)
    words = [dict(start=i*step,end=(i+1)*step,text=c) for i,c in enumerate(text)]
    (folder / "test.mp4.json").write_text(json.dumps(dict(language="zh_CN",words=words)))

if sys.argv[1] == "--prepare":
    prepare(pathlib.Path(sys.argv[2]).resolve())
    sys.exit(0)

mode = pathlib.Path(sys.argv[0]).name
prompt = sys.stdin.read()
assert "孩子" in prompt
if "课堂短片剪辑师" in prompt:
    result = dict(first=0,last=max(map(int,re.findall(r"^\[(\d+)\] ",prompt,re.M))),subject="孩子")
elif "独立审查实际剪出" in prompt:
    result = dict(independentOpening=True,singleTopic=mode!="bad-cut",answered=True,reason="回归测试",
                  selfContained=True,useful=True,openingTerm="孩子",explanation=1,takeaway=max(map(int,re.findall(r"^\[(\d+)\] ",prompt,re.M))),
                  viewerGain="讲解留到他主动开口的时候")
elif "课堂短视频标题策划" in prompt:
    assert "实际前三秒" in prompt
    if mode == "unavailable":
        sys.exit(17)
    result = {"悬念好奇型":[dict(first="孩子越催越不动",second="到底在等什么？")]}
elif "独立审稿人" in prompt:
    assert "实际前三秒" in prompt
    score = 20 if mode=="single" else 15
    result = dict(mood="沉静",line=0,effect="提问",ratings=[
        dict(titleHook=True,id=0,line=0,reason="具体处境",hook=score,empathy=16,curiosity=11,contrast=10,
             truth=0 if mode=="rejected" else 15,clarity=8,natural=True,faithful=True,reward=True)])
else:
    raise ValueError("Unexpected call")
print(json.dumps(result,ensure_ascii=False))
