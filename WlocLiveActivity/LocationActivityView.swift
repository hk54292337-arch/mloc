import ActivityKit
import SwiftUI
import WidgetKit

@main
struct WlocLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        LocationLiveActivity()
    }
}

struct LocationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LocationActivityAttributes.self) { context in
            // 锁屏：整张方案 E 卡片。颜色用语义色，跟随系统深浅。
            Group {
                if context.state.refreshGuideStep != nil {
                    RefreshGuideCard(state: context.state)
                } else {
                    SimulationCard(state: context.state, startedAt: context.attributes.startedAt)
                }
            }
            .padding(16)
            .activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { context in
            // 展开态整块放 .bottom：leading/trailing 贴着摄像头、center 在摄像头下方，
            // 放那里会上下错开排不成一行。整块塞 bottom，版式和锁屏一模一样。
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    Group {
                        if context.state.refreshGuideStep != nil {
                            RefreshGuideCard(state: context.state)
                        } else {
                            SimulationCard(state: context.state, startedAt: context.attributes.startedAt)
                        }
                    }
                    .padding(.bottom, 8) // 躲开展开态底部圆角对最后一行的裁切
                }
            } compactLeading: {
                CompactIcon(state: context.state)
            } compactTrailing: {
                CompactTrailing(state: context.state, startedAt: context.attributes.startedAt)
            } minimal: {
                CompactIcon(state: context.state)
            }
            .keylineTint(tintColor(context.state.tintToken))
        }
    }
}

// MARK: - 定位服务刷新引导卡片（灵动岛展开态 / 锁屏）

private struct RefreshGuideCard: View {
    let state: LocationActivityAttributes.ContentState

    private var step: Int { state.refreshGuideStep ?? 1 }
    private var tint: Color { tintColor(state.tintToken) }
    private var headline: String {
        state.refreshGuideHeadline ?? state.title
    }
    private var subtitle: String {
        state.refreshGuideSubtitle ?? state.place
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                RoundIcon(
                    systemName: state.modeIcon.isEmpty ? "power" : state.modeIcon,
                    fill: tint
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text("xixi · 定位服务刷新")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(headline)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if let countdown = state.refreshGuideCountdown, countdown > 0 {
                    Text("\(countdown)")
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                }
            }

            if step >= 1, step <= 3 {
                HStack(spacing: 6) {
                    ForEach(1...3, id: \.self) { index in
                        Capsule()
                            .fill(index <= step ? tint : Color.secondary.opacity(0.22))
                            .frame(height: 4)
                    }
                }
            }

            if state.hasProgress {
                ProgressView(value: state.progress, total: 1)
                    .tint(tint)
            }

            if step == 1 || step == 5 {
                Link(destination: URL(string: "prefs:root=Privacy&path=LOCATION")!) {
                    HStack(spacing: 4) {
                        Image(systemName: "gearshape.fill")
                        Text(step == 1 ? "去设置刷新定位" : "重试刷新")
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
                    .background(tint.opacity(0.18), in: Capsule())
                    .foregroundStyle(tint)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 卡片本体（锁屏与灵动岛展开态共用）

private struct SimulationCard: View {
    let state: LocationActivityAttributes.ContentState
    let startedAt: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                RoundIcon(
                    systemName: state.modeIcon.isEmpty ? "mappin.and.ellipse" : state.modeIcon,
                    fill: tintColor(state.tintToken)
                )

                VStack(alignment: .leading, spacing: 1) {
                    Text(state.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(state.place.isEmpty ? state.coordinateText : state.place)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                // 苹果没给「点卡片本体」的钩子，能交互的只有按钮。恢复是独立圆形命中区，
                // 不夹在文字里，锁屏上也点得中。用 URL 复用主应用入口（会切前台）。
                Link(destination: URL(string: "roamcontrol://restore")!) {
                    RoundIcon(systemName: "location.slash.fill", fill: tintColor(state.restoreTintToken))
                }
            }

            // 走路线时进度条顶替分隔线：同一道横线多带一份信息，岛也不会因此变高。
            if state.hasProgress {
                ProgressView(value: state.progress, total: 1)
                    .tint(tintColor(state.tintToken))
            } else {
                Rectangle()
                    .fill(.secondary.opacity(0.3))
                    .frame(maxWidth: .infinity)
                    .frame(height: 0.5)
            }

            HStack(spacing: 4) {
                Text(state.footnote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("已持续")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(startedAt, style: .timer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 52, alignment: .trailing)
            }
            .padding(.horizontal, 4)
        }
        .frame(maxWidth: .infinity)
    }
}

/// 实心圆底 + 白图标。淡色底配彩图标在黑岛上糊成一团，实心才立得住。
private struct RoundIcon: View {
    let systemName: String
    let fill: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(fill)
                .frame(width: 36, height: 36)
            Image(systemName: systemName)
                .font(.subheadline)
                .foregroundStyle(.white)
        }
        .frame(width: 36, height: 36)
    }
}

// MARK: - 灵动岛收起态

private struct CompactIcon: View {
    let state: LocationActivityAttributes.ContentState

    var body: some View {
        if state.compactIcon.isEmpty {
            Text(" ").font(.caption2)
        } else if state.compactIconIsEmoji {
            Text(state.compactIcon).font(.caption)
        } else {
            Image(systemName: state.compactIcon)
                .foregroundStyle(tintColor(state.tintToken))
        }
    }
}

private struct CompactTrailing: View {
    let state: LocationActivityAttributes.ContentState
    let startedAt: Date

    var body: some View {
        if state.compactTimer {
            Text(startedAt, style: .timer)
                .font(.footnote)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(width: 54, alignment: .trailing)
        } else if state.compactText.isEmpty {
            Text(" ").font(.caption2)
        } else {
            Text(state.compactText)
                .font(.caption.weight(.medium))
                .foregroundStyle(tintColor(state.tintToken))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }
}

// MARK: - 颜色 token/hex → Color

/// 主色取值（预设 token 或自定义 hex）→ Color。解析逻辑与 app 共用一份，见
/// `Shared/TintPalette`；扩展读不到主应用设置，只认算好塞进状态里的字符串。
func tintColor(_ token: String) -> Color {
    TintPalette.color(for: token)
}
