import Foundation

let base = URL(string: CommandLine.arguments[1])!
let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let filter = Set(CommandLine.arguments.dropFirst(3))
let queue = DownloadQueue(maxConcurrentDownloads: 3)
let fm = FileManager.default
if ProcessInfo.processInfo.environment["VIDKEEP_VERIFY_BUNDLE"] == "1" {
    let bin = Bundle.main.resourceURL!.appendingPathComponent("bin").path
    precondition(MediaTools.directories == [bin])
    for name in ["yt-dlp", "ffmpeg", "ffprobe", "deno"] {
        precondition(MediaTools.path(name) == bin + "/" + name)
    }
    print("Tested tool paths are inside the app bundle.")
}
var cases: [UUID: String] = [:]
var sentStop = Set<UUID>()
var failures = 0
func expect(_ ok: Bool, _ message: String) {
    if !ok { print("FAIL", message); failures += 1 }
}
queue.onChange = {
    for job in queue.jobs where job.status == .running && job.message == "正在获取所选字幕…" {
        guard let name = cases[job.id], ["cancel", "pause"].contains(name),
              sentStop.insert(job.id).inserted else { continue }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if name == "cancel" { queue.cancel(job.id) } else { queue.pause(job.id) }
        }
    }
}
for name in ["missing", "http-error", "invalid", "good", "auto", "partial", "convert", "empty-clip",
             "clip", "only-missing", "only-good", "audio", "mp3", "disabled", "broken", "cancel", "pause"] {
    if !filter.isEmpty && !filter.contains(name) { continue }
    var options = DownloadMediaOptions()
    options.subtitleLanguage = name == "disabled" ? "" : (name == "partial" ? "en,fr" : "en.*")
    options.includeAutomaticSubtitles = name == "auto"
    if name.hasPrefix("only-") { options.kind = .subtitles }
    if name == "audio" { options.kind = .audio; options.audioFormat = .m4a }
    if name == "mp3" { options.kind = .audio; options.audioFormat = .mp3 }
    if name.hasSuffix("clip") { options.clip = DownloadClip(start: 1, end: 2, accurate: true) }
    let dir = folder.appendingPathComponent(name, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let ids = queue.enqueue(urls: [base.appendingPathComponent(name)], destination: dir, quality: .original, options: options)
    expect(ids.count == 1, name + " enqueue")
    if let id = ids.first { cases[id] = name }
}
func waitForQueue() {
    let deadline = Date().addingTimeInterval(100)
    while queue.hasActiveDownloads && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    expect(!queue.hasActiveDownloads, "timeout")
}
waitForQueue()
for job in queue.jobs {
    let name = cases[job.id]!
    let files = try fm.contentsOfDirectory(at: job.destination, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    let captions = files.filter { $0.pathExtension == "srt" }
    print(name, job.status, job.message, files.map(\.lastPathComponent).sorted())
    switch name {
    case "cancel", "pause", "only-missing", "broken":
        let status: DownloadQueue.Status = name == "cancel" ? .cancelled : (name == "pause" ? .paused : .failed)
        expect(job.status == status && job.output == nil && files.isEmpty, name + " stop or error")
        if name == "only-missing" { expect(job.message.contains("字幕"), name + " error explanation") }
    default:
        expect(job.status == .completed && job.progress == 1, name + " completed")
        let ext = ["only-good": "srt", "audio": "m4a", "mp3": "mp3"][name] ?? "mp4"
        expect(job.output?.pathExtension == ext && files.contains(where: { $0.resolvingSymlinksInPath().path == job.output?.resolvingSymlinksInPath().path }), name + " output")
        if ["good", "auto", "partial", "convert", "clip", "only-good"].contains(name) {
            expect(captions.count == 1 && captions[0].lastPathComponent.hasSuffix(".en.srt"), name + " saved SRT")
            expect(job.message.contains(name == "partial" ? "部分字幕" : "SRT"), name + " saved note")
            if let file = captions.first, name == "clip" {
                let text = try String(contentsOf: file, encoding: .utf8)
                expect(text.contains("00:00:00,000 --> 00:00:00,500"), "retimed SRT")
            }
        } else {
            expect(captions.isEmpty, name + " no stray SRT")
            expect(name == "disabled" ? job.message == "下载完成" : job.message.contains("未下载到所选字幕"), name + " notice")
        }
    }
}
if let paused = queue.jobs.first(where: { $0.status == .paused }) {
    queue.resume(paused.id)
    waitForQueue()
    let resumed = queue.jobs.first { $0.id == paused.id }!
    expect(resumed.status == .completed && resumed.message.contains("SRT"), "pause/resume")
    print("resume", resumed.status, resumed.message)
}
expect(!cases.isEmpty, "no test cases")
exit(failures == 0 ? 0 : 1)
