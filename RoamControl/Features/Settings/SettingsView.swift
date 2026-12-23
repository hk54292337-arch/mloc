import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isReplayingOnboarding = false
    @State private var isConfirmingReset = false
    @State private var resetError: String?
    @State private var expandedGroups: Set<SettingsPanel> = [.device]
    @AppStorage(GlobalPlaceSearch.storageKey) private var globalSearchEndpoint = ""
    @AppStorage(CardStyleSettings.Key.liveActivityEnabled) private var liveActivityEnabled = true
    @AppStorage(WeatherSettings.enabledKey) private var weatherEnabled = true

    var body: some View {
        NavigationStack {
            Form {
                LicenseSettingsSection()

                CollapsibleSection("外观", key: SettingsPanel.appearance, expanded: $expandedGroups) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("主题")
                            .font(.subheadline.weight(.medium))

                        themePicker
                    }
                    .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("地图样式")
                            .font(.subheadline.weight(.medium))

                        mapStylePicker
                    }
                    .padding(.vertical, 4)

                    NavigationLink {
                        DockSettingsView()
                    } label: {
                        Label("侧边栏", systemImage: "sidebar.right")
                    }
                }

                CollapsibleSection("天气", key: SettingsPanel.weather, expanded: $expandedGroups) {
                    Toggle(isOn: $weatherEnabled) {
                        Label("天气角标", systemImage: "cloud.sun")
                    }

                    SettingsFootnote("在首页顶部显示当前定位处的天气，长按看详情。模拟时显示模拟位置的天气。数据来自 Open-Meteo，开启后发送位置（约 1 公里精度）。")
                }

                CollapsibleSection("设备", key: SettingsPanel.device, expanded: $expandedGroups) {
                    NavigationLink {
                        ConnectionHealthView()
                            .environment(appModel)
                    } label: {
                        HStack {
                            Label("连接状态", systemImage: "stethoscope")
                            Spacer()
                            Text(connectionSummary)
                                .foregroundStyle(.secondary)
                        }
                    }

                    NavigationLink {
                        WlocLogView()
                    } label: {
                        Label("WLOC 日志", systemImage: "doc.text.magnifyingglass")
                    }

                    if LocalTunnelController.isBundled {
                        NavigationLink {
                            LocalTunnelView()
                        } label: {
                            Label("本机隧道", systemImage: "point.forward.to.point.capsulepath")
                        }
                    }
                }

                CollapsibleSection("位置模拟", key: SettingsPanel.simulation, expanded: $expandedGroups) {
                    Picker(selection: jitterBinding) {
                        ForEach(LocationJitter.availableRadii, id: \.self) { radius in
                            Text(LocationJitter.title(forRadius: radius)).tag(radius)
                        }
                    } label: {
                        Label("位置扰动", systemImage: "dot.radiowaves.left.and.right")
                    }

                    Toggle(isOn: keepAliveBinding) {
                        Label("后台维持移动", systemImage: "waveform")
                    }

                    SettingsFootnote("位置扰动：叠加随机偏移使轨迹接近真机漂移，精确落点时关闭。\n\n后台维持移动：路径模拟与摇杆切后台会暂停；开启后播放静音音频保活，略增耗电。固定位置不受影响。")

                }

                CollapsibleSection("灵动岛与锁屏", key: SettingsPanel.liveActivity, expanded: $expandedGroups) {
                    Toggle(isOn: $liveActivityEnabled) {
                        Label("灵动岛 / 锁屏卡片", systemImage: "lock.iphone")
                    }

                    if liveActivityEnabled {
                        NavigationLink {
                            CardStyleSettingsView()
                        } label: {
                            Label("卡片外观", systemImage: "paintpalette")
                        }
                    }

                    SettingsFootnote("模拟时锁屏与灵动岛显示卡片，提供「恢复真实位置」。关闭后不显示卡片，保活与定位不受影响。")
                }

                CollapsibleSection("隐私", key: SettingsPanel.privacy, expanded: $expandedGroups) {
                    Toggle(
                        "共享匿名使用统计",
                        isOn: anonymousUsageStatisticsBinding
                    )

                    NavigationLink {
                        UsageStatisticsPrivacyView()
                    } label: {
                        Label("共享内容", systemImage: "hand.raised.fill")
                    }

                    SettingsFootnote("可选，默认关闭。用于估算参与安装的活跃度。绝不包含位置、搜索和设备数据。")
                }

                CollapsibleSection("全球搜索服务", key: SettingsPanel.search, expanded: $expandedGroups) {
                    TextField(
                        GlobalPlaceSearch.defaultEndpoint,
                        text: $globalSearchEndpoint
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.callout)

                    Link(destination: URL(string: "https://github.com/ios151/wloc")!) {
                        Label("Worker 源码与部署教程", systemImage: "chevron.left.forwardslash.chevron.right")
                    }

                    if !globalSearchEndpoint.trimmingCharacters(in: .whitespaces).isEmpty {
                        Button("恢复默认地址") {
                            globalSearchEndpoint = ""
                        }
                    }

                    SettingsFootnote("搜索境外地点（搜索框的地球开关）默认走内置服务，上方灰字即默认地址。若搜索频繁失败或请求受限，可照上方链接里的说明自己部署 Worker，再把它的 /api/search 地址填在这里；留空即恢复内置默认。")
                }

                CollapsibleSection("关于", key: SettingsPanel.about, expanded: $expandedGroups) {
                    NavigationLink {
                        AboutRoamControlView()
                    } label: {
                        Label("关于 MLoc", systemImage: "info.circle")
                    }

                    LabeledContent("版本", value: versionText)
                    LabeledContent("构建号", value: buildNumberText)
                    LabeledContent("构建时间", value: buildDateText)
                    LabeledContent("应用标识", value: bundleIdentifierText)
                        .textSelection(.enabled)

                    Button {
                        isReplayingOnboarding = true
                    } label: {
                        Label("重看介绍", systemImage: "sparkles")
                    }
                    .foregroundStyle(.primary)

                    Button("重置 MLoc", role: .destructive) {
                        isConfirmingReset = true
                    }

                    SettingsFootnote("此操作会清除本地收藏、历史和应用设置，并重新显示引导流程。")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(preferredColorScheme)
        .fullScreenCover(isPresented: $isReplayingOnboarding) {
            OnboardingView(isReplay: true)
                .environment(appModel)
        }
        .confirmationDialog(
            "确定重置 MLoc？",
            isPresented: $isConfirmingReset,
            titleVisibility: .visible
        ) {
            Button("重置应用", role: .destructive) {
                Task { await resetApp() }
            }
        } message: {
            Text("你的本地收藏、历史和设置将被移除，你将返回欢迎界面。")
        }
        .alert("重置未能完成", isPresented: isShowingResetError) {
            Button("好", role: .cancel) {
                resetError = nil
            }
        } message: {
            Text(resetError ?? "请重试。")
        }
    }

    private var connectionSummary: String {
        appModel.wlocAvailable ? "WLOC 可用" : connectionLabel
    }

    private var connectionLabel: String {
        switch appModel.connectionState {
        case .notConfigured: "缺少隧道扩展"
        case .unsupported: "系统版本不支持"
        case .ready: "就绪"
        case .connecting: "正在连接"
        case .active: "已激活"
        case .failed: "有问题"
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch appModel.appearance {
        case .automatic: nil
        case .light: .light
        case .dark: .dark
        }
    }

    private var appearanceBinding: Binding<AppAppearance> {
        Binding(
            get: { appModel.appearance },
            set: appModel.setAppearance
        )
    }

    @ViewBuilder
    private var themePicker: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Picker("主题", selection: appearanceBinding) {
                ForEach(AppAppearance.allCases) { appearance in
                    Label(appearance.title, systemImage: appearance.systemImage)
                        .tag(appearance)
                }
            }
            .pickerStyle(.menu)
        } else {
            Picker("主题", selection: appearanceBinding) {
                ForEach(AppAppearance.allCases) { appearance in
                    Label(appearance.title, systemImage: appearance.systemImage)
                        .tag(appearance)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    @ViewBuilder
    private var mapStylePicker: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Picker("地图样式", selection: mapStyleBinding) {
                ForEach(MapDisplayStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.menu)
        } else {
            Picker("地图样式", selection: mapStyleBinding) {
                ForEach(MapDisplayStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var jitterBinding: Binding<Double> {
        Binding(
            get: { appModel.locationJitterRadius },
            set: { appModel.setLocationJitterRadius($0) }
        )
    }

    private var keepAliveBinding: Binding<Bool> {
        Binding(
            get: { appModel.keepsAliveInBackground },
            set: { appModel.setKeepsAliveInBackground($0) }
        )
    }

    private var mapStyleBinding: Binding<MapDisplayStyle> {
        Binding(
            get: { appModel.mapDisplayStyle },
            set: appModel.setMapDisplayStyle
        )
    }

    private var anonymousUsageStatisticsBinding: Binding<Bool> {
        Binding(
            get: { appModel.sharesAnonymousUsageStatistics },
            set: appModel.setSharesAnonymousUsageStatistics
        )
    }

    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return version ?? "1.0"
    }

    /// 自签安装会改写应用标识，排查后台任务与扩展问题时需要看它的实际值。
    private var bundleIdentifierText: String {
        Bundle.main.bundleIdentifier ?? "未知"
    }

    private var buildNumberText: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return build ?? "未知"
    }

    private var buildDateText: String {
        if
            let timestamp = Bundle.main.object(
                forInfoDictionaryKey: "RoamControlBuildTimestamp"
            ) as? String,
            let buildDate = ISO8601DateFormatter().date(from: timestamp)
        {
            return buildDate.formatted(date: .abbreviated, time: .shortened)
        }

        guard
            let executableURL = Bundle.main.executableURL,
            let values = try? executableURL.resourceValues(forKeys: [.contentModificationDateKey]),
            let buildDate = values.contentModificationDate
        else { return "未知" }

        return buildDate.formatted(date: .abbreviated, time: .shortened)
    }

    private var isShowingResetError: Binding<Bool> {
        Binding(
            get: { resetError != nil },
            set: { if !$0 { resetError = nil } }
        )
    }

    @MainActor
    private func resetApp() async {
        do {
            try await appModel.resetApp()
            dismiss()
        } catch {
            resetError = error.localizedDescription
        }
    }
}

private enum SettingsPanel: Hashable {
    case appearance, weather, device, simulation, liveActivity, privacy, search, about
}

#Preview {
    SettingsView()
        .environment(AppModel())
}
