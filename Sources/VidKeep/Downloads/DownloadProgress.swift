import Foundation
import CoreFoundation

/// A single yt-dlp stream. Video and audio can each reach 100% before merging.
struct DownloadProgress {
    let fraction: Double?
    let text: String
    private(set) var finishedFile: String?

    enum Stream: String {
        case video = "当前视频流", audio = "当前音频流", combined = "当前音视频流", unknown = "当前媒体流"

        init(video: String?, audio: String?) {
            let v = video?.lowercased(), a = audio?.lowercased()
            func real(_ codec: String?) -> Bool { ![nil, "", "none", "unknown", "na", "null"].contains(codec) }
            if real(v) && real(a) { self = .combined }
            else if real(a) && v == "none" { self = .audio }
            else if real(v) && a == "none" { self = .video }
            else { self = .unknown }
        }
    }

    static func parse(_ line: String, fallback: Stream = .unknown) -> DownloadProgress? {
        let prefix = "DLPROG:"
        guard line.hasPrefix(prefix) else { return nil }
        // yt-dlp prefixes its progress object with the actual current stream's codecs.
        let columns = line.dropFirst(prefix.count).split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
        var stream = fallback
        if columns.count == 3 {
            let decoder = JSONDecoder()
            let actual = Stream(video: try? decoder.decode(String.self, from: Data(columns[0].utf8)),
                                audio: try? decoder.decode(String.self, from: Data(columns[1].utf8)))
            if actual != .unknown { stream = actual }
        }
        guard let json = columns.last,
              let fields = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let status = fields["status"] as? String,
              status == "downloading" || status == "finished" else { return nil }

        let finished = status == "finished"
        let downloaded = number(fields["downloaded_bytes"])
        let exactTotal = number(fields["total_bytes"]).flatMap { $0 > 0 ? $0 : nil }
        let total = exactTotal ?? number(fields["total_bytes_estimate"]).flatMap { $0 > 0 ? $0 : nil }
        let speed = number(fields["speed"])
        var fraction: Double?
        var parts = [stream == .unknown ? streamLabel(filename: fields["filename"] as? String) : stream.rawValue]
        if finished {
            fraction = 1
            parts[0] += " 100%"
        } else if let downloaded, let total {
            let ratio = min(1, downloaded / total)
            fraction = ratio
            let percentage = ratio == 1 ? 100 : min(99.9, ratio * 100)
            parts[0] += (exactTotal == nil ? " 约 " : " ") + decimal(percentage) + "%"
        } else if let downloaded {
            parts.append("已下载 " + byteCount(downloaded))
        } else {
            parts.append("进度待估算")
        }

        if let speed {
            parts.append(byteCount(speed) + "/s")
        } else if !finished {
            parts.append("速度待测")
        }
        if finished {
            parts.append("已完成")
        } else {
            var eta = number(fields["eta"])
            if eta == nil, let downloaded, let total, let speed, speed > 0, total > downloaded {
                eta = (total - downloaded) / speed
            }
            parts.append(eta.map(remainingTime) ?? "剩余时间待估算")
        }
        return DownloadProgress(fraction: fraction, text: parts.joined(separator: " · "),
                                finishedFile: finished ? fields["filename"] as? String : nil)
    }

    // aria2 writes its one-line transfer summary using CR when updating the console.
    private static let ariaSummary = try! NSRegularExpression(pattern:
        #"^\[#[0-9a-fA-F]{6,16}\s+([\d.]+)([KMGTPE]i?B|B)/([\d.]+)([KMGTPE]i?B|B)(?:\(([\d.]+)%\))?\s+CN:([0-9]{1,5})\s+DL:([\d.]+)([KMGTPE]i?B|B)(?:\s+ETA:([0-9dhms]+))?\]$"#)
    private static let ariaDuration = try! NSRegularExpression(pattern:
        #"^(?:([0-9]{1,9})d)?(?:([0-9]{1,9})h)?(?:([0-9]{1,9})m)?(?:([0-9]{1,9})s)?$"#)

    static func parseAria2(_ line: String, filename: String? = nil, stream: Stream = .unknown) -> DownloadProgress? {
        guard let frame = line.split(whereSeparator: \.isNewline).last else { return nil }
        var summary = frame.trimmingCharacters(in: .whitespaces)
        if summary.contains("\u{1b}") {
            summary = summary.replacingOccurrences(of: #"\x1b\[[0-9;]*m"#, with: "", options: .regularExpression)
        }
        guard let fields = captures(ariaSummary, summary),
              let done = ariaBytes(fields[1], fields[2]),
              let total = ariaBytes(fields[3], fields[4]),
              let connections = Int(fields[6]),
              let speed = ariaBytes(fields[7], fields[8]) else { return nil }

        let label = stream == .unknown ? (filename.map { streamLabel(filename: $0) } ?? "当前文件流") : stream.rawValue
        var parts = [label]
        var fraction: Double?
        if total > 0 {
            let printed = Double(fields[5]).flatMap { (0...100).contains($0) ? $0 : nil }
            let ratio = printed.map { $0 / 100 } ?? min(1, done / total)
            fraction = ratio
            parts[0] += " " + decimal(ratio == 1 ? 100 : min(99.9, ratio * 100)) + "%"
        } else {
            parts.append("已下载 " + byteCount(done))
        }
        parts.append("\(connections) 路连接")
        // Only the numeric rate and the validated unit can reach the UI.
        if let rate = Double(fields[7]) { parts.append(decimal(rate) + " " + fields[8] + "/s") }
        var eta: Double?
        if !fields[9].isEmpty, let times = captures(ariaDuration, fields[9]) {
            eta = zip(times.dropFirst(), [86_400.0, 3_600, 60, 1]).reduce(0) {
                $0 + (Double($1.0) ?? 0) * $1.1
            }
        }
        if eta == nil, speed > 0, total > done { eta = (total - done) / speed }
        parts.append(eta.map(remainingTime) ?? "剩余时间待估算")
        return DownloadProgress(fraction: fraction, text: parts.joined(separator: " · "))
    }

    private static func captures(_ pattern: NSRegularExpression, _ value: String) -> [String]? {
        let source = value as NSString
        guard let match = pattern.firstMatch(in: value, range: NSRange(location: 0, length: source.length)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : source.substring(with: range)
        }
    }

    private static func ariaBytes(_ quantity: String, _ unit: String) -> Double? {
        let prefix = unit.prefix(1)
        guard let amount = number(quantity), let power = ["B", "K", "M", "G", "T", "P", "E"].firstIndex(of: String(prefix)) else { return nil }
        let bytes = amount * pow(unit.contains("i") ? 1024.0 : 1000.0, Double(power))
        return bytes <= Double(Int64.max) ? bytes : nil
    }

    private static func number(_ field: Any?) -> Double? {
        let value: Double?
        if let n = field as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            value = n.doubleValue
        } else if let s = field as? String {
            value = Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
        } else { return nil }
        guard let value, value.isFinite, value >= 0, value <= Double(Int64.max) else { return nil }
        return value
    }

    private static func streamLabel(filename: String?) -> String {
        guard let filename else { return "当前媒体流" }
        var file = filename as NSString
        if file.pathExtension.lowercased() == "part" { file = file.deletingPathExtension as NSString }
        switch file.pathExtension.lowercased() {
        case "m4a", "aac", "mp3", "opus", "ogg", "oga", "wav", "flac", "weba": return "当前音频流"
        // MP4, MOV, WebM and TS containers can contain either or both kinds of
        // track. Use the format metadata above to distinguish those cases.
        case "h264", "hevc", "h265", "av1": return "当前视频流"
        default: return "当前媒体流"
        }
    }

    private static func decimal(_ value: Double) -> String {
        let formatted = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
        return formatted.hasSuffix(".0") ? String(formatted.dropLast(2)) : formatted
    }

    private static func byteCount(_ value: Double) -> String {
        var amount = value
        for unit in ["B", "KB", "MB", "GB", "TB", "PB", "EB"] {
            if amount < 1000 || unit == "EB" { return decimal(amount) + " " + unit }
            amount /= 1000
        }
        return decimal(value) + " B"
    }

    private static func remainingTime(_ seconds: Double) -> String {
        guard seconds < 365 * 86_400 else { return "预计剩余一年以上" }
        let s = Int(ceil(seconds))
        if s >= 86_400 { return "预计剩余 \(s / 86_400) 天 \(s % 86_400 / 3600) 小时" }
        if s >= 3600 { return "预计剩余 \(s / 3600) 小时 \(s % 3600 / 60) 分" }
        if s >= 60 { return "预计剩余 \(s / 60) 分 \(s % 60) 秒" }
        return s == 0 ? "即将完成" : "预计剩余 \(s) 秒"
    }
}
