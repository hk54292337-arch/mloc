import Foundation

/// wloc 只使用应用自带的本机隧道（WlocTunnel 扩展）提供 WLOC 代理通道。
enum TunnelProvider {
    case builtIn

    static var current: TunnelProvider { .builtIn }

    var needsExternalLaunch: Bool { false }
    var name: String { "本机隧道" }
    var inlineName: String { "本机隧道" }
    var preparingTitle: String { "正在启用本机隧道…" }
    var preparingStatus: String { "正在启用本机隧道" }
    var preparingDetail: String { "隧道就绪后会自动继续。" }
    var enableButtonTitle: String { "启用本机隧道" }
    var connectedStateName: String { "运行中" }
    var mustBeReadyHint: String { "本机隧道必须已启用。" }
    var setupStepText: String { "在「设置 → 设备 → 本机隧道」里启用一次隧道。" }
    var notFoundHint: String { "xixi 还没能通过本机隧道找到这台设备。" }
    var staleBroadcastFailure: String { "xixi 发现了过期的设备广播。请将本机隧道关闭再开启后重试。" }
    var discoveryFailure: String {
        "xixi 无法通过本机隧道访问这台 iPhone。请确认隧道已启用后重试。"
    }
    var initialSetupGuidance: String {
        "请打开 xixi，在「设置 → 设备 → 本机隧道」里启用一次隧道，系统会请求添加 VPN 配置。"
    }

    static let otherVPNHint =
        "iOS 同时只允许一条 VPN 生效。若你正在使用 Surge、Shadowrocket 一类的 VPN 或代理，请先断开它再重试。"
}
