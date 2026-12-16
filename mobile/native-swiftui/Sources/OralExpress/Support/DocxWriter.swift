//  DocxWriter.swift
//  零依赖 .docx 生成器：把句子写成一个最小可用的 Word 文档。
//  .docx 本质是 ZIP（store 不压缩），内部包含 [Content_Types].xml / _rels/.rels / word/document.xml。

import Foundation

enum DocxWriter {

    /// 生成 .docx 数据
    static func build(title: String, lines: [(zh: String, en: String)], footer: String?) -> Data {
        let document = documentXML(title: title, lines: lines, footer: footer)
        let files: [(name: String, data: Data)] = [
            ("[Content_Types].xml", Data(contentTypesXML.utf8)),
            ("_rels/.rels", Data(relationshipsXML.utf8)),
            ("word/document.xml", Data(document.utf8))
        ]
        return zipStore(files)
    }

    // MARK: - 文档内容

    private static func documentXML(title: String, lines: [(zh: String, en: String)], footer: String?) -> String {
        var body = ""
        body.append(paragraph(title, bold: true, size: 32))
        for (index, line) in lines.enumerated() {
            body.append(paragraph("\(index + 1). \(line.zh)", bold: false, size: 24))
            body.append(paragraph(line.en, bold: false, size: 22, color: "666666"))
        }
        if let footer, !footer.isEmpty {
            body.append(paragraph(footer, bold: false, size: 20, color: "999999"))
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>\(body)<w:sectPr/></w:body></w:document>
        """
    }

    private static func paragraph(_ text: String, bold: Bool, size: Int, color: String? = nil) -> String {
        let runProps = """
        <w:rPr>\(bold ? "<w:b/>" : "")<w:sz w:val="\(size)"/><w:szCs w:val="\(size)"/>\(color.map { "<w:color w:val=\"\($0)\"/>" } ?? "")</w:rPr>
        """
        return "<w:p><w:r>\(runProps)<w:t xml:space=\"preserve\">\(escapeXML(text))</w:t></w:r></w:p>"
    }

    private static func escapeXML(_ text: String) -> String {
        var out = text
        out = out.replacingOccurrences(of: "&", with: "&amp;")
        out = out.replacingOccurrences(of: "<", with: "&lt;")
        out = out.replacingOccurrences(of: ">", with: "&gt;")
        out = out.replacingOccurrences(of: "\"", with: "&quot;")
        out = out.replacingOccurrences(of: "'", with: "&apos;")
        return out
    }

    private static let contentTypesXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>
    """

    private static let relationshipsXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>
    """

    // MARK: - 最小 ZIP（store，不压缩）

    private static func zipStore(_ files: [(name: String, data: Data)]) -> Data {
        var output = Data()
        var central = Data()

        for file in files {
            let nameBytes = Array(file.name.utf8)
            let crc = crc32(file.data)
            let size = UInt32(file.data.count)
            let offset = UInt32(output.count)

            // 本地文件头
            output.append(contentsOf: [0x50, 0x4b, 0x03, 0x04])      // PK\003\004
            output.append(uint16: 20)                                 // version needed
            output.append(uint16: 0x0800)                             // flag: UTF-8
            output.append(uint16: 0)                                  // method: store
            output.append(uint16: 0)                                  // time
            output.append(uint16: 0x21)                               // date (1980-01-01)
            output.append(uint32: crc)
            output.append(uint32: size)
            output.append(uint32: size)
            output.append(uint16: UInt16(nameBytes.count))
            output.append(uint16: 0)
            output.append(contentsOf: nameBytes)
            output.append(file.data)

            // 中央目录项
            central.append(contentsOf: [0x50, 0x4b, 0x01, 0x02])
            central.append(uint16: 20)                                // version made by
            central.append(uint16: 20)                                // version needed
            central.append(uint16: 0x0800)
            central.append(uint16: 0)
            central.append(uint16: 0)
            central.append(uint16: 0x21)
            central.append(uint32: crc)
            central.append(uint32: size)
            central.append(uint32: size)
            central.append(uint16: UInt16(nameBytes.count))
            central.append(uint16: 0)
            central.append(uint16: 0)
            central.append(uint16: 0)
            central.append(uint16: 0)
            central.append(uint32: 0)
            central.append(uint32: offset)
            central.append(contentsOf: nameBytes)
        }

        let centralOffset = UInt32(output.count)
        output.append(central)
        // 中央目录结束记录
        output.append(contentsOf: [0x50, 0x4b, 0x05, 0x06])
        output.append(uint16: 0)
        output.append(uint16: 0)
        output.append(uint16: UInt16(files.count))
        output.append(uint16: UInt16(files.count))
        output.append(uint32: UInt32(central.count))
        output.append(uint32: centralOffset)
        output.append(uint16: 0)
        return output
    }

    private static let crcTable: [UInt32] = {
        (0..<256).map { index -> UInt32 in
            var value = UInt32(index)
            for _ in 0..<8 {
                value = (value & 1) != 0 ? (0xEDB88320 ^ (value >> 1)) : (value >> 1)
            }
            return value
        }
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

private extension Data {
    mutating func append(uint16 value: UInt16) {
        append(contentsOf: [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)])
    }

    mutating func append(uint32 value: UInt32) {
        append(contentsOf: [UInt8(value & 0xFF),
                            UInt8((value >> 8) & 0xFF),
                            UInt8((value >> 16) & 0xFF),
                            UInt8((value >> 24) & 0xFF)])
    }
}
