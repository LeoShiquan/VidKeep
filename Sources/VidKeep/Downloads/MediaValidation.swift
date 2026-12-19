import Foundation

/// Invalid or incompatible source media should not be resumed from the same cached bytes.
struct MediaValidationFailure: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { self.errorDescription = description }
}

private struct MediaProbe: Decodable {
    struct Track: Decodable {
        let codec_type: String?
        let codec_name: String?
        let codec_tag_string: String?
        let width: Int?
        let height: Int?
        let channels: Int?
        let duration: String?
        let disposition: [String: Int]?
        var video: Bool {
            codec_type == "video" && (width ?? 0) > 0 && (height ?? 0) > 0 && disposition?["attached_pic"] != 1
        }
        var audio: Bool { codec_type == "audio" && (channels ?? 0) > 0 }
    }
    struct Container: Decodable {
        let format_name: String?
        let duration: String?
        let tags: [String: String]?
        var mp4: Bool {
            guard format_name?.split(separator: ",").contains("mp4") == true else { return false }
            let tag = tags?["major_brand"]?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            return tag.hasPrefix("iso") || ["mp41", "mp42", "avc1", "m4v", "msnv", "dash", "msdh", "msix", "cmfc", "cmfs", "f4v"].contains(tag)
        }
    }
    let format: Container
    let streams: [Track]
    var seconds: Double? {
        guard let seconds = format.duration.flatMap(Double.init), seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }
}

private let localInput = ["-protocol_whitelist", "file", "-format_whitelist",
                          "mov,matroska,webm,mpegts,mpeg,avi,flv,asf,ogg,h264,hevc,nut,rm,mp3,aac,flac,wav,ac3,eac3"]
private let strictDecode = ["-nostdin", "-hide_banner", "-v", "error", "-nostats", "-xerror", "-err_detect", "explode"]

extension DownloadEngine {
    private func inspectMedia(_ file: URL, using ffprobe: String, expectsAudio: Bool, audioOnly: Bool = false) throws -> MediaProbe {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard file.isFileURL, info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) > 0 else {
            throw MediaValidationFailure("文件为空或无效，无法保存。")
        }
        var output = Data()
        let args = ["-v", "error"] + localInput + ["-show_entries",
            "format=format_name,duration:format_tags=major_brand:stream=codec_type,codec_name,codec_tag_string,width,height,channels,duration:stream_disposition=attached_pic",
            "-of", "json", file.path]
        let code = try run(ffprobe, args) { if output.count < 500_000 { output.append(contentsOf: ($0 + "\n").utf8) } }
        guard code == 0, let probe = try? JSONDecoder().decode(MediaProbe.self, from: output),
              (audioOnly ? probe.streams.contains(where: \.audio) : probe.streams.contains(where: \.video)) else {
            throw MediaValidationFailure(audioOnly ? "没有可读取的音频轨道，文件可能已损坏。" : "没有可读取的视频轨道，文件可能已损坏。")
        }
        if audioOnly && probe.streams.contains(where: \.video) {
            throw MediaValidationFailure("音频文件仍包含视频轨道，未保存。")
        }
        if expectsAudio && !probe.streams.contains(where: \.audio) {
            throw MediaValidationFailure("文件缺少所选视频的音轨。")
        }
        return probe
    }

    func sourceAudioCodec(_ file: URL, ffprobe: String) throws -> String {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) > 0 else {
            throw MediaValidationFailure("音频来源为空或无效。")
        }
        var output = Data()
        let code = try run(ffprobe, ["-v", "error"] + localInput + ["-select_streams", "a:0", "-show_entries",
            "stream=codec_name", "-of", "json", file.path]) {
            if output.count < 100_000 { output.append(contentsOf: ($0 + "\n").utf8) }
        }
        let json = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any]
        guard code == 0, let tracks = json?["streams"] as? [[String: Any]],
              let codec = tracks.first?["codec_name"] as? String, !codec.isEmpty else {
            throw MediaValidationFailure("来源没有可读取的音轨，无法单独保存音频。")
        }
        return codec
    }

    func checkedAudio(_ file: URL, ffprobe: String, ffmpeg: String,
                      expectedDuration: Double?, update: (DownloadUpdate) -> Void) throws -> URL {
        let probe = try inspectMedia(file, using: ffprobe, expectsAudio: true, audioOnly: true)
        try decode(file, probe: probe, expected: expectedDuration, ffmpeg: ffmpeg, audioOnly: true, update: update)
        return file
    }

    func validateOriginalMedia(_ file: URL, ffprobe: String, ffmpeg: String, update: (DownloadUpdate) -> Void) throws {
        update(.waiting("正在检查网站提供的视频…"))
        let probe = try inspectMedia(file, using: ffprobe, expectsAudio: false)
        try decode(file, probe: probe, expected: nil, ffmpeg: ffmpeg, update: update)
    }

    func checkedMP4(_ source: URL, ffprobe: String, ffmpeg: String, expectsAudio: Bool,
                    expectedDuration: Double? = nil, update: (DownloadUpdate) -> Void = { _ in }) throws -> URL {
        update(.waiting("正在识别视频和音轨…"))
        var probe = try inspectMedia(source, using: ffprobe, expectsAudio: expectsAudio)
        var file = source
        // AVFoundation rejects some ordinary HEVC tracks labelled hev1. Use hvc1 for those tracks
        // and for untagged HEVC being muxed into MP4. Preserve specialized tags such as Dolby Vision.
        let hevcTracks = probe.streams.indices.filter { index in
            let track = probe.streams[index]
            guard track.video, track.codec_name == "hevc" else { return false }
            let tag = track.codec_tag_string ?? ""
            return tag == "hev1" || (!probe.format.mp4 && (tag.isEmpty || tag == "[0][0][0][0]"))
        }
        if !probe.format.mp4 || !hevcTracks.isEmpty {
            file = source.deletingLastPathComponent().appendingPathComponent("remux-" + UUID().uuidString + ".mp4")
            update(.waiting("正在无损封装为 MP4…"))
            do {
                var ioProblem: String?
                // Copy every original stream. Never fall back to a lossy encoder.
                let trackTags = hevcTracks.flatMap { ["-tag:\($0)", "hvc1"] }
                let args = strictDecode + localInput + ["-n", "-i", source.path, "-map", "0", "-c", "copy"]
                    + trackTags + ["-movflags", "+faststart", "-f", "mp4", file.path]
                let code = try run(ffmpeg, args) { line in
                    if let problem = Self.diskMessage(line) { ioProblem = problem }
                }
                if let ioProblem { throw DownloadFailure.message(ioProblem) }
                guard code == 0 else { throw MediaValidationFailure("这些原始轨道无法无损封装为 MP4。可选择其他画质或使用网站提供的文件。") }
                let wasAudible = probe.streams.contains(where: \.audio)
                probe = try inspectMedia(file, using: ffprobe, expectsAudio: wasAudible)
                guard probe.format.mp4 else { throw MediaValidationFailure("未能生成标准 MP4 容器。") }
                guard hevcTracks.allSatisfy({ probe.streams.indices.contains($0) && probe.streams[$0].codec_tag_string == "hvc1" }) else {
                    throw MediaValidationFailure("未能为 Mac 播放正确封装 HEVC 视频。")
                }
            } catch {
                try? FileManager.default.removeItem(at: file)
                throw error
            }
        }
        do {
            try decode(file, probe: probe, expected: expectedDuration, ffmpeg: ffmpeg, update: update)
        } catch {
            if file != source { try? FileManager.default.removeItem(at: file) }
            throw error
        }
        return file
    }

    private func decode(_ file: URL, probe: MediaProbe, expected: Double?, ffmpeg: String, audioOnly: Bool = false,
                        update: (DownloadUpdate) -> Void) throws {
        let length = expected ?? probe.seconds
        let tolerance = expected.map { max(1.0, min(5.0, $0 * 0.005)) }
        func checkDuration(_ actual: Double?) throws {
            if let actual, let target = expected, let tolerance, abs(target - actual) > tolerance {
                throw MediaValidationFailure("文件实际时长与来源不符，未保存。")
            }
        }
        try checkDuration(probe.seconds)
        // Container durations can reflect a longer audio track. Check the longest real video track too.
        let longestVideo = probe.streams.filter(\.video).compactMap { $0.duration.flatMap(Double.init) }.max()
        if let actual = longestVideo, let target = expected, let tolerance, actual + tolerance < target {
            throw MediaValidationFailure("视频轨道短于来源时长，未保存。")
        }

        update(.waiting(audioOnly ? "正在完整校验音频…" : "正在逐帧校验视频和音频…"))
        var lastPercent = -1
        var decodedSeconds: Double?
        var diagnostic = false
        var ioProblem: String?
        let maps = audioOnly ? ["-map", "0:a:0"] : ["-map", "0:V", "-map", "0:a?"]
        let args = strictDecode + ["-stats_period", "0.5", "-progress", "pipe:1"] + localInput
            + ["-i", file.path] + maps + ["-abort_on", "empty_output_stream",
               "-fps_mode", "passthrough", "-f", "null", "-"]
        let code = try run(ffmpeg, args) { line in
            guard !line.isEmpty else { return }
            if line.hasPrefix("out_time_us=") {
                guard let us = Double(line.dropFirst("out_time_us=".count)), us.isFinite, us >= 0 else { return }
                let seconds = us / 1_000_000
                decodedSeconds = max(decodedSeconds ?? 0, seconds)
                guard let length, length > 0 else { return }
                let percent = Int(min(99, seconds / length * 100))
                if lastPercent != percent {
                    lastPercent = percent
                    update(.progress(Double(percent) / 100, (audioOnly ? "正在校验音频" : "正在校验视频和音频") + " · \(percent)%"))
                }
            } else {
                // Only machine progress records (frame=, speed=, etc.) are expected on stdout;
                // ffmpeg emits its error diagnostics on the joined stderr at -v error.
                let key = line.prefix { $0 != "=" }
                let isRecord = key.count < line.count && !key.isEmpty && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
                if !isRecord { diagnostic = true }
                if let problem = Self.diskMessage(line) { ioProblem = problem }
            }
        }
        if let ioProblem { throw DownloadFailure.message(ioProblem) }
        guard code == 0, !diagnostic else { throw MediaValidationFailure("视频或音频无法完整解码，未保存文件。") }
        // ffmpeg time represents the output timeline, after its normal start-time adjustment.
        if let expected, let tolerance, let end = decodedSeconds, end + tolerance < expected {
            throw MediaValidationFailure("视频或音频提前结束，未保存文件。")
        }
        try checkCancellation()
        update(.progress(1, (audioOnly ? "音频校验完成" : "视频和音频校验完成") + " · 100%"))
    }
}
