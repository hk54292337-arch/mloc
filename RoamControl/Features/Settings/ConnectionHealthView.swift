import SwiftUI
import UIKit

/// 只展示 WLOC MITM 与本机隧道状态，不再包含配对/外设诊断。
struct ConnectionHealthView: View {
    @Environment(AppModel.self) private var appModel
    @State private var tunnelController: LocalTunnelController?

    var body: some View {
        List {
            Section("WLOC MITM") {
                statusRow(
                    title: "WLOC 模式",
                    value: appModel.wlocAvailable ? "可用" : "不可用",
                    symbol: appModel.wlocAvailable ? "checkmark.circle.fill" : "exclamationmark.circle",
                    color: appModel.wlocAvailable ? .green : .orange
                )

                statusRow(
                    title: "系统版本",
                    value: systemVersionText,
                    symbol: WlocCompatibility.isVulnerable ? "checkmark.circle.fill" : "xmark.circle.fill",
                    color: WlocCompatibility.isVulnerable ? .green : .red
                )

                if !WlocCompatibility.isVulnerable {
                    Text(WlocCompatibility.unsupportedMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !LocalTunnelController.isBundled {
                    Text(appModel.wlocUnavailableMessage)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("WLOC MITM 仅在修复 CVE-2026-114015 之前的系统上有效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                statusRow(
                    title: "当前阶段",
                    value: phaseText,
                    symbol: phaseSymbol,
                    color: phaseColor
                )

                if appModel.deviceSession.isWlocSessionActive {
                    statusRow(
                        title: "模拟位置",
                        value: appModel.deviceSession.wlocLocationConfirmed ? "已生效" : "等待系统采用",
                        symbol: appModel.deviceSession.wlocLocationConfirmed ? "checkmark.circle.fill" : "hourglass",
                        color: appModel.deviceSession.wlocLocationConfirmed ? .green : .indigo
                    )
                } else if appModel.deviceSession.wlocNeedsRestoreRefresh {
                    statusRow(
                        title: "真实定位",
                        value: "未恢复，需要刷新定位服务",
                        symbol: "exclamationmark.triangle.fill",
                        color: .orange
                    )
                } else if appModel.deviceSession.wlocRestoringRealLocation {
                    statusRow(
                        title: "真实定位",
                        value: "等待恢复",
                        symbol: "hourglass",
                        color: .indigo
                    )
                }
            }

            Section("本机隧道") {
                if let tunnelController {
                    LabeledContent("状态") {
                        HStack(spacing: 6) {
                            if tunnelController.status == .connecting || tunnelController.status == .disconnecting {
                                ProgressView().controlSize(.small)
                            }
                            Text(tunnelStatusText(tunnelController.status))
                                .foregroundStyle(tunnelStatusColor(tunnelController.status))
                        }
                    }
                } else {
                    HStack {
                        ProgressView()
                        Text("正在读取隧道配置…")
                            .foregroundStyle(.secondary)
                    }
                }

                if LocalTunnelController.isBundled {
                    NavigationLink {
                        LocalTunnelView()
                    } label: {
                        Label("本机隧道", systemImage: "point.forward.to.point.capsulepath")
                    }
                }
            }

            Section("日志") {
                NavigationLink {
                    WlocLogView()
                } label: {
                    Label("WLOC 日志", systemImage: "doc.text.magnifyingglass")
                }
            }

            Section("诊断信息") {
                ShareLink(item: diagnosticsText) {
                    Label("分享诊断信息", systemImage: "square.and.arrow.up")
                }
                Button {
                    UIPasteboard.general.string = diagnosticsText
                } label: {
                    Label("复制诊断信息", systemImage: "doc.on.doc")
                }
            }
        }
        .navigationTitle("连接状态")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let controller = LocalTunnelController.shared
            tunnelController = controller
            await controller.prepare()
        }
    }

    // MARK: - 状态派生

    private func statusRow(title: String, value: String, symbol: String, color: Color) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .foregroundStyle(color)
                Text(value)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var systemVersionText: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "iOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    private var phaseText: String {
        switch appModel.deviceSession.phase {
        case .idle: return "空闲"
        case .openingTunnel: return "正在启动本机隧道"
        case .discovering: return "正在发现设备"
        case .connecting: return "正在连接"
        case .active(let target): return "模拟中：\(target.name)"
        case .stopping: return "正在停止"
        case .failed(let message): return message
        }
    }

    private var phaseSymbol: String {
        switch appModel.deviceSession.phase {
        case .active: return "location.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .openingTunnel, .discovering, .connecting, .stopping: return "hourglass"
        case .idle: return "circle"
        }
    }

    private var phaseColor: Color {
        switch appModel.deviceSession.phase {
        case .active: return .green
        case .failed: return .red
        case .openingTunnel, .discovering, .connecting, .stopping: return .orange
        case .idle: return .secondary
        }
    }

    private func tunnelStatusText(_ status: LocalTunnelController.Status) -> String {
        switch status {
        case .unavailable: return "当前版本不含隧道扩展"
        case .notConfigured: return "未配置"
        case .disconnected: return "已停止"
        case .connecting: return "正在启动…"
        case .connected: return "运行中"
        case .disconnecting: return "正在停止…"
        case .failed(let message): return message
        }
    }

    private func tunnelStatusColor(_ status: LocalTunnelController.Status) -> Color {
        switch status {
        case .connected: return .green
        case .failed: return .red
        default: return .secondary
        }
    }

    private var diagnosticsText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let tunnelText = tunnelController.map { tunnelStatusText($0.status) } ?? "读取中"
        return [
            "xixi \(version) (\(build))",
            "系统：\(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Bundle：\(Bundle.main.bundleIdentifier ?? "未知")",
            "CVE-2026-114015 受影响：\(WlocCompatibility.isVulnerable ? "是" : "否（已修复）")",
            "隧道扩展：\(LocalTunnelController.isBundled ? "已内置" : "缺失")",
            "WLOC 可用：\(appModel.wlocAvailable ? "是" : "否")",
            "本机隧道：\(tunnelText)",
            "位置阶段：\(phaseText)",
            "模拟位置确认：\(appModel.deviceSession.wlocLocationConfirmed ? "是" : "否")",
            "真实定位恢复中：\(appModel.deviceSession.wlocRestoringRealLocation ? "是" : "否")",
            "真实定位需刷新：\(appModel.deviceSession.wlocNeedsRestoreRefresh ? "是" : "否")",
        ].joined(separator: "\n")
    }
}
