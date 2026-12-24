import SwiftUI
import UIKit

/// 根包装视图：复用 xixi 原有导航与环境，支持首次安装 10 分钟免费体验，到期后呈现同风格 Liquid Glass 授权页
struct LicensedRootView<Content: View>: View {
    @ObservedObject private var licenseManager = LicenseManager.shared
    @Environment(\.scenePhase) private var scenePhase
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        ZStack {
            switch licenseManager.state {
            case .unlocked, .trial:
                content()
                    .transition(.opacity)
            case .checking:
                LicenseGateView(isBootChecking: true)
                    .transition(.opacity)
            case .locked:
                LicenseGateView(isBootChecking: false)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: licenseManager.state.isUnlocked)
        .task {
            await licenseManager.bootstrap()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await licenseManager.revalidateOnForeground() }
            }
        }
    }
}

/// 高度对齐 xixi 1.4 的原生 Liquid Glass 卡密激活页（直接复用 WlocPalette 与 CardSurface）
struct LicenseGateView: View {
    @ObservedObject private var manager = LicenseManager.shared
    @Environment(\.colorScheme) private var colorScheme
    let isBootChecking: Bool

    @State private var codeInput = ""
    @State private var copiedDevice = false
    @FocusState private var isInputFocused: Bool

    private var statusBadgeInfo: (label: String, color: Color, spinning: Bool) {
        if isBootChecking || manager.isSubmitting {
            return ("验证中…", .blue, true)
        }
        if let msg = manager.errorMessage, msg.contains("过期") || msg.contains("结束") {
            return ("已到期", .red, false)
        }
        if manager.errorMessage != nil {
            return ("待处理", .orange, false)
        }
        return ("未激活", .orange, false)
    }

    var body: some View {
        ZStack {
            AmbientMapBackdrop()
                .ignoresSafeArea()
                .onTapGesture { isInputFocused = false }

            VStack(spacing: 0) {
                // 顶部双玻璃胶囊（对齐首页 WeatherBadge + ConnectionBadge）
                topBar
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .frame(maxWidth: 560)

                Spacer(minLength: 24)

                // 中央悬浮卡片（直接复用 xixi 原生 .cardSurface() 圆角 24 系统玻璃）
                mainCard
                    .padding(.horizontal, 16)
                    .frame(maxWidth: 440)

                Spacer(minLength: 24)

                // 底部设备码胶囊（点击一键复制发给客服解绑）
                devicePill
                    .padding(.bottom, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if case .locked(let msg) = manager.state, let msg, manager.errorMessage == nil {
                manager.errorMessage = msg
            }
        }
    }

    private var topBar: some View {
        HStack {
            HStack(spacing: 6) {
                Image(systemName: "location.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WlocPalette.accent)
                Text("xixi")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .frame(minHeight: 40)
            .glassEffect(.regular, in: Capsule())
            .shadow(color: .black.opacity(0.08), radius: 8, y: 3)

            Spacer()

            HStack(spacing: 7) {
                if statusBadgeInfo.spinning {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(WlocPalette.accent)
                } else {
                    Circle()
                        .fill(statusBadgeInfo.color)
                        .frame(width: 8, height: 8)
                }
                Text(statusBadgeInfo.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .frame(minHeight: 40)
            .glassEffect(.regular, in: Capsule())
            .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
        }
    }

    private var mainCard: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.16), WlocPalette.accent.opacity(0.28)]
                                : [Color.white.opacity(0.95), WlocPalette.accent.opacity(0.14)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 58, height: 58)
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(colorScheme == .dark ? 0.25 : 0.85), lineWidth: 0.75)
                    )

                if isBootChecking {
                    ProgressView()
                        .tint(WlocPalette.accent)
                } else {
                    Image(systemName: "key.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(WlocPalette.accent)
                }
            }
            .padding(.top, 2)

            VStack(spacing: 6) {
                Text(isBootChecking ? "正在验证授权" : "输入卡密激活")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)

                Text(isBootChecking
                     ? "正在确认当前设备的授权状态，请稍候"
                     : "一机一码 · 授权仅绑定当前设备")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if !isBootChecking {
                // 输入框：兼容发卡站任意卡密格式，带清空与一键粘贴
                HStack(spacing: 8) {
                    TextField("请输入卡密", text: $codeInput)
                        .font(.system(size: 16, weight: .medium, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        .focused($isInputFocused)
                        .submitLabel(.done)
                        .onSubmit { submit() }

                    if !codeInput.isEmpty {
                        Button {
                            codeInput = ""
                            manager.errorMessage = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        if let text = UIPasteboard.general.string {
                            codeInput = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            manager.errorMessage = nil
                        }
                    } label: {
                        Text("粘贴")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(WlocPalette.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(WlocPalette.accent.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .frame(height: 50)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.72))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(
                            isInputFocused ? WlocPalette.accent.opacity(0.55) : Color.primary.opacity(0.08),
                            lineWidth: isInputFocused ? 1.2 : 0.6
                        )
                )

                if let err = manager.errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                        Text(err)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.red.opacity(0.10))
                    )
                }

                // 主操作按钮（呼应首页「立即刷新」的圆角通栏半透主题色按钮）
                Button(action: submit) {
                    HStack(spacing: 8) {
                        if manager.isSubmitting {
                            ProgressView()
                                .controlSize(.small)
                                .tint(WlocPalette.accent)
                        } else {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                        Text(manager.isSubmitting ? "正在验证…" : "立即激活")
                            .font(.body.weight(.semibold))
                    }
                    .foregroundStyle(WlocPalette.accent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(WlocPalette.accent.opacity(manager.isSubmitting ? 0.09 : 0.14))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(WlocPalette.accent.opacity(0.18), lineWidth: 0.6)
                    )
                }
                .buttonStyle(LicensePressStyle())
                .disabled(manager.isSubmitting)

                if manager.canResumeTrial, let rem = manager.trialRemainingSeconds {
                    Button {
                        manager.resumeTrialIfAvailable()
                    } label: {
                        Text("返回继续免费体验（剩余 \(LicenseManager.formatTrialRemaining(rem))）")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, -2)
                }

                Text("如需换机，请复制下方设备码联系客服解绑")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, -4)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 24)
        .cardSurface()
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.28 : 0.80),
                            Color.blue.opacity(colorScheme == .dark ? 0.16 : 0.20),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
        )
    }

    private var devicePill: some View {
        Button {
            UIPasteboard.general.string = manager.deviceShortID
            copiedDevice = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                copiedDevice = false
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: copiedDevice ? "checkmark" : "iphone")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(copiedDevice ? .green : .secondary)
                Text(copiedDevice
                     ? "已复制设备码 \(manager.deviceShortID)"
                     : "设备码 \(manager.deviceShortID)")
                    .font(.caption.monospaced().weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: Capsule())
            .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
        }
        .buttonStyle(.plain)
    }

    private func submit() {
        isInputFocused = false
        Task {
            await manager.activate(rawCode: codeInput)
        }
    }
}

/// 嵌入 SettingsView 的授权信息栏（区分 10 分钟体验中 与 已激活状态）
struct LicenseSettingsSection: View {
    @ObservedObject private var manager = LicenseManager.shared

    var body: some View {
        Section("授权信息") {
            switch manager.state {
            case .trial:
                LabeledContent("状态", value: "免费体验中")
                if let rem = manager.trialRemainingSeconds {
                    LabeledContent("剩余体验", value: LicenseManager.formatTrialRemaining(rem))
                }
                LabeledContent("设备码", value: manager.deviceShortID)
                    .textSelection(.enabled)
                Button("立即输入卡密激活") {
                    manager.openActivationDuringTrial()
                }
            default:
                LabeledContent("状态", value: "已激活")
                LabeledContent("有效期", value: LicenseManager.formatRemaining(expiresAt: manager.expiresAt))
                LabeledContent("设备码", value: manager.deviceShortID)
                    .textSelection(.enabled)
                Button("重新验证授权") {
                    Task { await manager.manualRevalidate() }
                }
                Button("切换卡密", role: .destructive) {
                    manager.signOutLocal()
                }
            }
        }
    }
}

private struct AmbientMapBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            LinearGradient(
                colors: colorScheme == .dark
                    ? [Color(red: 0.08, green: 0.10, blue: 0.14), Color(red: 0.07, green: 0.13, blue: 0.18)]
                    : [Color(red: 0.96, green: 0.95, blue: 0.92), Color(red: 0.89, green: 0.94, blue: 0.98)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Circle()
                .fill(Color(red: 0.56, green: 0.84, blue: 0.97).opacity(colorScheme == .dark ? 0.14 : 0.42))
                .frame(width: 420, height: 420)
                .blur(radius: 72)
                .offset(x: -110, y: 240)

            Circle()
                .fill(Color(red: 0.74, green: 0.90, blue: 0.69).opacity(colorScheme == .dark ? 0.08 : 0.34))
                .frame(width: 360, height: 360)
                .blur(radius: 68)
                .offset(x: 130, y: -230)

            Circle()
                .fill(WlocPalette.accent.opacity(colorScheme == .dark ? 0.18 : 0.12))
                .frame(width: 320, height: 320)
                .blur(radius: 80)
                .offset(x: 80, y: 110)

            Canvas { ctx, size in
                let stroke = colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035)
                var grid = Path()
                let step: CGFloat = 54
                var x: CGFloat = 0
                while x < size.width {
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x + 28, y: size.height))
                    x += step
                }
                var y: CGFloat = 0
                while y < size.height {
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y - 18))
                    y += step
                }
                ctx.stroke(grid, with: .color(stroke), lineWidth: 1)

                var route = Path()
                route.move(to: CGPoint(x: -10, y: size.height * 0.76))
                route.addCurve(
                    to: CGPoint(x: size.width + 10, y: size.height * 0.24),
                    control1: CGPoint(x: size.width * 0.34, y: size.height * 0.60),
                    control2: CGPoint(x: size.width * 0.62, y: size.height * 0.36)
                )
                ctx.stroke(
                    route,
                    with: .color(WlocPalette.accent.opacity(colorScheme == .dark ? 0.18 : 0.14)),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [6, 8])
                )
            }
        }
    }
}

private struct LicensePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.72), value: configuration.isPressed)
    }
}
