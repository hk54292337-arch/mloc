import SwiftUI

struct UsageStatisticsPrivacyView: View {
    var body: some View {
        List {
            Section {
                Label {
                    Text("启用共享后，xixi 仅发送一小组固定的匿名活动计数。")
                } icon: {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(.green)
                }
            }

            Section("已共享") {
                privacyRow("经哈希处理的随机安装标识符", symbol: "number.circle")
                privacyRow("大致事件时间", symbol: "clock")
                privacyRow("应用打开或回到前台", symbol: "app.badge.checkmark")
                privacyRow("应用版本与构建号", symbol: "number")
                privacyRow("介绍已完成", symbol: "sparkles")
                privacyRow("固定位置或移动会话已开始", symbol: "figure.walk")
                privacyRow("已更新当前模拟位置", symbol: "location.fill")
            }

            Section("从不共享") {
                privacyRow("坐标或地点名称", symbol: "mappin.slash")
                privacyRow("搜索、收藏、历史或路线", symbol: "magnifyingglass")
                privacyRow("Apple ID、设备名称或个人信息", symbol: "person.crop.circle.badge.xmark")
                privacyRow("诊断报告", symbol: "doc.text.magnifyingglass")
            }

            Section("存储与控制") {
                Text("本次安装会生成一个随机标识符，并在发送前经过不可逆哈希处理，仅用于估算活跃度。")
                    .foregroundStyle(.secondary)

                Text("关闭共享会立即停止新的上报并移除标识符，但无法撤回已接收的匿名事件。")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("匿名统计")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func privacyRow(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
    }
}

#Preview {
    NavigationStack {
        UsageStatisticsPrivacyView()
    }
}
