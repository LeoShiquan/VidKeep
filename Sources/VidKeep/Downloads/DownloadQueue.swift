import Foundation

/// Workers deliver updates and completion on the main queue, as DownloadEngine does.
protocol DownloadQueueWorker: AnyObject {
    func start(url: URL, destination: URL, sessionCookies: [HTTPCookie], quality: DownloadQuality,
               resume: Bool, onUpdate: @escaping (DownloadUpdate) -> Void,
               completion: @escaping (Result<URL, Error>) -> Void)
    func start(url: URL, destination: URL, sessionCookies: [HTTPCookie], quality: DownloadQuality,
               options: DownloadMediaOptions, resume: Bool, onUpdate: @escaping (DownloadUpdate) -> Void,
               completion: @escaping (Result<DownloadReceipt, Error>) -> Void)
    func pause()
    func cancel()
}

extension DownloadQueueWorker {
    func start(url: URL, destination: URL, sessionCookies: [HTTPCookie], quality: DownloadQuality,
               options: DownloadMediaOptions, resume: Bool, onUpdate: @escaping (DownloadUpdate) -> Void,
               completion: @escaping (Result<DownloadReceipt, Error>) -> Void) {
        guard options == .standard else {
            completion(.failure(DownloadFailure.message("此下载器尚未接入所选下载方式。")))
            return
        }
        start(url: url, destination: destination, sessionCookies: sessionCookies, quality: quality,
              resume: resume, onUpdate: onUpdate) { result in
            completion(result.map { DownloadReceipt(file: $0, subtitles: .notRequested) })
        }
    }
}

extension DownloadEngine: DownloadQueueWorker {}

/// Main-thread queue; WebsiteSessions supplies current cookies and owns their persistence.
final class DownloadQueue {
    enum Status {
        case queued, running, pausing, paused, cancelling, cancelled, failed, needsLogin, finalizing, completed
    }

    struct Job: Identifiable {
        let id: UUID
        let url: URL
        let destination: URL
        let quality: DownloadQuality
        let options: DownloadMediaOptions
        fileprivate(set) var title: String
        fileprivate(set) var status: Status
        fileprivate(set) var message: String
        fileprivate(set) var progress: Double?
        fileprivate(set) var output: URL?
        fileprivate(set) var thumbnailURL: URL?
        fileprivate(set) var fromWeb = false
        fileprivate(set) var subtitleNotice: String?
        fileprivate(set) var attemptID = UUID()
    }

    private(set) var jobs: [Job] = []
    private(set) var isPaused = false
    private var sessionRestorePending = false
    var onChange: (() -> Void)?
    var onPersistenceError: ((String) -> Void)?
    private(set) var persistenceIssue: String?
    private(set) var restoredTaskCount = 0
    private var archive: DownloadQueueArchiving?
    private var archiveWritable = false
    private var lastArchivedEntries: [DownloadQueueArchive.Entry]?
    private var sessions: [DownloadPlatform: [HTTPCookie]] = [:]
    // Retained for the existing YouTube integration and regression harnesses.
    var youtubeCookies: [HTTPCookie] {
        get { cookies(for: .youtube) }
        set { setSession(newValue, for: .youtube) }
    }
    var connectedPlatforms: Set<DownloadPlatform> {
        Set(sessions.keys.filter { !cookies(for: $0).isEmpty })
    }
    func cookies(for platform: DownloadPlatform) -> [HTTPCookie] {
        PlatformSession.filtered(sessions[platform] ?? [], for: platform)
    }
    func setSession(_ cookies: [HTTPCookie], for platform: DownloadPlatform) {
        sessions[platform] = PlatformSession.filtered(cookies, for: platform)
    }
    func clearSession(for platform: DownloadPlatform) { sessions.removeValue(forKey: platform) }
    func clearSessions() { sessions.removeAll() }
    /// Startup restoration is independent of the user's pause/resume choice.
    func setSessionRestorePending(_ pending: Bool) {
        guard pending != sessionRestorePending else { return }
        sessionRestorePending = pending
        advance()
    }
    var activeJobs: [Job] { jobs.filter { running[$0.id] != nil } }
    var active: Job? { jobs.first { running[$0.id] != nil } }
    var hasActiveDownloads: Bool { !running.isEmpty }
    var hasUnfinished: Bool { jobs.contains { $0.status != .completed && $0.status != .cancelled } }
    var canResume: Bool { isPaused || jobs.contains { $0.status == .paused } }

    /// Lowering the limit lets existing attempts finish; only new starts are limited.
    var maxConcurrentDownloads: Int {
        get { concurrencyLimit }
        set {
            let value = min(DownloadConcurrency.limits.upperBound, max(DownloadConcurrency.limits.lowerBound, newValue))
            guard value != concurrencyLimit else { return }
            concurrencyLimit = value
            advance()
        }
    }

    private struct RunningAttempt {
        let id: UUID
        let worker: DownloadQueueWorker
    }
    private let workerFactory: () -> DownloadQueueWorker
    private let discard: (URL, URL, DownloadQuality, DownloadMediaOptions) throws -> Void
    private var concurrencyLimit: Int
    private var running: [UUID: RunningAttempt] = [:]
    private var removing: Set<UUID> = []
    private var resumeAfterPause: Set<UUID> = []
    private var pauseCompletions: [() -> Void] = []
    private var advancing = false
    private var advanceRequested = false

    init(maxConcurrentDownloads: Int = DownloadConcurrency.defaultLimit,
         workerFactory: @escaping () -> DownloadQueueWorker = { DownloadEngine() },
         discard: @escaping (URL, URL, DownloadQuality) throws -> Void = DownloadTaskStore.discard,
         discardWithOptions: @escaping (URL, URL, DownloadQuality, DownloadMediaOptions) throws -> Void = {
             try DownloadTaskStore.discard(url: $0, destination: $1, quality: $2, options: $3)
         }) {
        self.concurrencyLimit = min(DownloadConcurrency.limits.upperBound, max(DownloadConcurrency.limits.lowerBound, maxConcurrentDownloads))
        self.workerFactory = workerFactory
        self.discard = { url, folder, quality, options in
            if options == .standard { try discard(url, folder, quality) }
            else { try discardWithOptions(url, folder, quality, options) }
        }
    }

    /// A single injected worker is serial by definition; retained for existing integrations.
    convenience init(worker: DownloadQueueWorker,
                     discard: @escaping (URL, URL, DownloadQuality) throws -> Void = DownloadTaskStore.discard) {
        self.init(maxConcurrentDownloads: 1, workerFactory: { worker }, discard: discard)
    }

    /// Opt in once during startup, before accepting new tasks. Default/test queues never touch disk.
    /// Session restoration can proceed independently; all recovered work waits for explicit resume.
    @discardableResult
    func restoreTasks(from archive: DownloadQueueArchiving) -> Int {
        guard self.archive == nil, jobs.isEmpty, running.isEmpty else {
            reportPersistenceIssue("请在添加下载前恢复任务记录；已有任务未改动。")
            return 0
        }
        self.archive = archive
        do {
            let entries = try archive.load()
            jobs = entries.compactMap { entry in
                guard let quality = DownloadQuality(rawValue: entry.quality) else { return nil }
                let status: Status
                let message: String
                switch entry.state {
                case .paused: status = .paused; message = "已恢复，点继续下载"
                case .failed: status = .failed; message = "上次下载失败，点重试继续"
                case .needsLogin: status = .needsLogin; message = "网站要求登录"
                }
                let folder = URL(fileURLWithPath: entry.destination.standardizedFileURL.path, isDirectory: true)
                return Job(id: entry.id, url: entry.url, destination: folder,
                           quality: quality, options: entry.options, title: entry.title,
                           status: status, message: message)
            }
            archiveWritable = true
            lastArchivedEntries = entries
            restoredTaskCount = jobs.count
            if !jobs.isEmpty { isPaused = true }
            persistenceIssue = nil
        } catch {
            archiveWritable = false
            reportPersistenceIssue(error.localizedDescription)
        }
        onChange?()
        return restoredTaskCount
    }

    /// Retry a failed write without altering the queue. An unreadable archive must first be
    /// repaired outside this queue; it is never replaced with an empty/new task list silently.
    func retrySavingTasks() {
        guard archiveWritable else { return }
        lastArchivedEntries = nil
        saveTasksIfNeeded()
        onChange?()
    }

    private func saveTasksIfNeeded() {
        guard archiveWritable, let archive else { return }
        let entries: [DownloadQueueArchive.Entry] = jobs.compactMap { job in
            guard !removing.contains(job.id) else { return nil }
            let state: DownloadQueueArchive.SavedState
            switch job.status {
            case .completed, .cancelled, .cancelling: return nil
            case .failed: state = .failed
            case .needsLogin: state = .needsLogin
            default: state = .paused
            }
            let title = String(String.UnicodeScalarView(job.title.unicodeScalars.prefix(1_024)))
            return DownloadQueueArchive.Entry(id: job.id, url: job.url, destination: job.destination,
                quality: job.quality.rawValue, options: job.options, title: title, state: state)
        }
        guard entries != lastArchivedEntries else { return }
        do {
            try archive.save(entries)
            lastArchivedEntries = entries
            persistenceIssue = nil
        } catch { reportPersistenceIssue(error.localizedDescription) }
    }

    private func reportPersistenceIssue(_ message: String) {
        guard persistenceIssue != message else { return }
        persistenceIssue = message
        onPersistenceError?(message)
    }

    @discardableResult
    func enqueue(urls: [URL], destination: URL, quality: DownloadQuality, options: DownloadMediaOptions = .standard) -> [UUID] {
        guard destination.isFileURL else { return [] }
        do { try options.validate() } catch { return [] }
        let options = options.normalized
        let folder = URL(fileURLWithPath: destination.standardizedFileURL.path, isDirectory: true)
        var added: [UUID] = []
        for url in urls {
            guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false, url.user == nil, url.password == nil,
                  !jobs.contains(where: { matches($0, url: url, destination: folder, quality: quality, options: options) }) else { continue }
            let id = UUID()
            jobs.append(Job(id: id, url: url, destination: folder, quality: quality, options: options, title: Self.initialTitle(url),
                            status: isPaused ? .paused : .queued, message: isPaused ? "已暂停" : "等待下载"))
            added.append(id)
        }
        if !added.isEmpty { advance() }
        return added
    }

    private func matches(_ job: Job, url: URL, destination: URL, quality: DownloadQuality, options: DownloadMediaOptions) -> Bool {
        job.status != .completed && job.status != .cancelled && job.url == url &&
            job.destination == destination && job.quality == quality && job.options == options
    }

    private static func initialTitle(_ url: URL) -> String {
        let host = url.host ?? ""
        if YouTubeSession.accepts(url) {
            let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
                ?? url.lastPathComponent
            if id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil { return "YouTube · " + id }
            return "YouTube"
        }
        if ["mp4", "mov", "webm", "mkv", "m4v", "avi"].contains(url.pathExtension.lowercased()) {
            let name = url.deletingPathExtension().lastPathComponent
            if !name.isEmpty, name.count <= 90, name.rangeOfCharacter(from: .controlCharacters) == nil { return name }
        }
        return host
    }

    func pause(_ id: UUID) {
        guard let i = index(id) else { return }
        switch jobs[i].status {
        case .queued:
            setState(i, .paused, "已暂停")
        case .running:
            setState(i, .pausing, "正在暂停…")
            running[id]?.worker.pause()
        default: return
        }
        advance()
    }

    func resume(_ id: UUID) {
        if pauseCompletions.isEmpty, let i = index(id), jobs[i].status == .pausing {
            isPaused = false
            resumeAfterPause.insert(id)
            advance()
            return
        }
        requeue(id, from: [.paused, .needsLogin])
    }
    func retry(_ id: UUID) { requeue(id, from: [.failed, .cancelled, .needsLogin, .paused]) }

    private func requeue(_ id: UUID, from states: [Status]) {
        guard pauseCompletions.isEmpty, let i = index(id), states.contains(jobs[i].status) else { return }
        let job = jobs[i]
        guard !jobs.contains(where: { $0.id != id && matches($0, url: job.url, destination: job.destination, quality: job.quality, options: job.options) }) else { return }
        isPaused = false
        setState(i, .queued, "等待下载")
        advance()
    }

    func cancel(_ id: UUID) { stop(id, remove: false) }
    func remove(_ id: UUID) { stop(id, remove: true) }

    private func stop(_ id: UUID, remove: Bool) {
        guard let i = index(id) else { return }
        if jobs[i].status == .finalizing {
            if remove { removing.insert(id); advance() }
            return
        }
        if jobs[i].status == .completed || jobs[i].status == .cancelled {
            if remove { jobs.remove(at: i); advance() }
            return
        }
        if remove { removing.insert(id) }
        guard jobs[i].status != .cancelling else { return }
        resumeAfterPause.remove(id)
        setState(i, .cancelling, "正在清理暂存文件…")
        if let attempt = running[id] { attempt.worker.cancel() }
        else { discardCache(for: jobs[i]) }
        advance()
    }

    func clearCompleted() {
        jobs.removeAll { $0.status == .completed }
        advance()
    }

    /// The browser publishes and validates its file before reporting completion.
    /// A task restarted or cancelled in the meantime must keep its newer state.
    func completeFromBrowser(_ id: UUID, attemptID: UUID, file: URL) {
        guard let i = index(id), jobs[i].attemptID == attemptID, running[id] == nil, [.failed, .needsLogin, .paused].contains(jobs[i].status),
              jobs[i].options == .standard,
              file.isFileURL, file.pathExtension.lowercased() == "mp4",
              file.deletingLastPathComponent().standardizedFileURL == jobs[i].destination.standardizedFileURL,
              (try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({ $0.isRegularFile == true && $0.isSymbolicLink != true }) == true else { return }
        let source = jobs[i], discard = self.discard
        // Keep this source key occupied until its old cache has been cleared. Otherwise a
        // new attempt could pause and have its fresh partial bytes deleted by this callback.
        setState(i, .finalizing, "正在完成网页下载并清理旧暂存…")
        advance()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let cleanup = Result { try discard(source.url, source.destination, source.quality, source.options) }
            DispatchQueue.main.async { [weak self] in
                guard let self, let i = self.index(id), self.jobs[i].attemptID == attemptID,
                      self.running[id] == nil, self.jobs[i].status == .finalizing else { return }
                let message: String
                switch cleanup {
                case .success: message = "网页下载完成"
                case .failure: message = "网页下载完成，旧暂存未能清理"
                }
                if self.removing.remove(id) != nil { self.jobs.remove(at: i) }
                else {
                    self.setState(i, .completed, message)
                    self.jobs[i].title = file.deletingPathExtension().lastPathComponent
                    self.jobs[i].output = file
                    self.jobs[i].progress = 1
                    self.jobs[i].fromWeb = true
                }
                self.advance()
            }
        }
    }

    /// May be called while a prior pause/cancel is settling. Completion waits for cache writes and deletion.
    func pauseAll(completion: (() -> Void)? = nil) {
        if let completion { pauseCompletions.append(completion) }
        isPaused = true
        resumeAfterPause.removeAll()
        for i in jobs.indices where jobs[i].status == .queued { setState(i, .paused, "已暂停") }
        for id in activeJobs.map(\.id) {
            guard let i = index(id), jobs[i].status == .running else { continue }
            setState(i, .pausing, "正在暂停…")
            running[id]?.worker.pause()
        }
        advance()
    }

    func resumeAll() {
        guard pauseCompletions.isEmpty else { return }
        isPaused = false
        resumeAfterPause.formUnion(activeJobs.filter { $0.status == .pausing }.map(\.id))
        for i in jobs.indices where jobs[i].status == .paused { setState(i, .queued, "等待下载") }
        advance()
    }

    func resumeAfterLogin() {
        guard YouTubeSession.hasSignIn(youtubeCookies) else { return }
        resumeAfterLogin(for: .youtube)
    }

    func resumeAfterLogin(for platform: DownloadPlatform) {
        guard !cookies(for: platform).isEmpty else { return }
        for i in jobs.indices where jobs[i].status == .needsLogin && DownloadPlatform.forURL(jobs[i].url) == platform {
            setState(i, isPaused ? .paused : .queued, isPaused ? "已暂停" : "等待下载")
        }
        advance()
    }

    private func index(_ id: UUID) -> Int? { jobs.firstIndex { $0.id == id } }

    private func setState(_ i: Int, _ status: Status, _ message: String) {
        jobs[i].status = status
        jobs[i].message = message
        jobs[i].progress = nil
    }

    private func advance() {
        // A worker may finish synchronously, or an observer may enqueue more work.
        // Coalesce these callbacks instead of recursively starting another attempt.
        guard !advancing else { advanceRequested = true; return }
        advancing = true
        defer { advancing = false }
        repeat {
            advanceRequested = false
            // Save task inputs before launching workers; process loss cannot erase a newly queued task.
            saveTasksIfNeeded()
            while !isPaused, !sessionRestorePending, running.count < concurrencyLimit,
                  let i = jobs.firstIndex(where: { $0.status == .queued }) {
                start(i)
            }
            onChange?()
            if running.isEmpty, !jobs.contains(where: { [.cancelling, .finalizing].contains($0.status) }), !pauseCompletions.isEmpty {
                let ready = pauseCompletions
                pauseCompletions.removeAll()
                ready.forEach { $0() }
            }
        } while advanceRequested
    }

    private func start(_ i: Int) {
        let job = jobs[i]
        let attempt = UUID()
        let worker = workerFactory()
        jobs[i].attemptID = attempt
        running[job.id] = RunningAttempt(id: attempt, worker: worker)
        setState(i, .running, "正在读取视频信息…")
        let cookies = DownloadPlatform.forURL(job.url).map { self.cookies(for: $0) } ?? []
        worker.start(url: job.url, destination: job.destination, sessionCookies: cookies,
                     quality: job.quality, options: job.options, resume: true, onUpdate: { [weak self] value in
            guard let self, self.running[job.id]?.id == attempt, let i = self.index(job.id),
                  self.jobs[i].status == .running else { return }
            switch value {
            case .metadata(let title, let thumbnail):
                if !title.isEmpty { self.jobs[i].title = title }
                self.jobs[i].thumbnailURL = thumbnail
                self.saveTasksIfNeeded()
            case .status(let message), .waiting(let message):
                self.setState(i, .running, message)
            case .progress(let fraction, let message):
                self.jobs[i].message = message
                self.jobs[i].progress = fraction.isFinite ? min(1, max(0, fraction)) : nil
            }
            self.onChange?()
        }, completion: { [weak self] result in
            guard let self, self.running[job.id]?.id == attempt else { return }
            self.finished(job.id, attempt: attempt, result)
        })
    }

    private func finished(_ id: UUID, attempt: UUID, _ result: Result<DownloadReceipt, Error>) {
        guard running[id]?.id == attempt else { return }
        running.removeValue(forKey: id)
        let resume = resumeAfterPause.remove(id) != nil
        guard let i = index(id) else { advance(); return }
        switch result {
        case .success(let receipt):
            // Publication can win a race with pause/cancel. The published file belongs to the user.
            if removing.remove(id) != nil { jobs.remove(at: i) }
            else {
                let output = receipt.file
                jobs[i].subtitleNotice = receipt.subtitles.notice
                let message: String
                if let notice = receipt.subtitles.notice { message = "下载完成 · " + notice }
                else if jobs[i].options.kind == .subtitles { message = "字幕已保存为 SRT" }
                else if receipt.subtitles == .saved { message = "下载完成 · 字幕已另存为 SRT" }
                else { message = "下载完成" }
                setState(i, .completed, message)
                jobs[i].title = output.deletingPathExtension().lastPathComponent
                jobs[i].output = output
                jobs[i].progress = 1
            }
        case .failure(let problem):
            if case DownloadFailure.cancelled = problem {
                // The worker releases and removes its cache before reporting cancellation.
                if removing.remove(id) != nil { jobs.remove(at: i) }
                else { setState(i, .cancelled, "已取消") }
            } else if jobs[i].status == .cancelling {
                // This also covers a cancel racing a preflight error or a completed pause.
                discardCache(for: jobs[i])
            } else {
                switch problem {
                case DownloadFailure.paused: setState(i, resume ? .queued : .paused, resume ? "等待下载" : "已暂停")
                case DownloadFailure.requiresLogin: setState(i, .needsLogin, "网站要求登录")
                default: setState(i, .failed, problem.localizedDescription)
                }
            }
        }
        advance()
    }

    private func discardCache(for job: Job) {
        let discard = self.discard
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { try discard(job.url, job.destination, job.quality, job.options) }
            DispatchQueue.main.async { [weak self] in
                guard let self, let i = self.index(job.id) else { return }
                let remove = self.removing.remove(job.id) != nil
                switch result {
                case .success:
                    if remove { self.jobs.remove(at: i) }
                    else { self.setState(i, .cancelled, "已取消") }
                case .failure(let problem): self.setState(i, .failed, problem.localizedDescription)
                }
                self.advance()
            }
        }
    }
}
