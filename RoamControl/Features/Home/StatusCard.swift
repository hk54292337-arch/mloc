import SwiftUI

struct StatusCard: View {
    let state: ConnectionState

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: iconName)
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        switch state {
        case .notConfigured: "未配置"
        case .unsupported: "系统版本不支持"
        case .ready: "就绪"
        case .connecting: "正在连接"
        case .active: "位置会话进行中"
        case .failed: "连接错误"
        }
    }

    private var detail: String {
        switch state {
        case .notConfigured: "当前安装包缺少 WlocTunnel 扩展。"
        case .unsupported: WlocCompatibility.unsupportedMessage
        case .ready: "WLOC MITM 已就绪。"
        case .connecting: "xixi 正在准备本机隧道与 WLOC 代理。"
        case .active: "xixi 正在模拟位置。"
        case .failed(let message): message
        }
    }

    private var iconName: String {
        switch state {
        case .notConfigured: "circle.dashed"
        case .unsupported: "xmark.circle"
        case .ready: "checkmark.circle.fill"
        case .connecting: "arrow.triangle.2.circlepath"
        case .active: "location.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch state {
        case .notConfigured: .secondary
        case .unsupported: .red
        case .ready: .green
        case .connecting: .blue
        case .active: .wlocAccentDeep
        case .failed: .red
        }
    }
}
