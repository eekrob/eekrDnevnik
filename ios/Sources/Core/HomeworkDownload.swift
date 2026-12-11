import Foundation

private let homeworkExtensions: Set<String> = [
    "jpg", "jpeg", "png", "gif", "webp", "heic", "bmp", "tiff", "svg", "mp3", "ogg", "mp4", "flv",
    "avi", "wmv", "mov", "mpg", "3gp", "mkv", "ogv", "txt", "rtf", "doc", "docx", "xls", "xlsx",
    "pdf", "ppt", "pptx", "odt", "odf", "odp", "ods", "odg", "zip", "rar", "tar", "gz", "bz2",
    "7z", "epub", "mobi", "fb2", "csv", "djvu", "json", "xml"
]

func homeworkExtension(_ value: String?) -> String? {
    guard let value else { return nil }
    let ext = value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "_. "))
    return homeworkExtensions.contains(ext) ? ext : nil
}

func homeworkDownloadName(_ attachment: Attachment, disposition: String?, mimeExtension: String?, responseURL: URL?) -> String {
    let utf8Pattern = #"(?i)(?:^|;)\s*filename\*\s*=\s*UTF-8'[^']*'([^;]+)"#
    let plainPattern = #"(?i)(?:^|;)\s*filename\s*=\s*(?:"([^"]+)"|([^;]+))"#
    func capture(_ pattern: String, _ groups: [Int]) -> String? {
        guard let disposition, let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: disposition, range: NSRange(disposition.startIndex..., in: disposition)) else { return nil }
        return groups.compactMap { Range(match.range(at: $0), in: disposition).map { String(disposition[$0]) } }.first
    }
    let header = capture(utf8Pattern, [1])?.trimmingCharacters(in: .whitespacesAndNewlines).removingPercentEncoding
        ?? capture(plainPattern, [1, 2])
    if let header, homeworkExtension((header as NSString).pathExtension) != nil { return header }
    let name = attachment.name
    if homeworkExtension((name as NSString).pathExtension) != nil { return name }
    let ext = homeworkExtension(attachment.fileType) ?? homeworkExtension(mimeExtension) ?? homeworkExtension(responseURL?.pathExtension)
    let filename = header?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? (header ?? name) : name
    return ext.map { filename + "." + $0 } ?? filename
}

func isHomeworkPayload(_ prefix: Data, attachment: Attachment, contentType: String?) -> Bool {
    guard !prefix.isEmpty, contentType?.lowercased() != "text/html",
          contentType?.lowercased() != "application/xhtml+xml" else { return false }
    let text = String(decoding: prefix, as: UTF8.self)
    let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
    let lower = trimmed.lowercased()
    if [ "<!doctype html", "<html", "<head", "<body" ].contains(where: { lower.hasPrefix($0) }) { return false }
    let name = attachment.name.trimmingCharacters(in: .whitespacesAndNewlines)
    let type = homeworkExtension(attachment.fileType) ?? homeworkExtension((name as NSString).pathExtension)
    return trimmed != name || type == "txt"
}
