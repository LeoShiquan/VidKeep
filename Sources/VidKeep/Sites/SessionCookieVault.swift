import Foundation
import Security
import LocalAuthentication
import Darwin

protocol SessionCookieVault {
    func load(for platform: DownloadPlatform) throws -> [HTTPCookie]
    func save(_ cookies: [HTTPCookie], for platform: DownloadPlatform) throws
    func saveFromUserAction(_ cookies: [HTTPCookie], for platform: DownloadPlatform) throws
    func remove(for platform: DownloadPlatform) throws
}

extension SessionCookieVault {
    func saveFromUserAction(_ cookies: [HTTPCookie], for platform: DownloadPlatform) throws {
        try save(cookies, for: platform)
    }
}

/// The narrow Security boundary also lets tests exercise authorization routing without a prompt.
struct SessionKeychainOperations {
    var copyMatching: ([String: Any]) -> (OSStatus, CFTypeRef?)
    var update: ([String: Any], [String: Any]) -> OSStatus
    var add: ([String: Any]) -> OSStatus
    var delete: ([String: Any]) -> OSStatus

    static let live = SessionKeychainOperations(
        copyMatching: { request in
            var result: CFTypeRef?
            let status = LegacyKeychainInteraction.perform(request) {
                SecItemCopyMatching(request as CFDictionary, &result)
            }
            return (status, result)
        },
        update: { request, values in
            LegacyKeychainInteraction.perform(request) { SecItemUpdate(request as CFDictionary, values as CFDictionary) }
        },
        add: { request in
            LegacyKeychainInteraction.perform(request) { SecItemAdd(request as CFDictionary, nil) }
        },
        delete: { request in
            LegacyKeychainInteraction.perform(request) { SecItemDelete(request as CFDictionary) }
        }
    )
}

/// LAContext's no-UI flag does not reliably cover the file-based login keychain.
/// Scope the public legacy API to each operation, serialize it, and preserve the prior
/// process setting. An explicit user action never overrides another caller's UI ban.
private enum LegacyKeychainInteraction {
    private static let lock = NSRecursiveLock()
    // These public Security functions are deprecated, but still required for the legacy
    // keychain (also tracked upstream by Chromium as FB16959400). Resolve only these
    // system symbols with their C ABI: Boolean is UInt8; OSStatus is Int32.
    private typealias Getter = @convention(c) (UnsafeMutablePointer<UInt8>?) -> OSStatus
    private typealias Setter = @convention(c) (UInt8) -> OSStatus
    // Darwin's RTLD_DEFAULT macro is not imported into Swift.
    private static let getter: Getter? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainGetUserInteractionAllowed")
        .map { unsafeBitCast($0, to: Getter.self) }
    private static let setter: Setter? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainSetUserInteractionAllowed")
        .map { unsafeBitCast($0, to: Setter.self) }

    static func perform(_ request: [String: Any], operation: () -> OSStatus) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        let suppressUI = (request[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed ?? true
        guard suppressUI else { return operation() }
        guard let getter, let setter else { return errSecUnimplemented }
        var previouslyAllowed: UInt8 = 0
        let readStatus = getter(&previouslyAllowed)
        guard readStatus == errSecSuccess else { return readStatus }
        guard previouslyAllowed != 0 else { return operation() }
        let disableStatus = setter(0)
        guard disableStatus == errSecSuccess else { return disableStatus }
        defer { _ = setter(previouslyAllowed) }
        return operation()
    }
}

enum SessionCookieVaultError: LocalizedError {
    case keychain(String, OSStatus)
    case invalidSnapshot

    var errorDescription: String? {
        switch self {
        case .keychain(let operation, let status):
            return "无法\(operation)系统钥匙串中的登录会话（错误 \(status)）。本次登录仍可使用，但可能无法在重启后恢复。"
        case .invalidSnapshot:
            return "已保存的登录会话无法读取，请重新连接这个网站。"
        }
    }
}

/// An app-owned item in the local login keychain. Never reads other apps' browser credentials.
/// Local ad-hoc builds cannot use the Data Protection keychain without signing entitlements;
/// this uses macOS login-keychain protection with iCloud synchronization explicitly disabled.
final class KeychainSessionCookieVault: SessionCookieVault {
    static let defaultService = "local.cunpian.Downloader.saved-sessions.v1"
    private let service: String
    private let now: () -> Date
    private let operations: SessionKeychainOperations

    init(service: String = KeychainSessionCookieVault.defaultService, now: @escaping () -> Date = Date.init,
         operations: SessionKeychainOperations = .live) {
        self.service = service
        self.now = now
        self.operations = operations
    }

    private func query(for platform: DownloadPlatform, allowingUserInteraction: Bool = false) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = !allowingUserInteraction
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: platform.rawValue,
            kSecAttrSynchronizable as String: false,
            kSecUseAuthenticationContext as String: context
        ]
    }

    func load(for platform: DownloadPlatform) throws -> [HTTPCookie] {
        var request = query(for: platform)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, result) = operations.copyMatching(request)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw SessionCookieVaultError.keychain("读取", status) }
        guard let data = result as? Data else { throw SessionCookieVaultError.invalidSnapshot }
        let cookies = try SessionCookieSnapshot.decode(data, for: platform, now: now())
        if cookies.isEmpty { try remove(for: platform) }
        return cookies
    }

    func save(_ cookies: [HTTPCookie], for platform: DownloadPlatform) throws {
        try save(cookies, for: platform, allowingUserInteraction: false)
    }

    /// Only call after the user explicitly chooses to connect this website. An ad-hoc app
    /// update changes its keychain identity, so macOS may need the user's authorization.
    /// This never changes ACLs itself or promises that a one-time "Allow" persists.
    func saveFromUserAction(_ cookies: [HTTPCookie], for platform: DownloadPlatform) throws {
        // Empty snapshots are removal, which must retain the non-interactive behavior.
        guard !PlatformSession.filtered(cookies, for: platform).isEmpty else {
            try save(cookies, for: platform)
            return
        }
        do {
            try save(cookies, for: platform)
            return
        } catch SessionCookieVaultError.keychain(_, let status)
            where status == errSecAuthFailed || status == errSecInteractionNotAllowed {
            // The shared save path obtains exact-item read authorization before any mutation.
            try save(cookies, for: platform, allowingUserInteraction: true)
        }
    }

    private func save(_ cookies: [HTTPCookie], for platform: DownloadPlatform,
                      allowingUserInteraction: Bool) throws {
        let allowed = PlatformSession.filtered(cookies, for: platform)
        guard !allowed.isEmpty else { try remove(for: platform); return }
        let data = try SessionCookieSnapshot.encode(allowed, for: platform, now: now())
        let request = query(for: platform, allowingUserInteraction: allowingUserInteraction)
        // A rejected legacy-keychain update can still affect the old item's accessibility.
        // Verify decrypt authorization before mutating it, discarding the previous value.
        var readRequest = request
        readRequest[kSecReturnData as String] = true
        readRequest[kSecMatchLimit as String] = kSecMatchLimitOne
        let (readStatus, _) = operations.copyMatching(readRequest)
        guard readStatus == errSecSuccess || readStatus == errSecItemNotFound else {
            throw SessionCookieVaultError.keychain("读取", readStatus)
        }
        let values: [String: Any] = [kSecValueData as String: data]
        var status = operations.update(request, values)
        if status == errSecItemNotFound {
            var item = request
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "VidKeep · \(platform.title) 网页会话"
            status = operations.add(item)
            // Another process may have created this exact app/platform item meanwhile.
            if status == errSecDuplicateItem { status = operations.update(request, values) }
        }
        guard status == errSecSuccess else { throw SessionCookieVaultError.keychain("保存", status) }
    }

    func remove(for platform: DownloadPlatform) throws {
        let request = query(for: platform)
        // Legacy delete ACLs can be less restrictive than read ACLs after an ad-hoc
        // update. Never erase a previous version's item without decrypt authorization.
        var readRequest = request
        readRequest[kSecReturnData as String] = true
        readRequest[kSecMatchLimit as String] = kSecMatchLimitOne
        let (readStatus, _) = operations.copyMatching(readRequest)
        if readStatus == errSecItemNotFound { return }
        guard readStatus == errSecSuccess else { throw SessionCookieVaultError.keychain("读取", readStatus) }
        let status = operations.delete(request)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SessionCookieVaultError.keychain("清除", status)
        }
    }
}

/// Value-only JSON kept inside the keychain; never put this data in logs or preferences.
/// The local snapshot has a 30-day retention window, without extending any cookie's expiry.
enum SessionCookieSnapshot {
    static let retention: TimeInterval = 30 * 24 * 60 * 60
    private static let maximumBytes = 2 * 1024 * 1024

    private struct Snapshot: Codable {
        let version: Int
        let platform: String
        let savedAt: Date
        let cookies: [Cookie]
    }

    private struct Cookie: Codable {
        let name: String
        let value: String
        let domain: String
        let path: String
        let secure: Bool
        let httpOnly: Bool
        let expires: Date?
        let version: Int
        let ports: [Int]?
        let sameSite: String?

        init(_ cookie: HTTPCookie) {
            name = cookie.name; value = cookie.value; domain = cookie.domain; path = cookie.path
            secure = cookie.isSecure; httpOnly = cookie.isHTTPOnly; expires = cookie.expiresDate
            version = cookie.version; ports = cookie.portList?.map(\.intValue)
            sameSite = cookie.sameSitePolicy?.rawValue
        }

        var cookie: HTTPCookie? {
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name, .value: value, .domain: domain, .path: path,
                .version: String(version)
            ]
            if secure { properties[.secure] = "TRUE" }
            if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let expires { properties[.expires] = expires }
            if let ports { properties[.port] = ports.map(String.init).joined(separator: ",") }
            if let sameSite { properties[.sameSitePolicy] = sameSite }
            return HTTPCookie(properties: properties)
        }
    }

    static func encode(_ cookies: [HTTPCookie], for platform: DownloadPlatform, now: Date = Date()) throws -> Data {
        let filtered = PlatformSession.filtered(cookies, for: platform)
        let data = try JSONEncoder().encode(Snapshot(version: 1, platform: platform.rawValue,
                                                   savedAt: now, cookies: filtered.map(Cookie.init)))
        guard data.count <= maximumBytes else { throw SessionCookieVaultError.invalidSnapshot }
        return data
    }

    static func decode(_ data: Data, for platform: DownloadPlatform, now: Date = Date()) throws -> [HTTPCookie] {
        guard data.count <= maximumBytes,
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.version == 1, snapshot.platform == platform.rawValue else {
            throw SessionCookieVaultError.invalidSnapshot
        }
        // A backward clock change must not grant an unbounded lifetime to a snapshot.
        guard snapshot.savedAt <= now.addingTimeInterval(5 * 60), now.timeIntervalSince(snapshot.savedAt) < retention else { return [] }
        let unexpired = snapshot.cookies.filter { $0.expires.map { $0 > now } ?? true }.compactMap(\.cookie)
        return PlatformSession.filtered(unexpired, for: platform)
    }
}
