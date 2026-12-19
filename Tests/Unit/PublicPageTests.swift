import Foundation
import JavaScriptCore
import Testing
@testable import IQiyiPublicMetadata

@Test func canonicalPublicPage() throws {
    #expect(PublicPage.accepts(URL(string: "https://www.iqiyi.com/v_123abc.html")!))
    for address in ["https://example.org/v_123.html", "http://www.iqiyi.com/v_123.html",
                    "https://www.iqiyi.com/v_123.html?next=other", "https://www.iqiyi.com/"] {
        #expect(!PublicPage.accepts(URL(string: address)!))
    }
}

/// Run the same page inspection as WebKit on a synthetic, offline player.
private func inspect(_ change: String = "") throws -> [String: Any] {
    let context = try #require(JSContext())
    context.evaluateScript(#"""
    const track = {duration: 3, isPreview: 0, scrsz: '1280x720', vid: '0123456789abcdef0123456789abcdef',
                   m3u8: '#EXTM3U\n#EXTINF:3,\nclip.ts\n#EXT-X-ENDLIST'};
    const info = {title: 'Example', effective: true, isLock: false, payMark: 0, tvId: 123};
    const data = {tvid: '123', program: {video: [track]}};
    const window = {QiyiPlayerProphetData: {videoInfo: info, tvId: 123, dashData: {data}}};
    const document = {querySelector: () => null};
    """#)
    context.evaluateScript(change)
    let result = context.evaluateScript(PublicPage.inspection)
    #expect(context.exception == nil)
    return try #require(result?.toDictionary() as? [String: Any])
}

@Test func publicMetadata() throws {
    let metadata = try inspect()
    #expect(metadata["tvid"] as? String == "123")
    #expect(metadata["height"] as? Int == 720)
    #expect(metadata["duration"] as? Int == 3)
    #expect(Set(metadata.keys) == ["tvid", "vid", "height", "duration", "title"])
}

@Test(arguments: ["info.isLock = true", "info.payMark = 1", "info.effective = false",
                  "document.querySelector = () => ({mediaKeys: {}})", "data.boss_ts = {data: {previewTime: 3}}"])
func restrictedMetadata(_ change: String) throws {
    let result = try inspect(change)
    #expect(result["error"] as? String == "restricted")
}

@Test(arguments: ["track.isPreview = 1", "track.duration = 60", "data.tvid = '456'",
                  "track.m3u8 += '#EXT-X-KEY:METHOD=AES-128'", "track.m3u8 = '#EXTM3U'"])
func incompleteMetadata(_ change: String) throws {
    let result = try inspect(change)
    #expect(result.isEmpty)
}
