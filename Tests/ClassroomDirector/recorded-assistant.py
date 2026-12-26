#!/usr/bin/env python3
"""Deterministic CLI fixture. Fail on stale subtitles or a missing review, never contact a provider."""
import json
import sys

prompt = sys.stdin.read()
if "独立审稿人" in prompt:
    assert "titleHook" in prompt
if "果树剪枝看什么" in prompt:
    if "独立审稿人" in prompt:
        revised = "0 果树剪枝看什么？ / 还要看树龄" in prompt
        result = dict(mood="开阔",line=1,effect="提问",ratings=[
            dict(titleHook=True,id=0,line=1,reason="测试得分",hook=25,empathy=15,curiosity=14 if revised else 0,
                 contrast=12 if revised else 0,truth=15,clarity=10,natural=True,faithful=True,reward=True)])
    else:
        assert "沿用已核对的上行「果树剪枝看什么？」" in prompt
        answer = "先看枝条长势" if sys.argv[0].endswith("repeat-only") else "还要看树龄"
        result = {"原话提炼":[dict(first="果树剪枝看什么？",second=answer)],
                  "具体解释":[dict(first="新房应该怎么选",second="首先看看采光")]}
elif "春茶应该怎么采" in prompt:
    if "独立审稿人" in prompt:
        assert "0 春茶应该怎么采？ / 先采一芽一叶" in prompt
        if "specificity" in prompt:
            assert "知识讲解" in prompt and "contrast" not in prompt
            result = dict(mood="开阔",line=1,effect="提问",ratings=[
                dict(titleHook=True,id=0,line=1,reason="具体的采摘方法",topic=23,utility=18,specificity=14,insight=13,
                     truth=15,clarity=9,natural=True,faithful=True,reward=not sys.argv[0].endswith("repeat-only"))])
            print(json.dumps(result,ensure_ascii=False))
            sys.exit(0)
        result = dict(mood="开阔",line=1,effect="提问",ratings=[
            dict(titleHook=True,id=0,line=1,reason="测试原话",hook=24,empathy=19,curiosity=14,contrast=14,
                 truth=15,clarity=9,natural=True,faithful=True,reward=not sys.argv[0].endswith("repeat-only"))])
    else:
        assert "观众复评否决" in prompt
        result = {k:[dict(first="春茶应该怎么采？",second="先采一芽一叶"),
                     dict(first="新房应该怎么选",second="首先看看采光")] for k in ("原话提炼","具体解释")}
elif "课堂短视频标题策划" in prompt:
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
        dict(titleHook=True,id=int(row.split()[0]),line=2,reason="测试引文",hook=21,empathy=18,curiosity=13,contrast=12,truth=15,clarity=9)
        for row in entries])
else:
    raise ValueError("unexpected request")
print(json.dumps(result,ensure_ascii=False))
