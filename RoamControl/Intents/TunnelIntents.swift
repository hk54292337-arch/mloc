import AppIntents
import Foundation

/// 隧道的操作方式。与 LocalDevVPN 的控制动作对应，便于在快捷指令里互相替换。
enum LocalTunnelOperation: String, AppEnum {
    case enable
    case disable
    case toggle

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "隧道操作")
    }

    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [
            .enable: "启用",
            .disable: "停止",
            .toggle: "切换"
        ]
    }
}

enum TunnelIntentError: Error, CustomLocalizedStringResourceConvertible {
    case unavailable
    case needsInitialSetup
    case didNotConnect(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .unavailable:
            return "当前安装的 xixi 不含 WlocTunnel 扩展，WLOC MITM 无法工作。"
        case .needsInitialSetup:
            // LocalizedStringResource 只接受字符串字面量，不能用 + 拼接。
            return "隧道尚未配置。请先在 xixi 的「设置 → 设备 → 本机隧道」里启用一次，系统会请求添加 VPN 配置；之后即可从快捷指令控制。"
        case .didNotConnect(let message):
            return "\(message)"
        }
    }
}

/// 启用、停止或切换 wloc 内置的本机隧道。
///
/// 隧道由 WlocTunnel 扩展提供，缺少扩展时直接报错而不是静默失败。
struct ControlLocalTunnelIntent: AppIntent {
    static var title: LocalizedStringResource = "控制本机隧道"

    // IntentDescription 只有 init(stringLiteral:)，参数必须是单个字面量。
    static var description = IntentDescription(
        "启用或停止 xixi 内置的本机隧道。WLOC MITM 代理运行在 WlocTunnel 扩展内，需要这条隧道保持运行。"
    )

    /// 不需要打开应用：VPN 配置已存在时，启动隧道可以在后台完成。
    /// 首次添加配置需要系统授权，那一次必须在应用里手动进行，见 needsInitialSetup。
    static var openAppWhenRun = false

    @Parameter(title: "操作", default: .enable)
    var operation: LocalTunnelOperation

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$operation)本机隧道")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard LocalTunnelController.isBundled else {
            throw TunnelIntentError.unavailable
        }

        let controller = LocalTunnelController.shared
        await controller.prepare()

        let shouldEnable: Bool
        switch operation {
        case .enable: shouldEnable = true
        case .disable: shouldEnable = false
        case .toggle: shouldEnable = controller.status != .connected
        }

        guard shouldEnable else {
            controller.stop()
            return .result(dialog: "已停止本机隧道")
        }

        if controller.status == .connected {
            return .result(dialog: "本机隧道已在运行")
        }

        // 配置还没建立时，saveToPreferences 需要用户在系统弹窗里授权，后台做不到。
        guard controller.status != .notConfigured else {
            throw TunnelIntentError.needsInitialSetup
        }

        guard await controller.startAndWait() else {
            if case .failed(let message) = controller.status {
                throw TunnelIntentError.didNotConnect(message)
            }
            throw TunnelIntentError.didNotConnect("隧道未能在预期时间内连接。")
        }
        return .result(dialog: "已启用本机隧道")
    }
}
