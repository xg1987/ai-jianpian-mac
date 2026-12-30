# 中文离线识别

Apple Silicon 构建机需要 Xcode 命令行工具和支持 Rust 2024 的 Rust 工具链。在仓库根目录执行以下命令。第一步下载固定提交的源文件、中文权重、语音检测模型和授权文件，此后可以离线编译。

```sh
scripts/prepare-tinyasr.sh
scripts/build-tinyasr.sh build/TinyASR
bash Tests/TinyASR/run.sh
```

Xcode 从 build/TinyASR 打包六个文件。更改辅助程序后重新执行第二步。个人版脚本 scripts/build-personal.sh 会自行执行离线编译。缓存默认在 build/tinyasr，通过 TINYASR_CACHE 可指定独立绝对路径。模型、编译器和个人录音不纳入版本库。

识别器只处理本机文件。一个进程读取一条音轨，逐块转换为 16 kHz 单声道，使用独立工作目录。只有进程正常结束并写入完成标记才解析结果。中文词表最多 64 项，每项 2 至 12 个汉字，自定义条目优先。词表影响解码候选，不强制改写。原有 GPT 校字、复听及选题另按应用设置执行。

Tests/TinyASR 使用替身验证调度及错误分支。真实语音验收还需使用隔离课程副本，检查长音轨尾部、逐条渲染的字幕、原音与导出时间差，并对照独立听辨记录验证术语。
