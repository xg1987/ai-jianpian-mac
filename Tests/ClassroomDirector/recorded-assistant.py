#!/usr/bin/env python3
"""Deterministic CLI fixture. Fail on stale subtitles or a missing review, never contact a provider."""
import json
import sys

prompt = sys.stdin.read()
if "课堂短视频标题策划" in prompt:
    assert "茶园" in prompt and "实际前三秒" in prompt
    titles = {
        "反常识型": ("去到茶园干嘛呀", "原来是采新茶"),
        "悬念好奇型": ("为什么去到茶园", "采新茶是什么？"),
        "痛点共鸣型": ("去茶园怎么制茶", "采新茶你知道吗"),
        "认知冲突型": ("茶园的鲜叶", "怎么用来制茶？"),
        "价值获得型": ("去茶园采新茶", "老师讲的是制茶"),
    }
    if "不要重复已选标题" not in prompt or sys.argv[0].endswith("repeat-only"):
        titles = {"反常识型":titles["反常识型"]}
    result = {k:[dict(first=a,second=b)] for k,(a,b) in titles.items()}
elif "独立审稿人" in prompt:
    assert "茶园" in prompt and "实际前三秒" in prompt
    entries = prompt.split("\n候选标题\n")[-1].splitlines()
    result = dict(mood="开阔",line=1,effect="提问",ratings=[
        dict(id=int(row.split()[0]),line=2,reason="测试引文",hook=21,empathy=18,curiosity=13,contrast=12,truth=15,clarity=9)
        for row in entries])
else:
    raise ValueError("unexpected request")
print(json.dumps(result,ensure_ascii=False))
