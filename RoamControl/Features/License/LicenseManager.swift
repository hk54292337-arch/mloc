import Combine
import CryptoKit
import Foundation
import Security
import UIKit

/// 复用现有发卡站后端（Ed25519 非对称验签，源码中只含公钥，无任何私钥/密码）
enum LicenseConfig {
    static let baseURL = "https://api.gggggka.bond/license"
    static let publicKeyBase64URL = "sSvtgFE5TZ1GyaWqPIy6JYOckrSD_jBHXFotZbo1CUg"
    static let keychainService = "com.huami.mloc.license"
    static let tokenKey = "mloc.lic.token"
    static let deviceKey = "mloc.lic.device"
    static let expiryKey = "mloc.lic.expiresAt"
    static let clockOffsetKey = "mloc.lic.clockOffset"
    static let recheckIntervalSeconds: TimeInterval = 15 * 60
}

enum LicenseState: Equatable {
    case checking
    case locked(message: String?)
    case unlocked(expiresAt: Double?)

    var isUnlocked: Bool {
        if case .unlocked = self { return true }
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

    let deviceID: String
    let deviceShortID: String

    private var didBootstrap = false
    private var recheckTask: Task<Void, Never>?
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

        startRecheckLoop()
    }

    deinit {
        recheckTask?.cancel()
    }

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true

        guard let token = Self.readKeychain(account: LicenseConfig.tokenKey), !token.isEmpty else {
            state = .locked(message: nil)
            return
        }

        if cachedLicenseValid() {
            state = .unlocked(expiresAt: expiresAt)
            await verifyToken(token, silent: true)
        } else {
            state = .checking
            await verifyToken(token, silent: false)
        }
    }

    func revalidateOnForeground() async {
        guard didBootstrap else {
            await bootstrap()
            return
        }
        guard let token = Self.readKeychain(account: LicenseConfig.tokenKey), !token.isEmpty else {
            state = .locked(message: nil)
            return
        }
        await verifyToken(token, silent: state.isUnlocked)
    }

    func manualRevalidate() async {
        guard let token = Self.readKeychain(account: LicenseConfig.tokenKey), !token.isEmpty else {
            state = .locked(message: "请先输入卡密激活")
            return
        }
        await verifyToken(token, silent: false)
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
                errorMessage = nil
                state = .unlocked(expiresAt: expiresAt)
            } else {
                errorMessage = friendlyMessage(payload)
            }
        } catch {
            errorMessage = "网络异常，请检查网络后重试"
        }
    }

    /// 仅清除本地保存的授权凭证，回到输入卡密界面（不解除服务端设备绑定）
    func signOutLocal() {
        Self.deleteKeychain(account: LicenseConfig.tokenKey)
        UserDefaults.standard.removeObject(forKey: LicenseConfig.expiryKey)
        expiresAt = nil
        errorMessage = nil
        state = .locked(message: nil)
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
        let mins = max(1, (diff % 3600) / 60)
        return "剩余 \(hours) 小时 \(mins) 分钟"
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
