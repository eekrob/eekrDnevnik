import Foundation
import UIKit

@MainActor func makeStudyExport(title: String, lines: [String], pdf: Bool) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eekr-\(UUID().uuidString)." + (pdf ? "pdf" : "png"))
        let font = UIFont.systemFont(ofSize: 16)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.darkText, .paragraphStyle: paragraph]
        let page = CGRect(x: 0, y: 0, width: 680, height: 840)
        let textWidth = page.width - 72
        let entries = lines.flatMap { line -> [String] in
            var parts = [String](); var remaining = line[...]
            while !remaining.isEmpty { parts.append(String(remaining.prefix(700))); remaining = remaining.dropFirst(700) }
            return parts.isEmpty ? [""] : parts
        }.map { NSAttributedString(string: $0, attributes: attributes) }
        let heights = entries.map { ceil($0.boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                                                         options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height) + 9 }
        func drawHeader() {
            (("eekrDnevnik · " + title) as NSString).draw(at: CGPoint(x: 36, y: 26), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 22), .foregroundColor: UIColor.darkText])
        }
        do {
            if pdf {
                let renderer = UIGraphicsPDFRenderer(bounds: page)
                try renderer.writePDF(to: url) { context in
                    context.beginPage()
                    drawHeader()
                    var y: CGFloat = 76
                    for index in entries.indices {
                        let height = heights[index]
                        if y + height > page.height - 32 { context.beginPage(); drawHeader(); y = 76 }
                        entries[index].draw(in: CGRect(x: 36, y: y, width: textWidth, height: height))
                        y += height
                    }
                }
            } else {
                let height = max(160, 100 + heights.reduce(0, +))
                guard height < 14_000 else { return nil }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let renderer = UIGraphicsImageRenderer(size: CGSize(width: page.width, height: height), format: format)
                let bytes = renderer.pngData { context in
                    UIColor.white.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: page.width, height: height))
                    drawHeader()
                    var y: CGFloat = 76
                    for index in entries.indices {
                        entries[index].draw(in: CGRect(x: 36, y: y, width: textWidth, height: heights[index]))
                        y += heights[index]
                    }
                }
                try bytes.write(to: url, options: [.atomic, .completeFileProtection])
            }
            return url
        } catch { return nil }
    }
