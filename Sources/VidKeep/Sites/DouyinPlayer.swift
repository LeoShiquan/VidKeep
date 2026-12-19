import Foundation
import WebKit

/// A single public player save. Media URLs are kept in the WebKit request and never persisted.
final class DouyinPlayerSave {
    let original: URL
    let videoID: String
    let id = UUID()
    var expectedDuration: Double?
    var expectsAudio = false
    init(original: URL, videoID: String) { self.original = original; self.videoID = videoID }
    var filename: String { "抖音-" + videoID + ".mp4" }

    static func videoID(_ url: URL?) -> String? {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, ["www.douyin.com", "douyin.com"].contains(url.host?.lowercased() ?? "") else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2, parts[0] == "video", (6...24).contains(parts[1].count),
              parts[1].utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        let id = String(parts[1])
        let modals = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "modal_id" } ?? []
        guard modals.allSatisfy({ $0.value == id }) else { return nil }
        return id
    }

    static func isShortLink(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == "v.douyin.com" && (url.port == nil || url.port == 443)
            && url.user == nil && url.password == nil && !url.path.split(separator: "/").isEmpty
    }

    static func acceptsMediaURL(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              let host = url.host?.lowercased() else { return false }
        return host == "douyinvod.com" || host.hasSuffix(".douyinvod.com")
    }

    private static let policies = ["no-referrer", "same-origin", "origin", "origin-when-cross-origin", "strict-origin",
                                   "strict-origin-when-cross-origin", "no-referrer-when-downgrade", "unsafe-url"]

    func request(from result: [String: Any], currentPage: URL?, responsePolicy: String?) -> URLRequest? {
        guard Self.videoID(currentPage) == videoID, let page = currentPage,
              let reported = result["page"] as? String, let jsPage = URL(string: reported), Self.videoID(jsPage) == videoID,
              let raw = result["src"] as? String, let media = URL(string: raw), Self.acceptsMediaURL(media),
              let duration = result["duration"] as? Double, duration.isFinite, duration > 0 else { return nil }
        var request = URLRequest(url: media)
        request.mainDocumentURL = page
        // On a cross-origin HTTPS transfer, only these two policies permit the full referring page.
        let declared = [result["policy"] as? String, responsePolicy].compactMap { $0 }
        let policy = declared.compactMap { value in
            value.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.last(where: Self.policies.contains)
        }.first ?? "strict-origin-when-cross-origin"
        if policy != "no-referrer" && policy != "same-origin", var components = URLComponents(url: page, resolvingAgainstBaseURL: false) {
            components.fragment = nil
            if !["unsafe-url","no-referrer-when-downgrade"].contains(policy) { components.path = "/"; components.query = nil }
            request.setValue(components.url?.absoluteString, forHTTPHeaderField: "Referer")
        }
        expectedDuration = duration
        expectsAudio = (result["audio"] as? Bool) == true
        return request
    }

    // A client-world WeakSet avoids reading site scripts and binds EME observations to their actual media element.
    static let protectedVideoObserver = WKUserScript(source: """
        globalThis.cunpianEncryptedVideos = new WeakSet();
        document.addEventListener('encrypted', event => globalThis.cunpianEncryptedVideos.add(event.target), true);
        document.addEventListener('webkitneedkey', event => globalThis.cunpianEncryptedVideos.add(event.target), true);
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)

    static let inspect = #"""
    (() => {
        const match = location.pathname.match(/^\/video\/(\d+)\/?$/);
        if (!match) return {};
        const players = Array.from(document.querySelectorAll('video')).map(v => {
            const r = v.getBoundingClientRect();
            const w = Math.max(0, Math.min(innerWidth, r.right) - Math.max(0, r.left));
            const h = Math.max(0, Math.min(innerHeight, r.bottom) - Math.max(0, r.top));
            const container = v.closest('[data-e2e-vid], [data-aweme-id]');
            const id = container?.getAttribute('data-e2e-vid') || container?.getAttribute('data-aweme-id');
            return {v, area:w*h, eligible:w>=100 && h>=72 && (!id || !/^\d+$/.test(id) || id===match[1])};
        }).filter(x => x.eligible && x.v.readyState >= 2 && x.v.videoWidth > 0 && x.v.videoHeight > 0
             && x.v.played.length > 0 && Number.isFinite(x.v.duration) && x.v.duration > 0).sort((a,b)=>b.area-a.area);
        if (!players.length || (players[1] && players[1].area >= players[0].area*0.8)) return {};
        const v=players[0].v;
        if (v.mediaKeys || v.webkitKeys || !globalThis.cunpianEncryptedVideos || globalThis.cunpianEncryptedVideos.has(v)) return {};
        if (!v.currentSrc.startsWith('https://')) return {};
        return {page:location.href, src:v.currentSrc, duration:v.duration, audio:(v.audioTracks?.length||0)>0 || (v.webkitAudioDecodedByteCount||0)>0,
                policy:[...document.querySelectorAll('meta[name="referrer" i]')].at(-1)?.content || ''};
    })()
    """#
}
