#!/usr/bin/env python3
"""Stage a signed personal release for the Mac app's release channel."""
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
app = root / "build/一宸国学文化.app"
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
account = info["CFBundleIdentifier"]
build = info["CFBundleVersion"]
if not build.isascii() or not build.isdecimal():
    raise ValueError("构建号必须是非负整数")
subprocess.run(["bash", root / "Tests/CourseSelection/filters.sh"], check=True)
tools = root / "build/sparkle/bin"
public = subprocess.check_output([tools / "generate_keys", "--account", account, "-p"], text=True).strip()
if public != info["SUPublicEDKey"]:
    raise ValueError("签名公钥与应用不一致")
subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
folder = Path.home() / "Library/Application Support/AIJianpianMac/Updates"
folder.mkdir(parents=True, exist_ok=True)
namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", namespace)
version = info["CFBundleShortVersionString"]
with tempfile.TemporaryDirectory(dir=folder) as work:
    work = Path(work)
    archive = folder / f"AIJianpian-{build}.zip"
    candidate = work / archive.name
    subprocess.run(["ditto", "-c", "-k", "--keepParent", "--sequesterRsrc", app, candidate], check=True)
    try:
        os.link(candidate, archive)
    except FileExistsError:
        if hashlib.sha256(candidate.read_bytes()).digest() != hashlib.sha256(archive.read_bytes()).digest():
            raise SystemExit("此构建号已有不同的归档，请提高构建号")
    signature = subprocess.check_output([tools / "sign_update", "--account", account, "-p", archive], text=True).strip()
    subprocess.run([tools / "sign_update", "--account", account, "--verify", archive, signature], check=True)
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "一宸国学文化"
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"一宸国学文化 {version}"
    if version == "0.1.8":
        ET.SubElement(item, "description").text = "新增智能去水词，可剪掉带时间标记的中文犹豫音。字幕支持课堂常见错字纠正和中文分词断句。两项均在剪辑菜单。"
    if version == "0.1.9":
        ET.SubElement(item, "description").text = "剪辑窗口顶部新增素材、音频、文本、字幕、特效、转场六个分类。点击分类即可在左侧操作。"
    if version == "0.1.10":
        ET.SubElement(item, "description").text = "封面设计可全屏预览。点“封面标题”打开可拖动的小窗口，边输入边看效果。视频选帧自动隐藏口播字幕，可将金色课堂背景用于全片。"
    if version == "0.1.11":
        ET.SubElement(item, "description").text = "新建项目自动使用全片金色课堂背景，后续添加的视频也会沿用。封面标题输入浮窗调整了宽高，方便边输入边看完整画面。"
    if version == "0.1.12":
        ET.SubElement(item, "description").text = "本版收录当前课堂剪辑界面、全片金色课堂背景和可移动的封面标题编辑窗。"
    if version == "0.1.13":
        ET.SubElement(item, "description").text = "修复删除字幕后重新识别无法恢复的问题。关闭“同时清空已有字幕”时也可以重新生成已删除的字幕。"
    if version == "0.1.14":
        ET.SubElement(item, "description").text = "保留原字幕时重新识别会在上方新增一行。自动剪停顿检测原声，识别结果显示字幕条数及裁剪量。"
    if version == "0.1.20":
        ET.SubElement(item, "description").text = "课堂画面收回过强美白。在支持的 Mac 上，放大的课堂镜头自动使用本机超分辨率，改善眉眼和嘴型的清晰度。"
    if version == "0.1.21":
        ET.SubElement(item, "description").text = "封面设计支持点击预览后用左右方向键逐帧挑选表情。长按可连续选帧。"
    if version == "0.1.22":
        ET.SubElement(item, "description").text = "封面选帧沿用正片的课堂调色和清晰度。可直接左右拖动画面或用触控板横滑选表情，全屏也支持。保存时保留预览中的亮度。"
    if version == "0.1.23":
        ET.SubElement(item, "description").text = "中文口播字幕按标点和可用宽度逐行切换。标点用于断句，朗读中的文字沿用所选高亮颜色。"
    if version == "0.1.24":
        ET.SubElement(item, "description").text = "新课堂标题默认使用右倾宋体和黑字白边。单行和双行都以金色标题区的同一底边居中对齐。"
    if version == "0.1.25":
        ET.SubElement(item, "description").text = "剪接相机原声时自动柔和衔接。画面照常直切，配乐、提示音和已经设置的淡入淡出各自保留。"
    if version == "0.1.26":
        ET.SubElement(item, "description").text = "课堂原声接入下一段时默认用半秒淡入，上一段末尾轻收音。已手动设置的淡入淡出优先。"
    for key, value in [("version", build), ("shortVersionString", version), ("minimumSystemVersion", info["LSMinimumSystemVersion"])]:
        ET.SubElement(item, f"{{{namespace}}}{key}").text = value
    if version == "0.1.27":
        ET.SubElement(item, "description").text = "口播配乐支持本机个人曲库。点击曲目的圆形封面可以试听、暂停和继续播放。"
    if version == "0.1.28":
        ET.SubElement(item, "description").text = "口播配乐的中文曲名居中显示，列表隐藏排序编号，圆形封面支持试听和暂停。"
    if version == "0.1.29":
        ET.SubElement(item, "description").text = "清理旧配乐，全部音乐与口播配乐均显示个人曲库，特效音单独保留。"
    if version == "0.1.30":
        ET.SubElement(item, "description").text = "时间线分割按当前选区执行。字幕、画面、原声和配乐可单独剪开，支持撤销与保存，并保留逐词高亮。"
    if version == "0.1.31":
        ET.SubElement(item, "description").text = "检查更新会连接 GitHub 的私有正式发布渠道。其他 Mac 可联网获取签名安装包，首次使用可在设置中配置只读访问。"
    if version == "0.1.32":
        ET.SubElement(item, "description").text = "智能剪辑在右侧栏中展开，再点可返回工程参数。收起后保留输入、进度和结果，支持独立窗口和原片时间码预览。"
    if version == "0.1.33":
        ET.SubElement(item, "description").text = "智能剪辑支持中文实时语音对话和本机语音转文字，口述要求可先修改再执行。"
    if version == "0.1.34":
        ET.SubElement(item, "description").text = "修复智能剪辑实时语音已连接却收不到麦克风声音的问题，结束听写后可直接重试通话。"
    if version == "0.1.36":
        ET.SubElement(item, "description").text = "智能剪辑沿用课堂人物调色、固定封面和已保存的字幕字体，自动铺配乐与提示音。片头保留发音前的自然间隙，播放器会预读原声再起播。"

    if version == "1.4.64":
        ET.SubElement(item, "description").text = "优化更新缓存管理。启动时回收已下载完成的临时安装包，优先保留近期可续传的下载进度。下载前检查磁盘可用空间，空间不足时提前提示。开发测试改用独立临时目录并自动回收，不清理课程原片、工程、已导出作品或在用模型。"
    if version == "1.4.63":
        ET.SubElement(item, "description").text = "新增内置 TinyASR 中文离线识别和课堂术语提示。新转写在自动模式下优先使用 TinyASR，识别失败时尝试可用的本机 Whisper，也可在设置中手选引擎。既有讲稿保留，可在整课讲稿中重新识别、预览后确认替换。GPT 校字与选题仍按原设置执行。同音字、专有名词及剪口请对照原声复核。"
    if version == "1.4.62":
        ET.SubElement(item, "description").text = "使用 9∶16 金色课堂模板导出 MP4 时，单条和批量导出默认在最后一帧的金色背景加入 331 项关键词，不透明度为 5%。自动避让标题、人物和姓名底栏。手动导出时可在「课堂末帧」取消勾选。预览、原工程和历史导出保持不变。平台是否识别或收录由各平台决定。"
    if version == "1.4.61":
        ET.SubElement(item, "description").text = "智能剪辑、批量剪辑和定时刷新不再主动读取声音库钥匙串。重新打开应用后默认用本地声音，需要云端声音时在「音频」点「启用云端」，本次打开期间复用连接。新增 GPT 标题钩子与开场主线审核，按起因、经过、结果或问题、解释、结论策划，缺少上下文时尝试调整原声选段。原有作品与已审核选题保留，新规则用于新策划。生成结果仍需核对原声、字幕和剪口。"
    if version == "1.4.60":
        ET.SubElement(item, "description").text = "GPT 整课选题支持逐条保存策划、暂停和继续。单条超时不再中断其他候选，技术失败可单独重试。讲稿面板显示候选、处理进度与通过数量。修复部分跨段剪辑因帧取整误报重叠，以及字幕把数字时间拆开的情况。升级后如有未完任务，请在讲稿面板点“继续生成”。每门课最多并行处理三条候选，自动重试会消耗模型额度。推荐数量取决于内容和审核结果，导出后仍请核对原声和字幕。"
    if version == "1.4.59":
        ET.SubElement(item, "description").text = "GPT 分章发掘选题，跨章寻找原话，取消固定选题数、原声段数和成片时长限制。按剪后前三秒的逐词转写复审开场，核对标题、正文和结尾。未选中单条时可批量剪辑多条已审核选题，逐条保存，勾选“验收后导出”后分别排队。新版需重新分析旧推荐，云端分析会发送讲稿文字并消耗模型额度，长课可能增加用量。推荐和出片数量取决于内容及审核结果，请核对原声、剪口和字幕。"
    if version == "1.4.58":
        ET.SubElement(item, "description").text = "整课讲稿支持由 GPT 联合策划标题、开场、正文和结尾，按实际剪辑顺序复审。修复了同一句内两段不同原声被误判为重复的问题。GPT 已审核通过的方案不再因本机评分或起音静音不足被否决。首次使用新版需重新分析旧推荐，云端分析会发送讲稿文字并消耗模型额度。自动剪辑仍可能无法出片，请回听起音和剪口并核对字幕。"
    if version == "1.4.57":
        ET.SubElement(item, "description").text = "课堂剪辑支持整课选题和跨段策划。选择 ChatGPT 或云端 API 后，应用会按整课讲稿查找原话，先核对开场、正文、结尾与标题，再推荐。缺少前提时可重新检索一次。一键剪辑沿用已审核的标题和片段顺序。升级后旧推荐需重新分析，云端分析会发送课程文字并消耗模型额度。跨段复听需要本机 Whisper。已知限制是自动剪辑仍可能无法出片，真实 GPT 整课自动导出尚未完成验收，请核对原声和字幕。"
    if version == "1.4.56":
        ET.SubElement(item, "description").text = "课堂剪辑新增整课讲稿分析，联合策划标题、开场、正文和结尾，并根据剪后时间线复审。支持 Whisper 中文转写、术语校对、手动改字和验收后自动导出。使用中文转写需本机已配置 Whisper 工具和模型。已知限制：自动剪辑仍可能无法出片，尤其是转写有歧义、开场缺少前提或剪口不安全时。请核对原声与字幕，必要时手动校字或更换选题。"
    if version == "1.4.55":
        ET.SubElement(item, "description").text = "修复整课讲稿核对时进度反复归零、跨句原话被误删的问题。选题总分用于排序，保留内容完整性、原声和字幕检查。ChatGPT 批量核对并逐批显示可剪选题。"
    if version == "1.4.54":
        ET.SubElement(item, "description").text = "整课讲稿自动判断内容、补足上下文并试剪。推荐选题只显示通过检查的片段，已剪辑单独查看。空白视频时间线支持一键智能剪辑。"
    if version == "1.4.53":
        ET.SubElement(item, "description").text = "新增个人云端声音库。配乐和音效可试听、收藏、跨设备复用和同步删除，已加入工程的副本保留。课堂剪辑支持同题多段试剪，修复更换开头后闪现旧封面的问题。可按需启用 Sound 原创配乐与音效、GPT-6.3 Astra 选段分析和成片复审。联网功能需相应账号和插件，自动生成与联网复审默认关闭。"
    if version == "1.4.52":
        ET.SubElement(item, "description").text = "修复旧版视频预览临时文件长期残留导致磁盘占满的问题。启动及运行期间自动清理，预览缓存控制在 2 GB，7 天未使用自动回收，磁盘空间不足暂停生成，设置中显示占用并支持独立清理。正在写入的预览受保护，原始视频、工程、字幕及模型不受影响。"
    if version == "1.4.51":
        ET.SubElement(item, "description").text = "修复课堂剪辑遇到承接词或先举例后点题时反复失败的问题。按原声时间选择可用开头，复审未通过时保留可编辑的原段草稿与字幕，避免空时间线。待复核草稿不计入已剪和偏好学习。"
    if version == "1.4.50":
        ET.SubElement(item, "description").text = "课堂推荐区分精选与待复核，可预览并补入同一话题的相邻原话。自动成片核对实际时长、前三秒、解释和结论，拦截只有几秒的残片。标题加强口语、原意与重复检查，标题待确认时仍可保留已通过复审的剪辑。"
    if version == "1.4.49":
        ET.SubElement(item, "description").text = "课堂剪辑通过内容复审后，即使标题不足 80 分或只有一个合格标题，也保留视频、字幕和配乐。标题可单独重写或手动确认。加强两行标题的断句检查，过滤问到一半就换行的候选，重开工程时复核旧候选。"
    if version == "1.4.48":
        ET.SubElement(item, "description").text = "修复标题评分不足或仅有一个合格标题导致整条课堂剪辑失败的问题。通过内容复审后保留视频、字幕和配乐。未满 80 分但符合原话的候选标为待优化，可单独重写或手动确认。保存重开后仍可继续选标题。"
    if version == "1.4.47":
        ET.SubElement(item, "description").text = "整课选题可选择已登录的 ChatGPT，云端发送前需确认。支持切换目标观众，逐条复评前三秒、共鸣、划走风险和收获，按原话回听。智能排序主要参考模型复评，开启学习后结合已关联的视频号表现。"
    if version == "1.4.46":
        ET.SubElement(item, "description").text = "课堂推荐剪辑会按原声核对前三秒、主题和收尾，去掉无关话题，保留已校正字幕。标题按成片原话分五类创作、核验和补写。自动选段复审未通过或合格标题不足两个时保留原工程并提示。"
    if version == "1.4.45":
        ET.SubElement(item, "description").text = "课堂剪辑会根据内容选择配乐和提示音，减少重复，并参考选片反馈和已录入的发布表现调整推荐。优化长视频拖动预览、音画起播和逐帧裁剪。AI 支持新建、打开、另存工程，剪辑前可预览覆盖范围，批量删除片段可一次撤销。加强原话、标题和导出画面的检查。"
    if version == "1.4.44":
        ET.SubElement(item, "description").text = "进一步加固 Sparkle 自动升级前台弹窗逻辑：拦截后台低优先级延后提醒并立即置顶呼出升级提示窗，消除 KVO 延迟，确保新版上线后所有用户打开或切回软件时无需手动点击即可看到升级弹窗。"
    if version == "1.4.43":
        ET.SubElement(item, "description").text = "彻底修复更新不自动弹窗的问题：禁用 Sparkle 静默后台等待退出模式（SUAllowsAutomaticUpdates=false），发现新版本后立即在前台主动弹出官方升级提示窗（启动 3 秒、切回前台及每 5 分钟自动检测，不再需要手动点击）；修复点击「检查更新…」撞上后台会话时的无反应 Bug，并在设置界面直观显示可升级版本及聚焦窗口状态。"
    if version == "1.4.42":
        ET.SubElement(item, "description").text = "大幅优化智能剪辑聪明度与标题表现力：松绑标题策划对口语连接词与网感表达的过度拦截（阈值调优至 80 分并扩充审稿容忍度），避免好标题被退回字幕原话硬切；恢复口播/课堂短片“黄金前 3 秒强钩子”剪辑策略并消除 Prompt 前后矛盾；修复 Codex 模型清单优先选择全量模型并过滤 ultra 高耗档，修复 DeepSeek 默认模型名称（deepseek-chat）与 Gemini CLI 未登录拦截及 auto 参数报错；移除审片对停顿空隙的后台静默删除，并加快软件自动更新检查至每 5 分钟及切回软件时触发。"
    if version == "1.4.41":
        ET.SubElement(item, "description").text = "修复课堂剪辑标题缺失。标题创作与评分沿用剪辑时选择的模型，未配置模型时使用本机千问。标题未通过核验时优先保留原标题，否则从字幕提取原话并标为待确认。封面取帧失败时仍可显示标题。支持在「智能剪辑 → 标题策划」中单独补标题，导出前提醒核对。"
    if version == "1.4.40":
        ET.SubElement(item, "description").text = "课堂讲稿支持补入上文和本机问答试剪。逐段复听问题、轻声回答、结果和跳剪，确认后再生成。可在试剪字幕中补字、校准首字时间，保留原声。审片新增指代、换人、跨段、片尾转折和标题回应提示。涨粉试剪和引流策划分开显示。修复重复打开讲稿时重写未变选段记录的问题。"
    if version == "1.4.39":
        ET.SubElement(item, "description").text = "智能剪辑的审片报告新增「陌生观众」。本机 AI 从企业老板、普通女性、家长和国学初学者四个视角模拟初看反应，点原句可定位到成片。新增开场铺垫、课堂互动、重复原声和片尾回应检查。模拟反馈仅供剪辑参考，不代表视频号实际数据。"
    if version == "1.4.38":
        ET.SubElement(item, "description").text = "修复把原课金句剪到片头时，合并校对过的字幕可能缺失或带入前后句的问题。重复使用同段原声时，字幕按各自切点显示。审片按原声字词检查字幕缺口，短于三秒也会提醒。"
    if version == "1.4.37":
        ET.SubElement(item, "description").text = "保存失败会保留工程并阻止误关。原片离线或字幕未就绪时会提示，导出核验后才替换旧文件。加强智能剪辑指令、标题依据和原声检查，改进已剪标记和视频号报表关联。"
    if version == "1.4.36":
        ET.SubElement(item, "description").text = "整课讲稿支持反复显示和隐藏已剪片段，推荐数量随列表更新。切回全文后再次查看推荐，默认只显示待剪内容。"
    if version == "1.4.35":
        ET.SubElement(item, "description").text = "整课讲稿新增同课语气起伏对照、观众复评与偏好排序。可在设置中开启本机学习，按最近 60 个不同选段的导出记录优化配乐、字幕和标题偏好。视频号支持从指定目录自动读取 XLSX、CSV、TSV 作品报表，按标题关联已剪作品。"
    if version == "1.4.34":
        ET.SubElement(item, "description").text = "标题策划新增反常识、悬念好奇、痛点共鸣、认知冲突、价值获得五类，每类择优展示一个通过原话核验的 90 分以上标题（含 90 分）。新作品优先采用最高分。API Key 模式使用所选在线模型，其他模式使用本机千问。"
    if version == "1.4.33":
        ET.SubElement(item, "description").text = "AI 标题策划与智能剪辑仅推荐通过原话核验且达到 90 分的标题。最多生成三轮，展示至多五个。过滤旧低分候选，无合格标题时不采用未评分备用标题。"
    if version == "1.4.32":
        ET.SubElement(item, "description").text = "课件推荐支持回听前后句和查找已剪作品；标题候选上限五个；审片自动调整可核验的配乐和空档，复核后可恢复初剪；新增成片播放检查、课堂剪辑偏好和跨 Mac 工程素材检查。"
    if version == "1.4.31":
        ET.SubElement(item, "description").text = "新增六角色审片，支持按时间回看、调低配乐和复核。课堂封面新增 AI 标题策划，按原话核验候选并以百分制排序。语义分析和标题生成需要本机主题模型。"
    if version == "1.4.30":
        ET.SubElement(item, "description").text = "智能剪辑在 Codex 登录模式下自动同步本机可见的模型及思考强度，保留上次选择。"
    if version == "1.4.29":
        ET.SubElement(item, "description").text = "彻底修复 Gemini CLI 退出码 42（stdin 吞输入与空 -p 参数）及 True color/STARTUP 英文噪音警告；准确校检 google_accounts.json active 登录状态并默认引导个人用户使用可用性稳定的 Gemini API Key 模式，经真实运行与 SelfTest 验证通过。"
    if version == "1.4.28":
        ET.SubElement(item, "description").text = "更新 Gemini 模型列表为最新（Gemini 3.5 Flash / 3.1 Flash Lite / 2.5 Pro / Auto），在 API Key 弹窗增加一键选模型与 Google AI Studio 获取入口；过滤 CLI 终端英文噪音、精准汉化 Gemini Code Assist 停用与登录弹窗提示。"
    if version == "1.4.27":
        ET.SubElement(item, "description").text = "优化自动更新弹出体验：将自动检测间隔从 24 小时缩短为 30 分钟，并在启动 3 秒后静默检查一次更新；检测到新版本时自动弹出更新提示窗，无需手动点击检查。"
    if version == "1.4.26":
        ET.SubElement(item, "description").text = "修复讲稿选段模式下智能剪辑失败时被笼统提示“未应用”而掩盖真实报错（如额度上限、登录失效）的问题；修复右侧智能剪辑面板选段文本与结果提示上下重叠遮挡的排版问题；并在 ChatGPT 列表加入 GPT-6.3-Astra。"
    if version == "1.4.25":
        ET.SubElement(item, "description").text = "记住上次选择的导出目录，导出时暂停后台预览缓存，推荐列表自动扣除已剪选段。"
    if version == "1.4.24":
        ET.SubElement(item, "description").text = "修复打开工程或讲稿时自动弹出系统钥匙串密码框的问题：整课讲稿默认使用本机模型不后台读取钥匙串（可在设置中手动开启云端精选），并为已解锁的密钥增加会话内存缓存避免重复询问。"
    if version == "1.4.23":
        ET.SubElement(item, "description").text = "修复深度复审发现的 3 个隐患：为 Gemini CLI 传入独立临时草稿会话（?draft=）避免操作偏差，云端讲稿选段失败时自动无缝回退至本机模型（并修正提示文案与千问推理截断），以及兼容 Gemini/Grok 无参工具调用空参数。"
    if version == "1.4.22":
        ET.SubElement(item, "description").text = "整课讲稿爆款选材支持优先调用已配置的云端大模型（如 DeepSeek、通义千问、Gemini、OpenAI、Grok 等），并加强主讲人核心输出与纯学员闲聊的区分过滤。"
    if version == "1.4.21":
        ET.SubElement(item, "description").text = "重构整课讲稿「只看推荐」选材逻辑：自动过滤查作业、课堂加分、传麦与泛泛闲聊，取消低质量「原话备选」凑数，按爆款短视频5要素（前3秒钩子、大众痛点、认知反转、干货密度、内容纯净）精选并排序。"
    if version == "1.4.20":
        ET.SubElement(item, "description").text = "新增 Gemini CLI 账号免 Key 登录模式（支持在面板切换「账号登录 (CLI)」与「API Key」，并将 Gemini 默认模型更新为 gemini-2.5-flash）；新增 Grok 剪辑助手（支持 xAI API Key 接入）。"
    if version == "1.4.19":
        ET.SubElement(item, "description").text = "优化短视频剪辑节奏与播放流畅度：智能剪辑不再过度碎切正常呼吸停顿（仅剪长停顿与明显重说）；无转场硬切复用同一视频轨道消除切点卡顿，增加 15ms 音频微淡入淡出消除爆音突兀感，并放宽音画同步微调阈值。"
    if version == "1.4.18":
        ET.SubElement(item, "description").text = "强化爆款封面标题与吸睛逻辑（杜绝流水账复述，提炼痛点/反常识/悬念）；新增转写缓存随词库版本刷新、强制重识、AI 语义精修错别字，以及设置页一键清理本地缓存。"
    if version == "1.4.17":
        ET.SubElement(item, "description").text = "优化中文字幕识别与断句：内置国学与课堂高频词库并自动合并自定义词汇，扩展常见同音错别字上下文纠错，缩短竖屏中文单条字幕上限并按子句标点与停顿自然断句。"
    if version == "1.4.16":
        ET.SubElement(item, "description").text = "全面升级智能剪辑文案与流量选段：解除问句与痛点标题限制，支持两行吸睛封面标题、黄金前3秒金句前置、过滤口播寒暄并优化封面兜底文案。"
    if version == "1.4.15":
        ET.SubElement(item, "description").text = "默认关闭主轨磁吸，独立分割、删除、裁剪与剪切视频不再连带删掉或拖偏人声和字幕；工作栏新增分离音频按钮，拖拽覆盖时高亮预警，并支持拖动字幕左边缘。"
    if version == "1.4.14":
        ET.SubElement(item, "description").text = "智能剪辑整条撤销前会确认并保存可恢复的作品。输入剪辑要求时撤销只影响正在编辑的文字。"
    if version == "1.4.13":
        ET.SubElement(item, "description").text = "智能剪辑的 ChatGPT 新增 API Key 连接方式，可使用 OpenAI 项目密钥分析讲稿和剪辑。六个在线助手每行三个排列，并改进切换助手时的面板布局。"
    if version == "1.4.11":
        ET.SubElement(item, "description").text = "修复开启课堂自动两倍超分辨率后，整段预览可能只剩模板、导出停滞的问题。高清处理准备期间会持续显示原片画面。"
    if version == "1.4.10":
        ET.SubElement(item, "description").text = "课堂选段复核原话和句尾。文件菜单可打包工程和素材。更新下载支持断点续传，打开工程会显示具体错误。新增四种在线剪辑助手，以及旧系统本机讲稿和字幕识别。"
    if version == "1.4.9":
        ET.SubElement(item, "description").text = "修复重开长课工程时，后台读取音频波形可能导致整个编辑器意外退出的问题。波形在独立进程中生成，并复用已有缓存，可与讲稿转写同时进行。"
    if version == "1.4.8":
        ET.SubElement(item, "description").text = "整课讲稿显示原片转写时长和百分比；「只看推荐」显示模型准备、主题整理、筛选和复核的进度。内置十五首课堂配乐和独立封面。整课推荐会复核跨段练习，并按选段原话修正标题与理由。"
    if version == "0.1.46":
        ET.SubElement(item, "description").text = "整课讲稿可逐段推荐短视频选题，显示推荐理由、课堂原话与原片时间。长课以至少二十个独立候选为目标，点选后可试听或交给智能剪辑。"
    if version == "0.1.45":
        ET.SubElement(item, "description").text = "整课讲稿可独立阅读、回听并选段。智能剪辑保留讲稿选段，改标题时直接刷新金色封面，沿用取帧、字幕和音画切点。"
    if version == "0.1.44":
        ET.SubElement(item, "description").text = "导出窗口与工程标签使用同一个封面标题作为默认文件名。旧工程自动沿用的新片文件名随封面更新，手动指定的导出名可继续使用。"
    if version == "0.1.43":
        ET.SubElement(item, "description").text = "拖动字幕右边缘可延长或缩短显示时间，支持改字与撤销。片头指定词及其原声可在本机按逐字时间快速剪除。"
    if version == "0.1.42":
        ET.SubElement(item, "description").text = "工程标签跟随封面标题更新。无封面标题时显示工程文件名。"
    if version == "0.1.41":
        ET.SubElement(item, "description").text = "全选或多选课堂视频时可一起调节画面和人脸美颜。不同数值标为多值，单次修改只应用于当前参数。"
    if version == "0.1.40":
        ET.SubElement(item, "description").text = "应用显示名称更新为「一宸国学文化」。"
    if version == "0.1.39":
        ET.SubElement(item, "description").text = "课堂美颜支持分别调节面部提亮、降噪、磨皮和肤色均匀，输入后自动预览。精简中间调亮度说明。"
    if version == "0.1.38":
        ET.SubElement(item, "description").text = "课堂片段支持可选的人脸降噪和匀肤，中间调亮度可在 0–100% 之间输入并预览。"
    if version == "0.1.37":
        ET.SubElement(item, "description").text = "选中课堂视频可在右侧查看并修改提亮、偏色校正、锐化及超分辨率门槛。参数随片段保存，支持恢复课堂默认值。"

    ET.SubElement(item, "enclosure", {"url": archive.name, "length": str(archive.stat().st_size),
                  "type": "application/octet-stream", f"{{{namespace}}}edSignature": signature})
    feed = work / "appcast.xml"
    ET.ElementTree(rss).write(feed, encoding="utf-8", xml_declaration=True)
    feed.replace(folder / feed.name)
print(f"本机更新已就绪 {version} ({build})")
