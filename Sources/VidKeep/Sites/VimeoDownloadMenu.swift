import Foundation
import WebKit

/// One user-initiated save from the creator's official download menu.
final class VimeoDownloadMenu {
    let id = UUID()
    let original: URL
    let videoID: String
    private(set) var expectedDuration: Double?
    private(set) var qualityDescription = ""
    private var openedMenu = false
    private let deadline = Date().addingTimeInterval(18)

    init(original: URL, videoID: String) {
        self.original = original
        self.videoID = videoID
    }

    static func videoID(_ url: URL?) -> String? {
        guard let url, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return nil }
        let path = url.path.split(separator: "/")
        let candidate: Substring
        if ["vimeo.com", "www.vimeo.com"].contains(host), path.count == 1 { candidate = path[0] }
        else if host == "player.vimeo.com", path.count == 2, path[0] == "video",
                !(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "h" }) ?? false) { candidate = path[1] }
        else { return nil }
        guard (1...18).contains(candidate.count), candidate.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return String(candidate)
    }

    static func viewingURL(for original: URL) -> URL {
        guard original.host?.lowercased() == "player.vimeo.com", let id = videoID(original) else { return original }
        // Vimeo offers creator-enabled downloads only on the main video page, outside the embedded player.
        return URL(string: "https://vimeo.com/" + id) ?? original
    }

    static func acceptsMediaURL(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return host == "player.vimeo.com" || host == "vimeocdn.com" || host.hasSuffix(".vimeocdn.com")
            || host == "vod-progressive.akamaized.net"
    }

    enum Selection { case request(URLRequest), wait, failure(String) }

    func select(in web: WKWebView, completion: @escaping (Selection) -> Void) {
        guard Self.videoID(web.url) == videoID else {
            completion(.failure("网页已切换，请返回原 Vimeo 视频再下载。"))
            return
        }
        guard Date() < deadline else {
            completion(.failure("没有找到作者开放的下载版本。请查看网页中的下载按钮或访问提示。"))
            return
        }
        web.callAsyncJavaScript(Self.inspect, arguments: ["expectedID": videoID, "mayOpen": !openedMenu],
                                in: nil, in: .defaultClient) { [weak self, weak web] result in
            guard let self, let web, Self.videoID(web.url) == self.videoID,
                  case .success(let raw) = result, let data = raw as? [String: Any], let state = data["state"] as? String else {
                completion(.failure("未能读取 Vimeo 的公开下载菜单，请在原网页重试。"))
                return
            }
            switch state {
            case "opened": self.openedMenu = true; completion(.wait)
            case "waiting": completion(.wait)
            case "selected":
                guard let href = data["href"] as? String, let file = URL(string: href), Self.acceptsMediaURL(file),
                      file.host?.lowercased() == "player.vimeo.com", file.pathComponents.contains("download"),
                      let duration = data["duration"] as? Double, duration.isFinite, duration > 0,
                      let page = web.url else {
                    completion(.failure("Vimeo 没有提供可验证时长的完整视频文件。"))
                    return
                }
                self.expectedDuration = duration
                if data["isSource"] as? Bool == true { self.qualityDescription = "官网原始文件" }
                else if let quality = data["label"] as? Int, (1...20_000).contains(quality) {
                    self.qualityDescription = "官网 " + String(quality) + "p"
                } else if let width = data["width"] as? Int, let height = data["height"] as? Int,
                          (1...32_768).contains(width), (1...32_768).contains(height) {
                    self.qualityDescription = "官网 \(width)×\(height)"
                } else { completion(.failure("无法确认官网提供的最高画质，请在网页下载菜单中查看。")); return }
                var request = URLRequest(url: file)
                request.mainDocumentURL = page
                completion(.request(request))
            case "duration": completion(.failure("无法核实这条 Vimeo 视频的全长，请稍后重试。"))
            case "changed": completion(.failure("网页已切换，请返回原 Vimeo 视频再下载。"))
            default: completion(.failure("无法确认官网提供的最高画质，请在网页下载菜单中查看。"))
            }
        }
    }

    // Only the menu's public, visible choices and the documented public oEmbed duration are used.
    // The signed href lives in this WebKit request and is never written to disk or diagnostics.
    private static let inspect = #"""
    const matchesPage = () => ['vimeo.com','www.vimeo.com'].includes(location.hostname) &&
        location.protocol === 'https:' && location.pathname.replace(/\/$/, '') === '/' + expectedID;
    if (!matchesPage()) return {state:'changed'};
    function downloadURL(a) {
        const u = new URL(a.href);
        return u.protocol === 'https:' && !u.username && !u.password && !u.port &&
               u.hostname === 'player.vimeo.com' && u.pathname.split('/').includes('download');
    }
    const visible = e => e.getClientRects().length > 0 && getComputedStyle(e).visibility === 'visible';
    const dialog = [...document.querySelectorAll('[role="dialog"]')].filter(visible).find(d =>
        /下载视频|download video/i.test(d.getAttribute('aria-label') || '') ||
        [...d.querySelectorAll('a[href]')].some(downloadURL));
    if (!dialog) {
        const button = document.querySelector('button[aria-label="Download button"]');
        if (!mayOpen || !button || button.disabled || !visible(button)) return {state:'waiting'};
        button.click();
        return {state:'opened'};
    }
    const entries = [];
    for (const a of dialog.querySelectorAll('a[href]')) {
        if (!downloadURL(a) || !visible(a)) continue;
        const text = a.parentElement.innerText;
        const dim = text.match(/(\d{2,5})\s*[×x]\s*(\d{2,5})/i);
        const isSource = /^(source|original|原始(?:文件)?|源文件)$/im.test(text);
        if (!dim && !isSource) return {state:'unknown'};
        const label = Number(text.match(/\b(\d{2,4})p\b/i)?.[1] || 0);
        entries.push({a, width:Number(dim?.[1] || 0), height:Number(dim?.[2] || 0), label, isSource});
    }
    if (!entries.length) return {state:'waiting'};
    entries.sort((x,y) => Number(y.isSource)-Number(x.isSource) || y.width*y.height-x.width*x.height);
    const [best,next] = entries;
    if (next && best.isSource === next.isSource && best.width*best.height === next.width*next.height) return {state:'unknown'};
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 8000);
    try {
        const endpoint = new URL('/api/oembed.json', location.origin);
        endpoint.searchParams.set('url', 'https://vimeo.com/' + expectedID);
        const info = await fetch(endpoint, {credentials:'omit',cache:'no-store',redirect:'error',signal:controller.signal});
        if (!info.ok) return {state:'duration'};
        const metadata = await info.json();
        if (String(metadata.video_id) !== expectedID || !Number.isFinite(metadata.duration) || metadata.duration <= 0) return {state:'duration'};
        if (!matchesPage() || !dialog.contains(best.a) || !visible(best.a) || !downloadURL(best.a)) return {state:'changed'};
        return {state:'selected', href:best.a.href, width:best.width, height:best.height,
                label:best.label, isSource:best.isSource, duration:metadata.duration};
    } catch { return {state:'duration'}; }
    finally { clearTimeout(timeout); }
    """#
}
