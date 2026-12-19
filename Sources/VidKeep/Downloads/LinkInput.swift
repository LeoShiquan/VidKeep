import Foundation

/// Extract links from copied sharing text without rewriting their path or signed parameters.
enum LinkInput {
    struct Analysis {
        let links: [URL]
        let duplicateCount: Int
        var summary: String {
            "识别到 \(links.count) 个链接" + (duplicateCount > 0 ? " · 已去重 \(duplicateCount) 个" : "")
        }
    }

    private struct InputError: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func validate(_ text: String) -> URL? {
        guard !text.isEmpty, text.utf8.count <= 32_768,
              !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              !text.contains("\\"), !text.contains("\""), !text.contains("<"), !text.contains(">"),
              text.range(of: #"%(?![0-9A-Fa-f]{2})"#, options: .regularExpression) == nil,
              let url = URL(string: text),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, !host.contains(".."),
              url.user == nil, url.password == nil,
              url.port.map({ (1...65_535).contains($0) }) ?? true else { return nil }
        return url
    }

    static func parse(_ text: String) throws -> [URL] { try analyze(text).links }

    static func analyze(_ text: String) throws -> Analysis {
        guard text.utf8.count <= 1_048_576 else {
            throw InputError("分享内容太长，请最多粘贴 1 MB 的文本。")
        }
        var links: [URL] = []
        var seen = Set<URL>()
        var duplicates = 0
        for (n, line) in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines).enumerated() {
            // Chinese lists often have no spaces. Do not split arbitrary commas,
            // percent-encoded values or a nested URL in a redirect parameter.
            let separated = line.replacingOccurrences(
                of: #"(?i)[，；、](?=https?://)"#, with: " ", options: .regularExpression
            )
            for word in separated.split(whereSeparator: { $0.isWhitespace }) {
                guard let candidate = try candidate(from: String(word), line: n + 1) else { continue }
                guard let url = validate(candidate) else {
                    throw InputError("第 \(n + 1) 行有不完整或无效的链接。请保留完整的 http:// 或 https:// 地址。")
                }
                if seen.insert(url).inserted { links.append(url) } else { duplicates += 1 }
                guard links.count <= 500 else { throw InputError("一次最多添加 500 个链接，请分批添加。") }
            }
        }
        guard !links.isEmpty else { throw InputError("没有识别到视频链接。请粘贴完整的 http:// 或 https:// 地址，也可以直接粘贴分享文案。") }
        return Analysis(links: links, duplicateCount: duplicates)
    }

    private static func candidate(from word: String, line: Int) throws -> String? {
        let wrappers: [Character: Character] = ["(": ")", "[": "]", "{": "}", "<": ">", "\"": "\"", "'": "'", "（": "）", "【": "】", "《": "》", "“": "”", "‘": "’", "「": "」", "『": "』"]
        var token = word
        // An explicit surrounding pair belongs to the sharing text. Parentheses inside
        // the URL, and all query punctuation without such a pair, stay untouched.
        var closers: [Character] = []
        while let first = token.first, let closer = wrappers[first] {
            closers.append(closer)
            token.removeFirst()
        }
        for closer in closers.reversed() where token.last == closer { token.removeLast() }

        // Common sharing labels such as “链接：https://…” or “URL:https://…”. Do not
        // extract an inner URL from a script/data/file URL or an existing outer URL.
        if let start = token.range(of: #"https?://"#, options: [.regularExpression, .caseInsensitive]), start.lowerBound != token.startIndex {
            let prefix = String(token[..<start.lowerBound])
            let forbiddenPrefix = prefix.range(of: #"(?i)(?:javascript|data|file|vbscript):|[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) != nil
            guard !forbiddenPrefix else { throw InputError("第 \(line) 行包含不支持的地址。只接受不带账号密码的 http:// 或 https:// 链接。") }
            let sharingLabel = prefix.unicodeScalars.contains { $0.value > 127 }
                || ["url:", "link:"].contains(prefix.lowercased())
            if sharingLabel && (prefix.last == ":" || prefix.last == "：") { token = String(token[start.lowerBound...]) }
            else { throw InputError("第 \(line) 行的链接前有无法识别的内容，请用空格将文案和网址隔开。") }
        }
        let lower = token.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            // Full-width punctuation is sharing text only when it follows the path.
            // Never trim anything from a query or fragment: those may be signed.
            if !token.contains("?") && !token.contains("#") {
                while let last = token.last, "，。；！？、".contains(last) { token.removeLast() }
            }
            return token
        }
        if token.range(of: #"(?i)^(?:https?:|javascript:|data:|file:|vbscript:|www\.|[A-Za-z][A-Za-z0-9+.-]*://)"#, options: .regularExpression) != nil {
            throw InputError("第 \(line) 行包含不支持或不完整的地址。请使用完整的 http:// 或 https:// 链接。")
        }
        return nil
    }
}
