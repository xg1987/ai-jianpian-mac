import Foundation

/// Read values only. Never extract paths, open links, evaluate formulas, or load macros.
enum ChannelWorkbook {
    static func read(_ file:URL) throws -> [ChannelRow] {
        let names = try part(file,arguments:["-Z1"],limit:256_000)
        let entries = Set(String(decoding:names,as:UTF8.self).split(separator:"\n").map(String.init))
        var strings = [String]()
        if entries.contains("xl/sharedStrings.xml") {
            let parser = Cells(strings:nil)
            try parser.read(part(file,arguments:["-p","xl/sharedStrings.xml"]))
            strings = parser.strings
        }
        var percentages = Set<Int>()
        if entries.contains("xl/styles.xml") {
            let styles = Cells(strings:nil)
            try styles.read(part(file,arguments:["-p","xl/styles.xml"]))
            percentages = styles.percentages
        }
        for index in 1...8 {
            let name = "xl/worksheets/sheet\(index).xml"
            guard entries.contains(name) else { continue }
            let parser = Cells(strings:strings)
            parser.percentages = percentages
            try parser.read(part(file,arguments:["-p",name]))
            let rows = ChannelRow.parseRows(parser.rows)
            if !rows.isEmpty { return rows }
        }
        return []
    }

    private static func part(_ file:URL,arguments:[String],limit:Int = 16_000_000) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/unzip")
        process.arguments = [arguments[0],file.path] + Array(arguments.dropFirst())
        process.environment = ["LC_ALL":"C"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        var data = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount:65536),!chunk.isEmpty {
            guard data.count+chunk.count <= limit else { throw CocoaError(.fileReadTooLarge) }
            data.append(chunk)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    private final class Cells:NSObject,XMLParserDelegate {
        let lookup:[String]?
        var strings = [String]()
        var rows = [[String]]()
        private var row = [String]()
        private var column = 0
        private var kind = ""
        private var buffer = ""
        private var collecting = false
        private var formula = false
        private var cellCount = 0
        var percentages = Set<Int>()
        private var percentFormats: Set<Int> = [9,10]
        private var inStyles = false
        private var styleIndex = 0
        private var percentage = false

        init(strings:[String]?) { lookup = strings }
        func read(_ data:Data) throws {
            guard let xml = String(data:data,encoding:.utf8),!xml.contains("<!DOCTYPE"),!xml.contains("<!ENTITY") else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let parser = XMLParser(data:data)
            parser.delegate = self
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            guard parser.parse() else { throw CocoaError(.fileReadCorruptFile) }
        }
        func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,qualifiedName:String?,attributes attrs:[String:String]) {
            switch name {
            case "numFmt":
                if let id = Int(attrs["numFmtId"] ?? ""), let code = attrs["formatCode"],
                   code.contains("%"), !code.contains("\\%"), !code.contains("\"%\"") {
                    percentFormats.insert(id)
                }
            case "cellXfs": inStyles = true
            case "xf" where inStyles:
                if let id = Int(attrs["numFmtId"] ?? ""), percentFormats.contains(id) {
                    percentages.insert(styleIndex)
                }
                styleIndex += 1
            case "row": row = []
            case "si": buffer = ""
            case "c":
                kind = attrs["t"] ?? ""
                percentage = percentages.contains(Int(attrs["s"] ?? "0") ?? 0)
                buffer = ""; formula = false
                column = 0
                for byte in (attrs["r"] ?? "").utf8.prefix(3) {
                    guard (65...90).contains(byte) else { break }
                    column = column*26+Int(byte)-64
                }
                column = column > 0 ? column-1 : row.count
            case "f": formula = true
            case "t","v": collecting = true
            default: break
            }
        }
        func parser(_ parser:XMLParser,foundCharacters text:String) {
            if collecting { buffer += text }
        }
        func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName:String?) {
            switch name {
            case "cellXfs": inStyles = false
            case "t","v": collecting = false
            case "si": strings.append(buffer)
            case "c":
                guard column < 256, !formula else { return }
                var field = buffer
                if kind == "s" {
                    guard let lookup,let index = Int(buffer),lookup.indices.contains(index) else { parser.abortParsing(); return }
                    field = lookup[index]
                } else if percentage, kind.isEmpty || kind == "n", let ratio = Double(buffer) {
                    // Excel stores 65% as 0.65 even under an explicit 完播率(%) header.
                    field = String(ratio * 100) + "%"
                }
                while row.count <= column { row.append("") }
                row[column] = field
            case "row":
                cellCount += row.count
                guard cellCount <= 500_000,rows.count < 50_000 else { parser.abortParsing(); return }
                rows.append(row)
            default: break
            }
        }
    }
}
