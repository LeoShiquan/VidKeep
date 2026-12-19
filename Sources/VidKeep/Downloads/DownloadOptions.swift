import Foundation

enum DownloadConcurrency {
    static let limits = 1...5
    static let defaultLimit = 3
    static let defaultsKey = "MaxConcurrentDownloads"

    static func saved(in defaults: UserDefaults = .standard) -> Int {
        guard let value = defaults.object(forKey: defaultsKey) as? Int, limits.contains(value) else { return defaultLimit }
        return value
    }

    @discardableResult
    static func save(_ value: Int, in defaults: UserDefaults = .standard) -> Int {
        let limit = min(limits.upperBound, max(limits.lowerBound, value))
        defaults.set(limit, forKey: defaultsKey)
        return limit
    }
}

enum DownloadQuality: String, CaseIterable {
    case original, p1440, p1080, p720

    var title: String {
        switch self {
        case .original: return "原始最高画质"
        case .p1440: return "最高 1440p"
        case .p1080: return "最高 1080p"
        case .p720: return "最高 720p"
        }
    }
    var maxHeight: Int? {
        switch self { case .original: return nil; case .p1440: return 1440; case .p1080: return 1080; case .p720: return 720 }
    }
    var cacheKey: String { rawValue }
    var formatSelector: String {
        guard let height = maxHeight else { return "bv*+ba/b/bv" }
        return "bv*[height<=\(height)]+ba/b[height<=\(height)]/bv[height<=\(height)]"
    }
}

enum DownloadMediaKind: String, Codable, CaseIterable {
    case video, audio, subtitles
    var title: String {
        switch self { case .video: return "视频 MP4"; case .audio: return "仅音频"; case .subtitles: return "仅字幕 SRT" }
    }
}

enum DownloadAudioFormat: String, Codable, CaseIterable {
    case original, m4a, mp3
    var title: String {
        switch self { case .original: return "原始音轨（不重新压缩）"; case .m4a: return "M4A / AAC"; case .mp3: return "MP3" }
    }
}

struct DownloadClip: Codable, Hashable {
    let start: Double
    let end: Double
    let accurate: Bool
    var duration: Double { end - start }

    static func parseTime(_ text: String) throws -> Double {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.range(of: #"^\d+(?::\d{1,2}){0,2}(?:\.\d{1,3})?$"#, options: .regularExpression) != nil else {
            throw DownloadOptionError("时间请填写秒数、分:秒或时:分:秒，例如 90、01:30 或 00:01:30。")
        }
        let parts = input.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty, parts.dropFirst().allSatisfy({ $0 < 60 }),
              parts.count < 3 || parts[1].rounded(.down) == parts[1] else {
            throw DownloadOptionError("冒号后的分钟和秒必须小于 60。")
        }
        let seconds = parts.reduce(0) { $0 * 60 + $1 }
        guard seconds.isFinite, seconds >= 0, seconds <= 7 * 24 * 3600 else {
            throw DownloadOptionError("时间必须在 0 到 7 天之间。")
        }
        return seconds
    }

    static func formattedTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds <= 7 * 24 * 3600 else { return "--:--" }
        let whole = Int(seconds)
        let base = String(format: "%02d:%02d:%02d", whole / 3600, (whole / 60) % 60, whole % 60)
        let millis = Int((seconds - Double(whole)) * 1000 + 0.00001)
        return millis == 0 ? base : base + String(format: ".%03d", millis)
    }
}

struct DownloadOptionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct DownloadMediaOptions: Codable, Hashable {
    var kind: DownloadMediaKind = .video
    var audioFormat: DownloadAudioFormat = .original
    var subtitleLanguage: String = ""
    var includeAutomaticSubtitles: Bool = false
    var clip: DownloadClip? = nil
    static let standard = DownloadMediaOptions()

    func validate() throws {
        guard subtitleLanguage.utf8.count <= 128 else { throw DownloadOptionError("字幕语言太长，请最多填写 8 种语言。") }
        if !subtitleLanguage.isEmpty {
            let languages = subtitleLanguage.split(separator: ",", omittingEmptySubsequences: false)
            guard languages.count <= 8, languages.allSatisfy({
                $0.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]*(?:\.\*)?$"#, options: .regularExpression) != nil
            }) else { throw DownloadOptionError("字幕语言请用语言代码，例如 zh-Hans、en 或 zh.*,en.*，多种语言用英文逗号分隔。") }
        }
        if kind == .subtitles, subtitleLanguage.isEmpty { throw DownloadOptionError("仅下载字幕时，请选择字幕语言。") }
        if let clip {
            guard kind != .subtitles else { throw DownloadOptionError("仅字幕模式不支持片段设置，请取消片段或选择视频。") }
            guard clip.start.isFinite, clip.end.isFinite, clip.start >= 0,
                  clip.end > clip.start, clip.end <= 7 * 24 * 3600, clip.duration >= 0.1 else {
                throw DownloadOptionError("结束时间必须晚于开始时间，片段至少 0.1 秒，且结束时间不超过 7 天。")
            }
        }
    }

    /// Canonical task identity; irrelevant disabled controls cannot create duplicate cache keys.
    var normalized: DownloadMediaOptions {
        var value = self
        if kind != .audio { value.audioFormat = .original }
        if subtitleLanguage.isEmpty { value.includeAutomaticSubtitles = false }
        return value
    }

    var cacheKey: String {
        let value = normalized
        guard value != .standard else { return "" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(value)).map { "media-v1:" + String(decoding: $0, as: UTF8.self) } ?? "invalid"
    }

    var summary: String {
        var parts: [String]
        switch kind {
        case .video: parts = ["MP4"]
        case .audio:
            parts = [audioFormat == .original ? (clip?.accurate == true ? "音频 M4A" : "原始音轨") : "音频 " + audioFormat.rawValue.uppercased()]
        case .subtitles: parts = ["字幕 SRT"]
        }
        if !subtitleLanguage.isEmpty { parts.append((kind == .subtitles ? "" : "字幕 ") + subtitleLanguage) }
        if let clip { parts.append("\(DownloadClip.formattedTime(clip.start))–\(DownloadClip.formattedTime(clip.end))" + (clip.accurate ? " 精准" : " 关键帧附近")) }
        return parts.joined(separator: " · ")
    }
}
