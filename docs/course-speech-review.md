# 中文课程转写、GPT 校对与手动校字

## 使用

- 新导入的中文课程和新识别的中文字幕默认使用本机 Whisper Large V3 Turbo。缺少 Turbo 时可用完整 Large V3。两个都不可用时会提示，不会偷偷切换到 Apple、千问或付费识别 API。源语言跟随设置，外语和语音指令沿用原逻辑。
- 已有课程可以继续使用存档。在「整课讲稿」点击「Whisper 重识别…」，完成后先预览。只有「应用并重算选题」会备份旧稿、更新同素材的本机讲稿缓存，按当前选题设置重新分析整课。旧稿在用户目录 Library/Application Support/AIJianpianMac/Transcripts/before-whisper-*.json。旧稿手工校字不自动迁入不同时间轴。
- 「校字与复核」可以按原文搜索、点击时间听原声、手动改字。允许行内替换、补字、删字和恢复。插入的字沿用相邻字的时码，不为其编造独立发音。删除的文字保留可恢复的时间位置。保留空格，不得跨停顿或删空整行。需要增删整句话时使用时间线的字幕编辑。「手动校字」打开当前校对稿，包括已采用的 GPT 建议。手动修改优先。取消手动编辑可回到之前的选择。
- 字幕面板可选择「Whisper 识别后校字 · 可选 GPT」。只复核选中范围的可见未锁定文字，确认结果写入本次字幕轨的独立转写。既有工程自带的字幕快照不批量重写。
- 在整课讲稿中打开新识别的 Whisper 中文稿时，如果选题方式是 ChatGPT，会先自动筛查，再在本机复听术语，分批交给当前 ChatGPT 判断写法，最后开始选题。可以中途跳过。不对已有配套存档、离线素材和已校订讲稿后台重写。失败可在当前进程继续最近一次校对，变更原稿、素材、词库或模型后重新检查。没有候选时不发术语请求。此步骤仅检查候选词，不保证整份转写没有错误。
- 在「校字与复核」窗口，每批本机复听最多六个短片段，可停止或选单个位置。点击「GPT 校对」可以再校对所选候选。每次最多十二处，内容包含候选词及原文前后各至多十四个字符，使用已选 ChatGPT 模型和推理强度，不传音视频。GPT 明确选择备选术语、复听能唯一定位且读到原写法、目标写法或匹配目标读音时，默认在校对稿中采用。例如两次 Whisper 都写「音盘奇门」，GPT 选择「阴盘奇门」，校对稿即显示后者。复听出现其他冲突词时保留原文。GPT 的语境判断不代表人工听清。可以取消单项，后续批次不会重新勾回。统一保存前不写入讲稿，关闭可放弃。术语校对和整课选题是不同请求，后者遵循原有联网选题设置。
- 术语表用于筛查。数字、否定和条件变化、跨停顿、定位歧义、模型响应不完整均不能自动改字。“无曲”只有上下文明示星曜、复听能独立定位并写作“武曲”、GPT 也选中该名称时才改。模型判定不能替代原声听审。

## 运行环境

优先使用用户目录 Library/Application Support/AIJianpianMac/Whisper/1.9.6/whisper-cli 和同一 App 支持目录 Models 下的 ggml-large-v3-turbo.bin、ggml-large-v3.bin。命令行工具备选目录为 /opt/homebrew/bin、/usr/local/bin，模型备选目录为 ~/.cache/hyperframes/whisper/models。旧版工具可能不能正确处理跨 token 的汉字。运行时不会自动安装或下载。

- [whisper.cpp 1.9.6](https://github.com/ggml-org/whisper.cpp/releases/tag/v1.9.6) 在独立目录编译，使用 Metal 和嵌入式着色器。
- [转换权重仓库](https://huggingface.co/ggerganov/whisper.cpp/tree/5359861c739e955e79d9a303bcbc70fb988958b1) 对应 [OpenAI Whisper](https://github.com/openai/whisper) 的 Large V3 Turbo 和 Large V3。
- Turbo SHA-256 为 1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69，完整版权重为 64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2。

## 实现与检验

- Transcripts.swift 决定中文引擎、读写缓存、备份与校字。WhisperTranscription.swift 解析 DTW 时间点，按音量选择低能量分段位置。每段保留接头上下文；同一个原片时间只归一个窗口。长停顿不摊进后面的词。单个 token 含多个汉字时会在短时段内估算各字边界，不能当作逐字人工标定。
- LocalSpeechWitness.swift 从第一条本机音轨导出短期私有 WAV，结束后清理。默认用完整 Large V3 对 Turbo 的疑点复听。两者属于同一模型家族，可能犯同样的错。CourseSpeechReview.swift 管理术语判定，CaptionProofreader.swift 控制字幕编辑范围。CourseAssembly.swift 和 ClassroomCut.swift 使用本机复听校核剪口。原有否定条件和最终验收继续生效。
- Tests/ClassroomDirector/build.sh 在独立应用副本中运行两组回归。--whisper-sample 读取本机独立的三个 QA 样本。--whisper-advice 使用已确认允许的短文本调用一次 GPT，测试本机复听、结构化判定、默认采用、另存校对副本和模拟手动替换，须在隔离的测试主目录执行。不得把这些诊断等同于完整 UI、成片或准确率验收。

## 同音定位和撤回

- 扩展了星曜、宫位和五行术语。复合词优先校对整词。GPT 明确选用、复听在同一位置读到原拼法和目标拼法的组合时，要求每一个字都能对应。出现第三种不相容写法时保持原文。
- 相邻同音字会干扰定位。对于至少三个字的非保护术语，原有短锚点失败时补查左右各五个汉字，只允许一处带声调读音相同的差别，不接受受保护字变化、多个匹配位置或明确相反的词。术语本身仍需通过校验。
- 选择讲稿时，短间隔下的 Whisper 分块点若位于词中，延后到后续边界。明显停顿和句末标点优先。工作区自测参数 --diagnose-speech 仅读取 QA_LOCAL_DIR 指定的副本和 chain/raw.json，运行本地复听与分句检查，不产生 GPT 结论。
