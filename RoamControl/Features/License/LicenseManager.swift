import Combine
import CryptoKit
import Foundation
import Security
import UIKit

/// 复用现有发卡站后端（Ed25519 非对称验签，源码中只含公钥，无任何私钥/密码）
enum LicenseConfig {
    static let baseURL = "https://api.gggggka.bond/license"
    static let publicKeyBase64URL = "sSvtgFE5TZ1GyaWqPIy6JYOckrSD_jBHXFotZbo1CUg"

    /// 云端体验时长配置地址（按顺序尝试；支持随时在线修改分钟数或关闭体验，无需重编 IPA）
    static let trialConfigURLs: [String] = [
        "https://api.gggggka.bond/license/trial-config.json",
        "https://raw.githubusercontent.com/hk54292337-arch/mloc/main/trial-config.json",
    ]

    static let keychainService = "com.xixi.app.license"
    static let tokenKey = "xixi.lic.token"
    static let deviceKey = "xixi.lic.device"
    static let trialStartKey = "xixi.lic.trialStart"
    static let trialPeakKey = "xixi.lic.trialPeak"
    static let expiryKey = "xixi.lic.expiresAt"
    static let clockOffsetKey = "xixi.lic.clockOffset"
    static let cachedTrialConfigKey = "xixi.lic.trialConfigCache"

    /// 云端不可达时的默认免费体验时长：10 分钟（600 秒）
    static let defaultTrialDurationSeconds: TimeInterval = 10 * 60
    static let defaultTrialExpiredMessage = "免费体验已结束，请输入卡密激活"
    static let recheckIntervalSeconds: TimeInterval = 15 * 60
}

struct TrialRemoteConfig: Codable, Equatable {
    var enabled: Bool
    var duration_seconds: Double
    var expired_message: String?

    static let fallback = TrialRemoteConfig(
        enabled: true,
        duration_seconds: LicenseConfig.defaultTrialDurationSeconds,
        expired_message: LicenseConfig.defaultTrialExpiredMessage
    )

    var effectiveDuration: TimeInterval {
        guard enabled else { return 0 }
        return max(0, min(duration_seconds, 7 * 86400))
    }

    var effectiveExpiredMessage: String {
        let trimmed = (expired_message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? LicenseConfig.defaultTrialExpiredMessage : trimmed
    }
}

enum LicenseState: Equatable {
    case checking
    case trial(expiresAt: Double)
    case locked(message: String?)
    case unlocked(expiresAt: Double?)

    var isUnlocked: Bool {
        switch self {
        case .unlocked, .trial: return true
        case .checking, .locked: return false
        }
    }

    var isTrial: Bool {
        if case .trial = self { return true }
        return false
    }
}

@MainActor
final class LicenseManager: ObservableObject {
    static let shared = LicenseManager()

    @Published private(set) var state: LicenseState = .checking
    @Published private(set) var isSubmitting = false
    @Published var errorMessage: String?
    @Published private(set) var expiresAt: Double?
    @Published private(set) var trialConfig: TrialRemoteConfig

    let deviceID: String
    let deviceShortID: String

    private var didBootstrap = false
    private var recheckTask: Task<Void, Never>?
    private var trialExpiryTask: Task<Void, Never>?
    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: cfg)

        let id = Self.loadOrCreateDeviceID()
        self.deviceID = id
        self.deviceShortID = String(id.replacingOccurrences(of: "-", with: "").prefix(8)).uppercased()
        self.expiresAt = UserDefaults.standard.object(forKey: LicenseConfig.expiryKey) as? Double
        self.trialConfig = Self.loadCachedTrialConfig() ?? .fallback

        startRecheckLoop()
    }

    deinit {
        recheckTask?.cancel()
        trialExpiryTask?.cancel()
    }

    /// 剩余免费体验秒数（nil 表示从未开启过体验，0 表示已耗尽或云端关闭）
    var trialRemainingSeconds: TimeInterval? {
        let duration = trialConfig.effectiveDuration
        guard duration > 0 else { return 0 }
        guard let start = readDoubleKeychain(account: LicenseConfig.trialStartKey) else {
            return nil
        }
        let now = effectiveCurrentTimestamp()
        return max(0, duration - (now - start))
    }

    /// 当用户在体验期内主动打开卡密输入页时，可返回继续体验
    var canResumeTrial: Bool {
        guard !state.isUnlocked else { return false }
        guard Self.readKeychain(account: LicenseConfig.tokenKey) == nil else { return false }
        if let rem = trialRemainingSeconds, rem > 1 {
            return true
        }
        return false
    }

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true

        if let token = Self.readKeychain(account: LicenseConfig.tokenKey), !token.isEmpty {
            if cachedLicenseValid() {
                state = .unlocked(expiresAt: expiresAt)
                await verifyToken(token, silent: true)
            } else {
                state = .checking
                await verifyToken(token, silent: false)
            }
            return
        }

        // 未激活卡密：并行同步服务端时钟与云端体验配置（短超时，不卡顿）
        await refreshTrialContext()
        evaluateTrialState(allowStartNew: true)
    }

    func revalidateOnForeground() async {
        guard didBootstrap else {
            await bootstrap()
            return
        }
        if let token = Self.readKeychain(account: LicenseConfig.tokenKey), !token.isEmpty {
            await verifyToken(token, silent: state.isUnlocked)
            return
        }
        await refreshTrialContext()
        if case .locked = state, canResumeTrial {
            return
        }
        evaluateTrialState(allowStartNew: false)
    }

    func manualRevalidate() async {
        if let token = Self.readKeychain(account: LicenseConfig.tokenKey), !token.isEmpty {
            await verifyToken(token, silent: false)
            return
        }
        await refreshTrialContext()
        evaluateTrialState(allowStartNew: false)
    }

    /// 体验期内主动切到卡密输入页提前激活
    func openActivationDuringTrial() {
        trialExpiryTask?.cancel()
        errorMessage = nil
        state = .locked(message: nil)
    }

    /// 体验期内从卡密输入页返回继续使用
    func resumeTrialIfAvailable() {
        evaluateTrialState(allowStartNew: false)
    }

    func activate(rawCode: String) async {
        guard !isSubmitting else { return }
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        errorMessage = nil

        guard !code.isEmpty else {
            errorMessage = "请输入卡密"
            return
        }

        isSubmitting = true
        defer { isSubmitting = false }

        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.4"
        let body: [String: Any] = [
            "code": code,
            "device_id": deviceID,
            "device_name": UIDevice.current.name,
            "app_version": version,
        ]

        do {
            let reply = try await post("/activate", body: body)
            guard let payload = verifyEd25519Payload(reply) else {
                errorMessage = "授权校验失败（响应签名无效），请稍后重试"
                return
            }
            applyServerClock(payload)
            if let ok = payload["ok"] as? Bool, ok {
                if let token = payload["token"] as? String, !token.isEmpty {
                    Self.saveKeychain(token, account: LicenseConfig.tokenKey)
                }
                applyExpiry(payload)
                trialExpiryTask?.cancel()
                trialExpiryTask = nil
                errorMessage = nil
                state = .unlocked(expiresAt: expiresAt)
            } else {
                errorMessage = friendlyMessage(payload)
            }
        } catch {
            errorMessage = "网络异常，请检查网络后重试"
        }
    }

    /// 仅清除本地保存的授权凭证，回到输入卡密界面（不重置体验记录，也不解除服务端设备绑定）
    func signOutLocal() {
        Self.deleteKeychain(account: LicenseConfig.tokenKey)
        UserDefaults.standard.removeObject(forKey: LicenseConfig.expiryKey)
        expiresAt = nil
        trialExpiryTask?.cancel()
        trialExpiryTask = nil
        errorMessage = nil
        state = .locked(message: nil)
    }

    // MARK: - 云端可控免费体验（Keychain + 服务端时间 + 单调峰值防改表）

    private func refreshTrialContext() async {
        async let clockSync: Void = syncServerClockQuickly()
        async let configSync: Void = fetchRemoteTrialConfig()
        _ = await (clockSync, configSync)
    }

    private func evaluateTrialState(allowStartNew: Bool) {
        let duration = trialConfig.effectiveDuration
        guard duration > 0 else {
            trialExpiryTask?.cancel()
            trialExpiryTask = nil
            errorMessage = nil
            state = .locked(message: nil)
            return
        }

        let now = effectiveCurrentTimestamp()
        let start: Double
        if let existing = readDoubleKeychain(account: LicenseConfig.trialStartKey) {
            start = existing
        } else if allowStartNew {
            start = now
            saveDoubleKeychain(start, account: LicenseConfig.trialStartKey)
            saveDoubleKeychain(now, account: LicenseConfig.trialPeakKey)
        } else {
            let msg = trialConfig.effectiveExpiredMessage
            errorMessage = msg
            state = .locked(message: msg)
            return
        }

        let end = start + duration
        let remaining = end - now
        if remaining > 0.5 {
            errorMessage = nil
            state = .trial(expiresAt: end)
            scheduleTrialExpiry(after: remaining)
        } else {
            trialExpiryTask?.cancel()
            trialExpiryTask = nil
            let msg = trialConfig.effectiveExpiredMessage
            errorMessage = msg
            state = .locked(message: msg)
        }
    }

    private func scheduleTrialExpiry(after seconds: TimeInterval) {
        trialExpiryTask?.cancel()
        let clamped = max(0.5, min(seconds, 3600))
        let ns = UInt64(clamped * 1_000_000_000)
        trialExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled, let self else { return }
            if let token = Self.readKeychain(account: LicenseConfig.tokenKey), !token.isEmpty {
                return
            }
            await self.refreshTrialContext()
            self.evaluateTrialState(allowStartNew: false)
        }
    }

    private func effectiveCurrentTimestamp() -> Double {
        let localAdjusted = currentDate.timeIntervalSince1970
        let prevPeak = readDoubleKeychain(account: LicenseConfig.trialPeakKey) ?? localAdjusted
        let peak = max(localAdjusted, prevPeak)
        if peak > prevPeak + 5 || readDoubleKeychain(account: LicenseConfig.trialPeakKey) == nil {
            saveDoubleKeychain(peak, account: LicenseConfig.trialPeakKey)
        }
        return peak
    }

    private func fetchRemoteTrialConfig() async {
        let stamp = Int(Date().timeIntervalSince1970)
        for base in LicenseConfig.trialConfigURLs {
            guard let url = URL(string: "\(base)?t=\(stamp)") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 3.5
            req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      let decoded = try? JSONDecoder().decode(TrialRemoteConfig.self, from: data) else {
                    continue
                }
                trialConfig = decoded
                Self.saveCachedTrialConfig(decoded)
                return
            } catch {
                continue
            }
        }
    }

    private static func loadCachedTrialConfig() -> TrialRemoteConfig? {
        guard let data = UserDefaults.standard.data(forKey: LicenseConfig.cachedTrialConfigKey) else {
            return nil
        }
        return try? JSONDecoder().decode(TrialRemoteConfig.self, from: data)
    }

    private static func saveCachedTrialConfig(_ config: TrialRemoteConfig) {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: LicenseConfig.cachedTrialConfigKey)
        }
    }

    /// 轻量拉取带 Ed25519 签名的 /health 获取服务端真实时间（防手动调回手机时间）
    private func syncServerClockQuickly() async {
        guard let url = URL(string: LicenseConfig.baseURL + "/health") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 3.5
        do {
            let (data, _) = try await session.data(for: req)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = verifyEd25519Payload(obj) else {
                return
            }
            applyServerClock(payload)
        } catch {
            // 离线或弱网时静默回退本地时钟 + 单调峰值
        }
    }

    // MARK: - 验证与 Ed25519 验签

    private func verifyToken(_ token: String, silent: Bool) async {
        do {
            let reply = try await post("/verify", body: [
                "token": token,
                "device_id": deviceID,
            ])
            guard let payload = verifyEd25519Payload(reply) else {
                clearLocalToken()
                let msg = "授权校验失败，请重新激活"
                errorMessage = msg
                state = .locked(message: msg)
                return
            }
            applyServerClock(payload)
            if let ok = payload["ok"] as? Bool, ok {
                applyExpiry(payload)
                trialExpiryTask?.cancel()
                trialExpiryTask = nil
                errorMessage = nil
                state = .unlocked(expiresAt: expiresAt)
            } else {
                let code = (payload["error"] as? String) ?? ""
                if ["invalid_token", "revoked", "expired", "device_mismatch", "bound_other_device"].contains(code) {
                    clearLocalToken()
                    let msg = friendlyMessage(payload)
                    errorMessage = msg
                    state = .locked(message: msg)
                } else {
                    handleNetworkFailure(silent: silent)
                }
            }
        } catch {
            handleNetworkFailure(silent: silent)
        }
    }

    private func handleNetworkFailure(silent: Bool) {
        if cachedLicenseValid() {
            if !state.isUnlocked {
                state = .unlocked(expiresAt: expiresAt)
            }
            return
        }
        if !silent || !state.isUnlocked {
            let msg = "暂时无法连接授权服务器，请检查网络后重试"
            errorMessage = msg
            state = .locked(message: msg)
        }
    }

    private func post(_ path: String, body: [String: Any]) async throws -> [String: Any] {
        guard let url = URL(string: LicenseConfig.baseURL + path) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await session.data(for: request)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        return obj
    }

    private func verifyEd25519Payload(_ reply: [String: Any]) -> [String: Any]? {
        guard let dataText = reply["data"] as? String,
              let sigText = reply["sig"] as? String,
              let raw = Self.decodeBase64URL(dataText),
              let sig = Self.decodeBase64URL(sigText),
              let keyBytes = Self.decodeBase64URL(LicenseConfig.publicKeyBase64URL),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyBytes),
              key.isValidSignature(sig, for: raw),
              let payload = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            return nil
        }
        return payload
    }

    private static func decodeBase64URL(_ text: String) -> Data? {
        var value = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 {
            value.append("=")
        }
        return Data(base64Encoded: value)
    }

    private var clockOffset: TimeInterval {
        get { UserDefaults.standard.double(forKey: LicenseConfig.clockOffsetKey) }
        set { UserDefaults.standard.set(newValue, forKey: LicenseConfig.clockOffsetKey) }
    }

    private var currentDate: Date {
        Date().addingTimeInterval(clockOffset)
    }

    private func applyServerClock(_ payload: [String: Any]) {
        if let ts = payload["ts"] as? NSNumber {
            clockOffset = ts.doubleValue - Date().timeIntervalSince1970
        } else if let t = payload["time"] as? NSNumber {
            clockOffset = t.doubleValue - Date().timeIntervalSince1970
        }
    }

    private func applyExpiry(_ payload: [String: Any]) {
        if let num = payload["expires_at"] as? NSNumber {
            let value = num.doubleValue
            expiresAt = value
            UserDefaults.standard.set(value, forKey: LicenseConfig.expiryKey)
        } else if payload["expires_at"] is NSNull {
            expiresAt = nil
            UserDefaults.standard.removeObject(forKey: LicenseConfig.expiryKey)
        }
    }

    private func cachedLicenseValid() -> Bool {
        guard let cached = UserDefaults.standard.object(forKey: LicenseConfig.expiryKey) as? Double else {
            return false
        }
        return Date(timeIntervalSince1970: cached) > currentDate
    }

    private func clearLocalToken() {
        Self.deleteKeychain(account: LicenseConfig.tokenKey)
        UserDefaults.standard.removeObject(forKey: LicenseConfig.expiryKey)
        expiresAt = nil
    }

    private func friendlyMessage(_ payload: [String: Any]) -> String {
        let code = (payload["error"] as? String) ?? ""
        switch code {
        case "invalid_code": return "卡密不存在，请检查是否输错"
        case "expired": return "该卡密在本设备上的有效期已结束"
        case "bound_other_device", "device_mismatch": return "该卡密已绑定其他设备，如需换机请联系客服解绑"
        case "rate_limited": return "尝试次数过多，请稍后再试"
        case "not_sold": return "该卡密尚未售出"
        case "card_busy": return "该卡密正在处理，请稍后再试"
        case "bad_request": return "卡密格式不正确，请重新输入"
        case "invalid_token", "revoked": return "授权已失效，请重新激活"
        default: return (payload["message"] as? String) ?? "激活失败，请稍后重试"
        }
    }

    private func startRecheckLoop() {
        recheckTask?.cancel()
        let ns = UInt64(LicenseConfig.recheckIntervalSeconds * 1_000_000_000)
        recheckTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: ns)
                if Task.isCancelled { break }
                await self?.revalidateOnForeground()
            }
        }
    }

    static func formatRemaining(expiresAt: Double?) -> String {
        guard let exp = expiresAt else { return "永久有效" }
        let diff = Int(exp - Date().timeIntervalSince1970)
        if diff <= 0 { return "已过期" }
        let days = diff / 86400
        let hours = (diff % 86400) / 3600
        if days > 0 { return "剩余 \(days) 天 \(hours) 小时" }
        let mins = (diff % 3600) / 60
        let secs = diff % 60
        if hours > 0 { return "剩余 \(hours) 小时 \(max(1, mins)) 分钟" }
        if mins > 0 { return "剩余 \(mins) 分 \(secs) 秒" }
        return "剩余 \(max(1, secs)) 秒"
    }

    static func formatTrialRemaining(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let mins = total / 60
        let secs = total % 60
        if mins > 0 { return "\(mins) 分 \(secs) 秒" }
        return "\(secs) 秒"
    }

    // MARK: - Keychain（仅本机，不同步 iCloud）

    private static func loadOrCreateDeviceID() -> String {
        if let value = readKeychain(account: LicenseConfig.deviceKey), !value.isEmpty {
            return value
        }
        let value = UUID().uuidString
        saveKeychain(value, account: LicenseConfig.deviceKey)
        return value
    }

    private func readDoubleKeychain(account: String) -> Double? {
        guard let text = Self.readKeychain(account: account) else { return nil }
        return Double(text)
    }

    private func saveDoubleKeychain(_ value: Double, account: String) {
        Self.saveKeychain(String(value), account: account)
    }

    private static func readKeychain(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: LicenseConfig.keychainService,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func saveKeychain(_ value: String, account: String) {
        deleteKeychain(account: account)
        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: LicenseConfig.keychainService,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: Data(value.utf8),
        ]
        _ = SecItemAdd(attrs as CFDictionary, nil)
    }

    private static func deleteKeychain(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: LicenseConfig.keychainService,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
        _ = SecItemDelete(query as CFDictionary)
    }
}
