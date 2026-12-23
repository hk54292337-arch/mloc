import SwiftUI

@main
struct RoamControlApp: App {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var appModel = AppModel.shared

    init() {
        // 后台持续任务的启动处理必须在启动完成前注册。
        LocationRefreshRunner.registerLaunchHandler()
    }

    var body: some Scene {
        WindowGroup {
            LicensedRootView {
                Group {
                    if appModel.hasCompletedOnboarding || shouldBypassOnboarding {
                        HomeView(showSettingsInitially: shouldShowSettingsInitially)
                            .transition(.opacity)
                    } else {
                        OnboardingView()
                            .transition(.opacity)
                    }
                }
            }
                .environment(appModel)
                // 全局金色强调（按钮等）。AccentColor 资产留空＝系统默认，
                // 让 Map 里「我的位置」蓝点保持原生蓝（见 HomeView 的 .tint(.blue)）。
                .tint(WlocPalette.accent)
                .preferredColorScheme(preferredColorScheme)
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 0.25),
                    value: appModel.hasCompletedOnboarding
                )
                .onOpenURL { url in
                    appModel.handleOpenURL(url)
                }
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active else { return }
                    appModel.appBecameActive()
                }
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch appModel.appearance {
        case .automatic: nil
        case .light: .light
        case .dark: .dark
        }
    }

    private var shouldBypassOnboarding: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--skip-onboarding")
            || shouldShowSettingsInitially
#else
        false
#endif
    }

    private var shouldShowSettingsInitially: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--show-settings")
#else
        false
#endif
    }
}
