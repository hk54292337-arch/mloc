import SwiftUI

struct AboutRoamControlView: View {
    @State private var expandedSections: Set<AboutSection> = [.acknowledgements, .disclaimer]

    var body: some View {
        List {
            appSummary

            CollapsibleSection("开源致谢", key: AboutSection.acknowledgements, expanded: $expandedSections) {
                VStack(alignment: .leading, spacing: 10) {
                    Link("MLoc（上游开源项目）", destination: URL(string: "https://github.com/huami1314/mloc")!)

                    Text("xixi 基于开源项目 MLoc（AGPL-3.0）、wloc-ios 与 Roam Control（MIT）二次修改。本项目遵循 AGPL-3.0 发布，感谢各上游作者的工作。")
                        .fixedSize(horizontal: false, vertical: true)

                    Link("wloc-ios（直接上游）", destination: URL(string: "https://github.com/ios151/wloc-ios-source")!)

                    Link("Roam Control（原始项目）", destination: URL(string: "https://github.com/seanhowarthdev/Roam-Control")!)

                    Text("本机隧道基于 LocalDevVPN 的 PacketTunnelProvider 实现（StosVPN License，Copyright (c) 2025 SideStore Team，原作者 Stossy11）。")
                        .fixedSize(horizontal: false, vertical: true)

                    Link("LocalDevVPN（隧道实现）", destination: URL(string: "https://github.com/jkcoxson/LocalDevVPN")!)

                    Text("WLOC MITM 的 TLS 证书校验绕过基于 CVE-2026-114015（畸形叶子证书 + 真 Apple 证书链），参考 acheong08 的复现仓库。")
                        .fixedSize(horizontal: false, vertical: true)

                    Link("CVE-2026-114015（WLOC MITM 参考实现）", destination: URL(string: "https://github.com/acheong08/CVE-2026-114015")!)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            }

            CollapsibleSection("免责声明", key: AboutSection.disclaimer, expanded: $expandedSections) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("xixi 仅供在你自己拥有并控制的设备上进行定位相关的开发与测试。")
                        .fixedSize(horizontal: false, vertical: true)

                    Text("位置模拟会影响所有依赖系统定位的应用。在使用导航、紧急呼叫、出行服务或位置共享功能之前，请务必先恢复真实位置。")
                        .fixedSize(horizontal: false, vertical: true)

                    Text("请勿用于误导他人、伪造证据、获取无权使用的服务、规避安全机制，或违反任何第三方服务的规则。使用本工具的一切后果由使用者自行承担。")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            }

            CollapsibleSection("工作原理", key: AboutSection.quickStart, expanded: $expandedSections) {
                stepRow(1, "xixi 通过 WlocTunnel 扩展启动本机隧道，把 gs-loc.apple.com 的 HTTPS 请求交给扩展内的 Go 代理。")
                stepRow(2, "代理发送「畸形叶子证书 + 真 Apple 证书链」通过 CVE-2026-114015 的证书校验，并返回改写后的 WLOC 响应。")
                stepRow(3, "搜索、选择或放置一个位置，点击开始位置模拟即可。")
                stepRow(4, "如果系统缓存了旧定位，App 会在后台自动刷新（iOS 26+ 用系统持续任务，否则用画中画续命），无需操作；停止模拟后也会自动切回真实定位。")

                SettingsFootnote("生效范围：iOS/iPadOS 27.3.1、18.7.13、17.7.12 之前的版本。修复后的系统会拒绝畸形证书链。"
                    + "本机隧道依赖 Network Extension 权限（packet-tunnel-provider / allow-vpn），需要使用具备该权限的证书签名安装。")
            }

            CollapsibleSection("选择位置", key: AboutSection.selection, expanded: $expandedSections) {
                guideRow(
                    "搜索",
                    symbol: "magnifyingglass",
                    text: "按名称查找地点，或输入经纬度。选择结果后会清空搜索框，便于下次查找。"
                )
                guideRow(
                    "点按地图",
                    symbol: "hand.tap",
                    text: "可在地图任意位置放置精确图钉。点按卡片上的关闭按钮即可清除该图钉。"
                )
                guideRow(
                    "收藏与历史",
                    symbol: "list.bullet.rectangle",
                    text: "保存所选地点以便日后快速使用；侧栏可打开收藏与最近使用的位置。"
                )
            }
        }
        .navigationTitle("关于 xixi")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var appSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("xixi")
                .font(.title2.weight(.bold))
            Text("模拟本机定位，供 App 开发与测试使用。仅用于你自己拥有并控制的设备。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("通过本机隧道内的 WLOC MITM 代理（CVE-2026-114015）改写网络定位响应。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    private func stepRow(_ index: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(index)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(.wlocAccentDeep))
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private func guideRow(_ title: String, symbol: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.wlocAccentDeep)
                .frame(width: 26, height: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))

                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title). \(text)")
    }
}

private enum AboutSection: Hashable {
    case acknowledgements, disclaimer, quickStart, selection
}

#Preview {
    NavigationStack {
        AboutRoamControlView()
            .environment(AppModel())
    }
}
