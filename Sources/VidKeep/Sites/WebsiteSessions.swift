import Foundation
import WebKit

/// Main-thread owner of per-platform WebKit profiles and explicitly accepted sessions.
/// Only opaque profile identifiers and approval/revocation metadata enter UserDefaults.
final class WebsiteSessions: NSObject, WKHTTPCookieStoreObserver {
    static let shared = WebsiteSessions()

    private final class Profile {
        let store: WKWebsiteDataStore
        var generation = UUID()
        var readSequence = 0
        var observing = false
        var pendingWrites = 0
        var writesDrained: (() -> Void)?
        init(store: WKWebsiteDataStore) { self.store = store }
    }

    private enum Keys {
        static let identifiers = "WebsiteSessionProfileIdentifiersV1"
        static let accepted = "WebsiteSessionApprovedPlatformsV1"
        static let revoked = "WebsiteSessionRevokedPlatformsV1"
    }

    private let defaults: UserDefaults
    private let vault: SessionCookieVault
    private var identifiers: [String: String]
    private var remembered: Set<DownloadPlatform>
    private var revoked: Set<DownloadPlatform>
    private var profiles: [DownloadPlatform: Profile] = [:]
    private var restored = false
    private var restoring = false
    private var restoreCompletions: [() -> Void] = []
    private var clearCompletions: [DownloadPlatform: [() -> Void]] = [:]
    private var reportedSaveFailures: Set<DownloadPlatform> = []

    private(set) var persistenceIssues: [DownloadPlatform: String] = [:]
    private(set) var connectedPlatforms: Set<DownloadPlatform> = []
    private(set) var clearingPlatforms: Set<DownloadPlatform> = []
    var onChange: ((DownloadPlatform, [HTTPCookie]) -> Void)?
    var onError: ((String) -> Void)?

    init(defaults: UserDefaults = .standard, vault: SessionCookieVault = KeychainSessionCookieVault()) {
        self.defaults = defaults
        self.vault = vault
        identifiers = defaults.object(forKey: Keys.identifiers) as? [String: String] ?? [:]
        remembered = Set((defaults.object(forKey: Keys.accepted) as? [String] ?? []).compactMap(DownloadPlatform.init(rawValue:)))
        revoked = Set((defaults.object(forKey: Keys.revoked) as? [String] ?? []).compactMap(DownloadPlatform.init(rawValue:)))
        super.init()
    }

    func store(for platform: DownloadPlatform) -> WKWebsiteDataStore {
        profile(for: platform).store
    }

    func approvedStore(for platform: DownloadPlatform) -> WKWebsiteDataStore? {
        guard connectedPlatforms.contains(platform), !clearingPlatforms.contains(platform) else { return nil }
        return profiles[platform]?.store
    }

    func isApproved(_ store: WKWebsiteDataStore, for platform: DownloadPlatform) -> Bool {
        approvedStore(for: platform) === store
    }

    @discardableResult
    func connect(_ cookies: [HTTPCookie], for platform: DownloadPlatform, store: WKWebsiteDataStore) -> Bool {
        guard !clearingPlatforms.contains(platform), let profile = profiles[platform], profile.store === store else { return false }
        let filtered = PlatformSession.filtered(cookies, for: platform)
        guard !filtered.isEmpty else { return false }
        profile.generation = UUID()
        profile.readSequence += 1
        connectedPlatforms.insert(platform)
        remembered.insert(platform)
        observe(profile)
        save(filtered, for: platform, fromUserAction: true)
        onChange?(platform, filtered)
        return true
    }

    /// Restore only profiles explicitly accepted by the user, never every visited website.
    func restore(completion: @escaping () -> Void) {
        if restored { completion(); return }
        restoreCompletions.append(completion)
        guard !restoring else { return }
        restoring = true
        // A vault permission failure revokes only its stale checkpoint. An accepted native
        // WebKit profile can still be valid; explicit clear removes it from remembered.
        let candidates = remembered.subtracting(clearingPlatforms)
        guard !candidates.isEmpty else { finishRestore(); return }
        var remaining = candidates.count
        for platform in candidates {
            restore(platform) { [weak self] in
                remaining -= 1
                if remaining == 0 { self?.finishRestore() }
            }
        }
    }

    func clear(_ platform: DownloadPlatform, completion: @escaping () -> Void) {
        clearCompletions[platform, default: []].append(completion)
        guard !clearingPlatforms.contains(platform) else { return }
        clearingPlatforms.insert(platform)
        let profile = profile(for: platform)
        profile.generation = UUID()
        profile.readSequence += 1
        let generation = profile.generation
        if profile.observing {
            profile.store.httpCookieStore.remove(self)
            profile.observing = false
        }
        connectedPlatforms.remove(platform)
        remembered.remove(platform)
        // Persist revocation before either asynchronous clearing or a fallible Keychain call.
        revoked.insert(platform)
        saveMetadata()
        // Never reuse a revoked native store: an old window may still finish a website write.
        identifiers.removeValue(forKey: platform.rawValue)
        defaults.set(identifiers, forKey: Keys.identifiers)
        onChange?(platform, [])
        var vaultRemoved = false
        do {
            try vault.remove(for: platform); vaultRemoved = true
            reportedSaveFailures.remove(platform)
            persistenceIssues.removeValue(forKey: platform)
        } catch { reportIssue("未能删除 \(platform.title) 的钥匙串会话。已停用自动恢复；可稍后再试清除。", for: platform) }

        let removeData = { [weak self, profile] in
            profile.store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
                guard let self, self.profiles[platform] === profile, profile.generation == generation else { return }
                self.profiles.removeValue(forKey: platform)
                self.clearingPlatforms.remove(platform)
                if vaultRemoved { self.revoked.remove(platform) }
                self.saveMetadata()
                self.onChange?(platform, [])
                let callbacks = self.clearCompletions.removeValue(forKey: platform) ?? []
                callbacks.forEach { $0() }
            }
        }
        // Already-issued setCookie calls must finish first, otherwise they could write back after clearing.
        if profile.pendingWrites == 0 { removeData() }
        else { profile.writesDrained = removeData }
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        guard let (platform, profile) = profiles.first(where: { $0.value.store.httpCookieStore === cookieStore }),
              profile.observing, connectedPlatforms.contains(platform), !clearingPlatforms.contains(platform) else { return }
        let generation = profile.generation
        read(profile, for: platform, generation: generation) { [weak self] cookies in
            guard let self, let cookies, self.connectedPlatforms.contains(platform), !self.clearingPlatforms.contains(platform) else { return }
            self.save(cookies, for: platform)
            self.onChange?(platform, cookies)
        }
    }

    private func profile(for platform: DownloadPlatform) -> Profile {
        if let existing = profiles[platform] { return existing }
        let zero = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        let saved = identifiers[platform.rawValue].flatMap(UUID.init(uuidString:))
        let identifier = saved.flatMap { $0 == zero ? nil : $0 } ?? UUID()
        identifiers[platform.rawValue] = identifier.uuidString
        defaults.set(identifiers, forKey: Keys.identifiers)
        let store: WKWebsiteDataStore
        if #available(macOS 14.0, *) { store = WKWebsiteDataStore(forIdentifier: identifier) }
        else { store = .nonPersistent() }
        let profile = Profile(store: store)
        profiles[platform] = profile
        return profile
    }

    private func observe(_ profile: Profile) {
        guard !profile.observing else { return }
        profile.observing = true
        profile.store.httpCookieStore.add(self)
    }

    private func restore(_ platform: DownloadPlatform, completion: @escaping () -> Void) {
        let profile = profile(for: platform)
        let generation = profile.generation
        var saved: [HTTPCookie] = []
        var loaded = !revoked.contains(platform)
        if loaded {
            do { saved = PlatformSession.filtered(try vault.load(for: platform), for: platform) }
            catch {
                loaded = false
                revoked.insert(platform)
                saveMetadata()
                reportIssue("未能读取 \(platform.title) 的钥匙串会话，部分登录信息可能需要重新连接。", for: platform)
            }
        }
        read(profile, for: platform, generation: generation) { [weak self] native in
            guard let self, let native, !self.clearingPlatforms.contains(platform) else { completion(); return }
            let existing = Set(native.map(Self.cookieKey))
            // A native persistent-cookie deletion is authoritative. Only session-only cookies need a checkpoint.
            let additions = saved.filter { (!profile.store.isPersistent || $0.isSessionOnly) && !existing.contains(Self.cookieKey($0)) }
            self.insert(additions, into: profile, for: platform, generation: generation) { [weak self] in
                guard let self, self.current(profile, for: platform, generation: generation), !self.clearingPlatforms.contains(platform) else { completion(); return }
                self.read(profile, for: platform, generation: generation) { [weak self] cookies in
                    guard let self, let cookies, !self.clearingPlatforms.contains(platform) else { completion(); return }
                    self.connectedPlatforms.insert(platform)
                    self.observe(profile)
                    if loaded { self.save(cookies, for: platform) }
                    self.onChange?(platform, cookies)
                    completion()
                }
            }
        }
    }

    private func insert(_ cookies: [HTTPCookie], into profile: Profile, for platform: DownloadPlatform,
                        generation: UUID, completion: @escaping () -> Void) {
        guard !cookies.isEmpty, current(profile, for: platform, generation: generation) else { completion(); return }
        var remaining = cookies.count
        profile.pendingWrites += remaining
        for cookie in cookies {
            profile.store.httpCookieStore.setCookie(cookie) {
                remaining -= 1
                profile.pendingWrites -= 1
                if profile.pendingWrites == 0, let drained = profile.writesDrained {
                    profile.writesDrained = nil
                    drained()
                }
                if remaining == 0 { completion() }
            }
        }
    }

    private func read(_ profile: Profile, for platform: DownloadPlatform, generation: UUID,
                      completion: @escaping ([HTTPCookie]?) -> Void) {
        profile.readSequence += 1
        let sequence = profile.readSequence
        profile.store.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self, self.current(profile, for: platform, generation: generation), profile.readSequence == sequence else {
                completion(nil)
                return
            }
            completion(PlatformSession.filtered(cookies, for: platform))
        }
    }

    private func current(_ profile: Profile, for platform: DownloadPlatform, generation: UUID) -> Bool {
        profiles[platform] === profile && profile.generation == generation
    }

    private static func cookieKey(_ cookie: HTTPCookie) -> String {
        cookie.domain.lowercased() + "\n" + cookie.path + "\n" + cookie.name
    }

    private func reportIssue(_ message: String, for platform: DownloadPlatform) {
        persistenceIssues[platform] = message
        onError?(message)
    }

    private func save(_ cookies: [HTTPCookie], for platform: DownloadPlatform, fromUserAction: Bool = false) {
        do {
            let filtered = PlatformSession.filtered(cookies, for: platform)
            if fromUserAction { try vault.saveFromUserAction(filtered, for: platform) }
            else { try vault.save(filtered, for: platform) }
            revoked.remove(platform)
            reportedSaveFailures.remove(platform)
            persistenceIssues.removeValue(forKey: platform)
            saveMetadata()
        } catch {
            // A stale Keychain snapshot must never silently resurrect a previous login on restart.
            revoked.insert(platform)
            saveMetadata()
            // A locked Keychain may fail on every Cookie rotation; report once until a save succeeds.
            if reportedSaveFailures.insert(platform).inserted {
                reportIssue("未能安全保存 \(platform.title) 的登录会话。本次运行仍可使用，重启后可能需要重新连接。", for: platform)
            }
        }
    }

    private func saveMetadata() {
        defaults.set(remembered.map(\.rawValue).sorted(), forKey: Keys.accepted)
        defaults.set(revoked.map(\.rawValue).sorted(), forKey: Keys.revoked)
    }

    private func finishRestore() {
        restoring = false
        restored = true
        let callbacks = restoreCompletions
        restoreCompletions.removeAll()
        callbacks.forEach { $0() }
    }

    deinit {
        for profile in profiles.values where profile.observing { profile.store.httpCookieStore.remove(self) }
    }
}
