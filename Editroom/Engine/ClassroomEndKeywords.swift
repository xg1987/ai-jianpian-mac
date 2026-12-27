import AVFoundation
import CoreImage
import CoreText

/// Export-only overlay for the 9:16 gold paper. Coordinates are in the approved
/// 1080 × 1920 frame, measured from its top left. Keep the two occurrences of 七杀.
struct ClassroomEndKeywords {
    let end: CMTime
    let step: CMTime
    let heading: CGRect?

    static func fits(_ size: CGSize) -> Bool {
        size.width > 0 && size.height > 0 && abs(size.width - size.height * 9 / 16) <= 1
    }

    func includes(_ time: CMTime) -> Bool {
        // Use the whole export's clock, never the end of an individual shot.
        time > .zero && time < end && time + step >= end
    }

    // Avoid a moved or enlarged heading. Scale the entire top block, so no
    // phrase gets cut. The name and disclaimer are already outside both masks.
    var headerArea: CGRect {
        let normal = Self.header
        guard let heading, heading.intersects(normal) else { return normal }
        let above = max(0, heading.minY - normal.minY)
        let below = max(0, 420 - heading.maxY)
        let height = min(normal.height, max(above, below))
        let y = above >= below ? normal.minY : heading.maxY
        let width = min(normal.width * height / normal.height, y > normal.minY ? 540 : normal.width)
        return CGRect(x: 574 - 574 * width / 1080, y: y, width: width, height: height)
    }

    // Legacy covers could also put their title on the lower band.
    var footerArea: CGRect {
        guard let heading, heading.intersects(Self.footer) else { return Self.footer }
        return CGRect(x: 250, y: 246, width: 648, height: 134)
    }

    func applying(to image: CIImage) -> CIImage {
        let size = image.extent.size
        let sx = size.width / 1080, sy = size.height / 1920
        var result = image
        let areas = headerArea.height < Self.header.height / 2
            ? [(Self.compact, Self.footer)]
            : [(Self.top, headerArea), (Self.bottom, footerArea)]
        for (mask, area) in areas {
            guard let mask, !area.isEmpty else { continue }
            let scale = sy * area.height / mask.extent.height
            let aspect = sx * area.width / mask.extent.width / scale
            let scaled = mask.applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scale, kCIInputAspectRatioKey: aspect
            ])
            let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
            let ink = scaled.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": zero, "inputGVector": zero, "inputBVector": zero,
                "inputAVector": CIVector(x: 0.05, y: 0, z: 0, w: 0)
            ])
            let move = CGAffineTransform(translationX: area.minX * sx, y: size.height - area.maxY * sy)
            result = ink.transformed(by: move).composited(over: result)
        }
        return result.cropped(to: image.extent)
    }

    private static let header = CGRect(x: 0, y: 66, width: 1080, height: 166)
    private static let footer = CGRect(x: 0, y: 1548, width: 1080, height: 224)
    private static let top = mask(in: header, lines: rows)
    private static let bottom = mask(in: footer, lines: rows)
    private static let compact = mask(in: footer, lines: compactRows, fontSize: 5)

    // A very large two-line heading may fill the entire top band. Reflow the
    // same terms into the lower ellipse, reserving the name and legal text.
    static let compactRows: [Row] = {
        let words = rows.flatMap { $0.text.split(separator: " ") }
        var lines = [Row]()
        var next = 0
        for y in stride(from: 1558, through: 1762, by: 6) {
            let dy = (abs(CGFloat(y) - 1707) + 3) / 160
            let half = 459 * sqrt(1 - dy * dy)
            let slots: [(CGFloat, CGFloat)] = y <= 1582
                ? [(519 - half, 519 + half)] : [(519 - half, 206), (873, 519 + half)]
            for (left, right) in slots {
                let first = next
                var width: CGFloat = 0
                while next < words.count {
                    let advance = CGFloat(words[next].count) * 5 + (first == next ? 0 : 2.25)
                    guard width + advance <= right - left else { break }
                    width += advance
                    next += 1
                }
                if next > first {
                    lines.append(((left + right - width) / 2, CGFloat(y), words[first..<next].joined(separator: " ")))
                }
            }
        }
        return lines
    }()

    // Rasterize only two narrow strips at 4×, once, off the UI thread. An
    // immutable monochrome mask can be shared across SDR/HDR exports and sizes.
    private static func mask(in band: CGRect, lines: [Row], fontSize: CGFloat = 10) -> CIImage? {
        let w = Int(band.width) * 4, h = Int(band.height) * 4
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let pixels = context.data else { return nil }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.setShouldSmoothFonts(false)
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, fontSize * 4, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]
        for row in lines where band.minY <= row.y && row.y < band.maxY {
            var x = row.x
            for word in row.text.split(separator: " ") {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(word), attributes: attributes))
                let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                let width = CGFloat(word.count) * fontSize
                context.textPosition = CGPoint(x: ((x + width / 2) * 4 - bounds.midX).rounded(),
                                               y: ((band.maxY - row.y) * 4 - bounds.midY).rounded())
                CTLineDraw(line, context)
                x += width + fontSize * 0.45
            }
        }
        context.flush()
        return CIImage(bitmapData: Data(bytes: pixels, count: w * h), bytesPerRow: w,
                       size: CGSize(width: w, height: h), format: .L8, colorSpace: nil)
    }

    // Left edge, vertical centre and the exact terms on each line.
    typealias Row = (x: CGFloat, y: CGFloat, text: String)
    static let rows: [Row] = [
        (455, 72, "女性智慧 代一宸 代一宸国学文化 一宸国学 传统文化"),
        (391.5, 83, "国学 婚姻 财富 创业 好运 择业 国学智慧 国学经典 国学文化 国学知识 国学教育"),
        (358.75, 94, "东方智慧 中华文化 中华传统文化 传统智慧 古人智慧 老祖宗的智慧 易经智慧 周易 易经 道德经"),
        (331.5, 105, "道家智慧 儒家智慧 阴阳五行 天干地支 易学文化 女性成长 女性觉醒 女性独立 女性力量 女性魅力 女性思维"),
        (284.25, 116, "女性修养 女性价值 女性创业 女性财富 女性能量 智慧女人 中年女性 成熟女性 女人的人生 女人的格局 女人的底气 女性自我提升"),
        (277, 127, "女性人生规划 活出自己 婚姻智慧 婚姻经营 婚姻关系 婚姻选择 婚姻幸福 婚姻危机 夫妻关系 夫妻相处 夫妻缘分 夫妻沟通 两性关系"),
        (255.75, 138, "男女关系 情感智慧 情感关系 亲密关系 择偶 择偶标准 姻缘 正缘 桃花运 爱情 感情 再婚 离婚 婚恋观 财富智慧 财富思维 财富认知 财富积累"),
        (225.75, 149, "财富管理 财运 正财 偏财 赚钱 赚钱思维 赚钱能力 商业智慧 商业思维 生意经 创业智慧 创业思维 创业机会 创业方向 事业发展 事业运 事业规划 职业选择"),
        (215.75, 160, "职业发展 行业选择 合伙创业 资源整合 企业经营 管理智慧 老板思维 贵人相助 人生智慧 人生选择 人生规划 人生方向 人生转折 人生机遇 命运 命理 运势 运气"),
        (198.5, 171, "好运气 好运来 时来运转 贵人 贵人运 人生命运 人生低谷 逆境翻盘 人生逆袭 改变自己 顺势而为 把握机会 趋吉避凶 福气 福报 福德 积德行善 天时地利人和 紫微斗数"),
        (180, 182, "紫微命盘 紫微星 十四主星 十二宫 命宫 身宫 夫妻宫 财帛宫 官禄宫 事业宫 子女宫 田宅宫 福德宫 迁移宫 父母宫 兄弟宫 疾厄宫 交友宫 紫微 天机 太阳 武曲 天同 廉贞 天府"),
        (175, 193, "太阴 贪狼 巨门 天相 天梁 七杀 破军 杀破狼 四化 化禄 化权 化科 化忌 大限 流年 流月 奇门遁甲 奇门智慧 奇门预测 奇门布局 奇门起局 阴盘奇门 阳盘奇门 时家奇门 奇门九宫"),
        (166.75, 204, "九宫八卦 八门 九星 八神 三奇六仪 阴遁 阳遁 值符 值使 奇门决策 奇门择时 奇门方位 奇门应用 生辰八字 八字命理 四柱八字 四柱命理 八字分析 八字格局 五行 五行相生 五行相克"),
        (150, 215, "金木水火土 阴阳平衡 十天干 十二地支 十二生肖 十神 日主 正官 七杀 正印 偏印 比肩 劫财 食神 伤官 正财偏财 大运 流年运势 喜用神 八字合婚 风水 风水学 家居风水 住宅风水 阳宅风水"),
        (151.25, 226, "办公室风水 商业风水 店铺风水 卧室风水 客厅风水 厨房风水 大门风水 床位摆放 房屋布局 家居布局 环境与人 居住环境 方位选择 九宫飞星 九运 九紫离火运 择日 择吉 搬家择日 开业择日"),
        (454.5, 1555, "家庭教育 家庭关系 家庭幸福"),
        (365.5, 1566, "家庭和睦 家庭财富 家庭经营 原生家庭 亲子关系 亲子教育 亲子沟通"),
        (311, 1577, "子女教育 子女成长 孩子成长 孩子的天赋 因材施教 父母智慧 父母与孩子 婆媳关系 家庭矛盾"),
        (151.25, 1621, "家风 家教"),
        (130.75, 1632, "家族传承 人性"),
        (112.25, 1643, "人性智慧 人性洞察"),
        (889.5, 1643, "识人术"),
        (105.25, 1654, "识人智慧 看人识人"),
        (891.5, 1654, "知人善用"),
        (99.75, 1665, "为人处世 处世智慧"),
        (874.75, 1665, "做人做事 人际关系"),
        (73.5, 1676, "人情世故 人脉关系 社交智慧"),
        (888.75, 1676, "沟通技巧 情商"),
        (80, 1687, "高情商 领导力 合作关系"),
        (882.25, 1687, "合作伙伴 朋友关系"),
        (70.75, 1698, "贵人与小人 格局 眼界 认知"),
        (884.25, 1698, "认知提升 底层逻辑"),
        (75.25, 1709, "思维方式 修心 修身 修行"),
        (884.75, 1709, "修心养性 内心强大"),
        (79, 1720, "内在力量 心态 心态调整"),
        (883.25, 1720, "情绪管理 情绪价值"),
        (71, 1731, "精神内耗 停止内耗 自我成长"),
        (881.25, 1731, "自我认知 自我觉醒"),
        (97.25, 1742, "提升自己 人生感悟"),
        (877.25, 1742, "人生哲理 人生道理"),
        (101.75, 1753, "人生境界 生活智慧"),
        (895, 1753, "智慧人生"),
        (117.75, 1764, "中年觉醒 中年危机 人生下半场 知命"),
        (795, 1764, "知行合一 厚德载物 上善若水"),
    ]
}
