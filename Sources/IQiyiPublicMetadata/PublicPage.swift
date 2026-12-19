import Foundation

/// The helper accepts only canonical public video pages from the bundled extractor.
enum PublicPage {
    static func accepts(_ url: URL) -> Bool {
        url.absoluteString.range(
            of: #"^https://www\.iqiyi\.com/v_[A-Za-z0-9]+\.html$"#,
            options: .regularExpression
        ) != nil
    }

    // Inspect public playback metadata only. No playlists or media URLs leave the web view.
    static let inspection = #"""
    (() => {
        const player = window.QiyiPlayerProphetData;
        const info = player?.videoInfo, data = player?.dashData?.data;
        const tracks = data?.program?.video;
        if (!info || !Array.isArray(tracks) ||
            info.effective == null || info.isLock == null || info.payMark == null) return {};
        if (info.effective !== true || info.isLock !== false || Number(info.payMark) !== 0 ||
            document.querySelector('video')?.mediaKeys || data.boss_ts?.data?.previewTime ||
            data.boss_ts?.data?.rtime) return {error: 'restricted'};

        const tvid = String(info.tvId);
        if (!/^\d{1,19}$/.test(tvid) || String(data.tvid) !== tvid || String(player.tvId) !== tvid ||
            typeof info.title !== 'string' || !info.title.trim()) return {};
        const full = tracks.filter(t => t && t.isPreview != null && Number(t.isPreview) === 0 &&
            Number.isFinite(Number(t.duration)) && Number(t.duration) > 0);
        const duration = full.reduce((longest, t) => Math.max(longest, Number(t.duration)), 0);
        for (const track of full) {
            const manifest = track.m3u8, seconds = Number(track.duration);
            const size = /^\d+x(\d+)$/i.exec(String(track.scrsz));
            if (!size || Number(size[1]) < 1 || Number(size[1]) > 16384 ||
                !/^[0-9a-f]{32}$/.test(track.vid) || Math.abs(seconds - duration) > 1 ||
                (Number(track.unencryptedDuration) > 0 && Number(track.unencryptedDuration) + 1 < seconds) ||
                typeof manifest !== 'string' || !manifest.trimStart().startsWith('#EXTM3U') ||
                !manifest.includes('#EXT-X-ENDLIST') ||
                /#EXT-X-(?:SESSION-)?KEY:|ContentProtection/i.test(manifest)) continue;
            const total = [...manifest.matchAll(/^#EXTINF:([0-9]+(?:\.[0-9]+)?)/gm)]
                .reduce((sum, match) => sum + Number(match[1]), 0);
            if (total > 0 && Math.abs(seconds - total) <= Math.max(2, seconds * 0.01)) {
                return {tvid, vid: track.vid, title: info.title, duration, height: Number(size[1])};
            }
        }
        return {};
    })()
    """#
}
