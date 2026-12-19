import Foundation
import WebKit

enum YoukuPlayerInspection {
    enum Decision {
        case available(request: URLRequest, duration: Double, expectsAudio: Bool, title: String)
        case unavailable(String)
    }

    // This single document-start observer is shared by both player inspectors.
    static var protectedVideoObserver: WKUserScript { DouyinPlayerSave.protectedVideoObserver }

    static func videoID(_ page: URL?) -> String? {
        guard let page, page.scheme?.lowercased() == "https", page.host?.lowercased() == "v.youku.com",
              page.user == nil, page.password == nil, page.port == nil || page.port == 443 else { return nil }
        let parts = page.path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].isEmpty, parts[1] == "v_show",
              parts[2].hasPrefix("id_"), parts[2].hasSuffix(".html") else { return nil }
        let encoded = String(parts[2].dropFirst(3).dropLast(5))
        let id = String(encoded.prefix(while: { $0 != "=" }))
        guard (2...128).contains(id.utf8.count), ["", "=", "=="].contains(String(encoded.dropFirst(id.count))),
              id.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) }) else { return nil }
        return id
    }

    static func acceptsMediaURL(_ url: URL?) -> Bool {
        guard let url, url.user == nil, url.password == nil, let host = url.host?.lowercased(),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.port == nil || url.port == (scheme == "https" ? 443 : 80),
              !url.path.isEmpty, !url.path.hasSuffix("/"),
              ["youku.com", "ykimg.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) })
        else { return false }
        let ext = url.pathExtension.lowercased()
        return !["m3u8", "m3u", "mpd", "ts", "m4s", "key", "html", "htm", "mp3", "aac", "flv", "webm"].contains(ext)
    }

    static func decision(_ info: [String: Any], currentPage: URL?, expectedVideoID: String, responsePolicy: String?) -> Decision {
        guard let page = currentPage, let name = page.host?.lowercased(),
              page.scheme?.lowercased() == "https", page.user == nil, page.password == nil,
              page.port == nil || page.port == 443, name == "youku.com" || name.hasSuffix(".youku.com") else {
            return .unavailable("请返回原优酷视频页面。")
        }
        if info["state"] as? String == "verification" { return .unavailable("优酷要求真人验证。请在当前网页完成后再试。") }
        guard videoID(page) == expectedVideoID, let reported = info["page"] as? String,
              videoID(URL(string: reported)) == expectedVideoID else { return .unavailable("当前页面与最初选择的优酷视频不一致。") }
        switch info["state"] as? String {
        case "denied": return .unavailable("优酷主播放器已限制播放。请按当前网页提示处理后再试。")
        case "login": return .unavailable("优酷要求登录。请在此窗口登录并播放正片后再试。")
        case "preview": return .unavailable("优酷当前仅开放试看，无法保存完整视频。")
        case "paid": return .unavailable("优酷要求开通播放权限。请先在官网确认可以观看完整视频。")
        case "advert": return .unavailable("优酷正在播放广告。请等正片开始播放后再试。")
        case "protected": return .unavailable("此播放器使用受保护的视频流，无法保存为普通 MP4。")
        case "unknownProtection": return .unavailable("无法确认此播放器的保护状态，请重新打开视频网页。")
        case "metadata": return .unavailable("优酷页面没有提供正片总时长，无法核对成片。")
        case "mismatch": return .unavailable("播放器的视频编号或时长与当前节目不符，请等正片开始播放后再试。")
        case "ambiguous": return .unavailable("优酷主播放器内有多个可能的视频，暂时无法确认正片。")
        case "blob": return .unavailable("优酷正在播放网页分段视频（blob），没有可直接保存的视频文件。")
        case "manifest": return .unavailable("优酷提供的是分段播放列表，此网页没有提供可直接保存的视频文件。")
        case "ready": break
        default: return .unavailable("请在优酷主播放器中播放正片几秒，再点保存。")
        }
        guard let duration = info["duration"] as? Double, let expected = info["officialDuration"] as? Double,
              let played = info["playedSeconds"] as? Double, duration.isFinite, expected.isFinite, played.isFinite,
              duration > 0, expected > 0, played > 0, abs(duration - expected) <= min(1, max(0.25, expected * 0.005)) else {
            return .unavailable("尚未确认当前播放的视频与优酷标注的完整时长一致。")
        }
        guard info["protected"] as? Bool == false, let raw = info["src"] as? String, let media = URL(string: raw),
              acceptsMediaURL(media) else { return .unavailable("当前播放地址不在已确认的优酷视频文件来源中。") }
        var downloadURL = media
        if media.scheme?.lowercased() == "http" {
            guard media.host?.lowercased() == "pl-ali.youku.com",
                  var upgraded = URLComponents(url: media, resolvingAgainstBaseURL: false) else {
                return .unavailable("优酷提供了尚未验证安全下载连接的视频地址。")
            }
            upgraded.scheme = "https"
            upgraded.port = nil
            guard let secure = upgraded.url else { return .unavailable("无法建立视频的安全下载连接。") }
            downloadURL = secure
        }
        var request = URLRequest(url: downloadURL)
        request.mainDocumentURL = page
        let policies = ["no-referrer", "same-origin", "origin", "origin-when-cross-origin", "strict-origin", "strict-origin-when-cross-origin", "no-referrer-when-downgrade", "unsafe-url"]
        let policy = [info["policy"] as? String, responsePolicy].compactMap { $0 }
            .compactMap { line in line.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.last(where: policies.contains) }
            .first ?? "strict-origin-when-cross-origin"
        let sameOrigin = downloadURL.host?.lowercased() == name
        if policy != "no-referrer", sameOrigin || policy != "same-origin" {
            // Strip query and fragment from the referring page, including on same-origin transfers.
            let referer = (sameOrigin && !["origin", "strict-origin"].contains(policy)) ? "https://" + name + page.path : "https://" + name + "/"
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let title = (info["title"] as? String ?? "").components(separatedBy: forbidden)
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return .available(request: request, duration: expected, expectsAudio: info["audio"] as? Bool == true,
                          title: title.isEmpty ? "优酷-" + expectedVideoID : String(title.prefix(110)))
    }

    static let inspect = #"""
    (() => {
        const page = location.origin + location.pathname;
        const result = state => ({page, state});
        const visible = el => {
            const r = el.getBoundingClientRect();
            if (r.width < 2 || r.height < 2 || r.right < 0 || r.bottom < 0 || r.left >= innerWidth || r.top >= innerHeight) return false;
            for (let e = el; e; e = e.parentElement) {
                const s = getComputedStyle(e);
                if (s.display === 'none' || s.visibility === 'hidden' || Number(s.opacity) === 0) return false;
            }
            return true;
        };
        const challenge = /为确认您是真人|请按照页面提示完成验证|请完成下方验证|请拖动滑块完成验证/;
        const challengeFrame = [...document.querySelectorAll('iframe')].some(e => {
            if (!/captcha|punish|verifycenter/i.test(e.getAttribute('src') || '') || !visible(e)) return false;
            const r = e.getBoundingClientRect();
            return r.width > 120 && r.height > 72 && document.elementFromPoint(r.left+r.width/2, r.top+r.height/2) === e;
        });
        const root = document.querySelector('#ykPlayer');
        const overlays = [...document.querySelectorAll('[role="dialog"],[aria-modal="true"],.login-dialog,.login-modal,.verify-dialog,.captcha-box')].filter(e => {
            if (!visible(e)) return false;
            const box = e.getBoundingClientRect(), player = root?.getBoundingClientRect();
            const x = Math.max(2, Math.min(innerWidth-2, player ? player.left+player.width/2 : innerWidth/2));
            const y = Math.max(2, Math.min(innerHeight-2, player ? player.top+player.height/2 : innerHeight/2));
            return box.width >= 120 && box.height >= 65 && e.contains(document.elementFromPoint(x,y));
        });
        const overlayText = overlays.map(e => e.innerText || '').join(' ');
        if (/验证码|安全验证|访问验证|人机验证/.test(document.title) || challengeFrame ||
            challenge.test((root || document.body)?.innerText || '') || challenge.test(overlayText)) return result('verification');
        const expected = location.pathname.match(/^\/v_show\/id_([A-Za-z0-9]+)={0,2}\.html$/)?.[1];
        if (!expected || !root || !visible(root)) return result('missing');
        const words = ((root.innerText || '') + ' ' + overlayText).replace(/\s+/g, '');
        if (/-6004|由于安全原因.{0,12}限制播放|已限制播放|暂时限制播放|检测到异常访问|检测到访问异常/.test(words)) return result('denied');
        if (/扫码登录|验证码登录|密码登录/.test(overlayText)) return result('login');
        if (/由于安全原因，请登录后继续观看|请(?:先)?登录后(?:继续)?(?:观看|播放)|登录后(?:才可|方可|才能)(?:观看|播放)/.test(words)) return result('login');
        if (/试看(?:已)?结束|当前(?:仅|为|是)(?:可)?试看|正在试看|仅供试看|仅可试看|可试看前|试看剩余|正在试播/.test(words)) return result('preview');
        if (/请(?:购买|付费|开通会员)后(?:观看|播放)|本片仅限会员观看|请开通VIP观看/.test(words)) return result('paid');
        if (/广告(?:倒计时|剩余)|距离广告结束|广告将在\d+秒/.test(words)) return result('advert');
        const seconds = Number(document.querySelector('meta[property="og:video:duration" i]')?.content);
        if (!Number.isFinite(seconds) || seconds <= 0) return result('metadata');
        const candidates = [...root.querySelectorAll('video')].filter(v => visible(v) && v.readyState >= 2 &&
            v.videoWidth > 0 && v.videoHeight > 0 && Number.isFinite(v.duration) && v.duration > 0);
        if (!candidates.length) return result('missing');
        const allowedDelta = Math.min(1, Math.max(0.25, seconds * 0.005));
        const matches = candidates.filter(v => {
            const owner = v.closest('[data-video-id],[data-vid]');
            const ownerID = owner?.getAttribute('data-video-id') || owner?.getAttribute('data-vid');
            return !v.closest('.ad-player,.advertisement,[data-ad-id]') &&
                (!ownerID || ownerID.replace(/=+$/, '') === expected) && Math.abs(v.duration-seconds) <= allowedDelta;
        });
        if (!matches.length) return result('mismatch');
        if (matches.length !== 1) return result('ambiguous');
        const v = matches[0];
        if (v.mediaKeys || v.webkitKeys || globalThis.cunpianEncryptedVideos?.has(v)) return result('protected');
        if (!globalThis.cunpianEncryptedVideos) return result('unknownProtection');
        let played = 0;
        for (let i=0; i<v.played.length; ++i) played += v.played.end(i)-v.played.start(i);
        if (!Number.isFinite(played) || played<=0) return result('missing');
        const src = v.currentSrc;
        if (!src) return result('missing');
        if (src.startsWith('blob:')) return result('blob');
        let url;
        try { url = new URL(src); } catch { return result('missing'); }
        const declared = [...v.querySelectorAll('source')].find(s => s.src === src)?.type || '';
        if (/\.(?:m3u8?|mpd)(?:$|\/)/i.test(url.pathname) || /mpegurl|dash\+xml/i.test(declared)) return result('manifest');
        return {state:'ready', page, src, officialDuration:seconds, duration:v.duration, playedSeconds:played, protected:false,
                audio:(v.audioTracks?.length || 0)>0 || (v.webkitAudioDecodedByteCount || 0)>0,
                title:document.querySelector('meta[property="og:title" i]')?.content || document.title,
                policy:[...document.querySelectorAll('meta[name="referrer" i]')].at(-1)?.content || ''};
    })()
    """#
}
