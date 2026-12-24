import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    private static let onboardingKey = "hasCompletedOnboarding"
    private static let favouritesKey = "favouriteLocations"
    private static let historyKey = "locationHistory"
    private static let dismissedResumeLocationKey = "dismissedResumeLocation"
    private static let appearanceKey = "appAppearance"
    private static let mapDisplayStyleKey = "mapDisplayStyle"
    private static let activeSessionRecoveryKey = "activeSessionRecovery"
    private static let anonymousUsageStatisticsKey = "sharesAnonymousUsageStatistics"
    private static let locationJitterRadiusKey = "locationJitterRadius"
    private static let keepsAliveInBackgroundKey = "keepsAliveInBackground"
    private static let lastSeenReleaseKey = "lastSeenReleaseIdentifier"

    private let preferences: UserDefaults

    private(set) var hasCompletedOnboarding: Bool
    private(set) var connectionState: ConnectionState = .notConfigured
    private(set) var selectedTarget: LocationTarget?
    private(set) var favouriteLocations: [LocationTarget]
    private(set) var locationHistory: [LocationTarget]
    private(set) var dismissedResumeLocationID: String?
    private(set) var appearance: AppAppearance
    private(set) var mapDisplayStyle: MapDisplayStyle
    private(set) var sharesAnonymousUsageStatistics: Bool
    private(set) var locationJitterRadius: Double
    private(set) var keepsAliveInBackground: Bool
    private(set) var shouldPresentReleaseNotes = false
    private(set) var interruptedSession: SessionRecoveryRecord?
    private(set) var isRestoringInterruptedSession = false
    private(set) var interruptedSessionError: String?
    /// 从「文件」等 App 分享过来的 GPX 文件地址。首页取走导入后清空。
    var pendingGPXURL: URL?
    /// 快捷指令请求的跑步环线：起点（nil 表示当前位置）与目标公里数。首页取走后清空。
    var pendingLoopRunRequest: LoopRunRequest?

    private var activeSessionRecovery: SessionRecoveryRecord?
    private var lastRecoverySaveDate: Date?
    private var restorationReachedActiveSession = false
    private var pendingSessionAnalyticsEvent: UsageAnalyticsEvent?

    let deviceSession: LocalDeviceSessionCoordinator
    private let usageAnalytics: UsageAnalyticsService

    /// 「快捷指令」的执行环境拿不到 SwiftUI 的环境对象，因此需要一个共享实例。
    /// 应用自身也使用同一个实例，保证指令与界面操作作用于同一份状态。
    static let shared = AppModel()

    init(preferences: UserDefaults = .standard) {
        self.deviceSession = LocalDeviceSessionCoordinator()
        self.usageAnalytics = UsageAnalyticsService(preferences: preferences)
        self.preferences = preferences
        let hasCompletedOnboarding = preferences.bool(forKey: Self.onboardingKey)
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.favouriteLocations = Self.locations(forKey: Self.favouritesKey, in: preferences)
        self.locationHistory = Self.locations(forKey: Self.historyKey, in: preferences)
        self.dismissedResumeLocationID = preferences.string(forKey: Self.dismissedResumeLocationKey)
        self.appearance = AppAppearance(
            rawValue: preferences.string(forKey: Self.appearanceKey) ?? ""
        ) ?? .automatic
        self.mapDisplayStyle = MapDisplayStyle(
            rawValue: preferences.string(forKey: Self.mapDisplayStyleKey) ?? ""
        ) ?? .standard
        self.sharesAnonymousUsageStatistics = Self.initialUsageStatisticsPreference(
            in: preferences
        )
        self.locationJitterRadius = preferences.double(forKey: Self.locationJitterRadiusKey)
        self.keepsAliveInBackground = Self.initialKeepAlivePreference(in: preferences)
        self.interruptedSession = Self.recoveryRecord(in: preferences)

        let seenRelease = preferences.string(forKey: Self.lastSeenReleaseKey)
        self.shouldPresentReleaseNotes = hasCompletedOnboarding
            && seenRelease != ReleaseNotes.current.identifier

        deviceSession.jitterRadiusMetres = locationJitterRadius
        BackgroundKeepAlive.shared.isEnabled = keepsAliveInBackground

        deviceSession.onPhaseChange = { [weak self] phase in
            self?.applyDeviceSessionPhase(phase)
        }

        if hasCompletedOnboarding {
            usageAnalytics.recordActivation(enabled: sharesAnonymousUsageStatistics)
        }

        // 启动清理：上次正常结束（无未收尾记录）就清掉锁屏上残留的实时活动卡——
        // App 被划掉后卡片不随进程消失，会一直显示「位置模拟中」却早已没有会话。
        // 有未收尾记录时留着，那正是提醒你去恢复的那张卡（恢复时 start() 也会先
        // 清旧卡再起新的）。放进 Task 等 init 走完再动。
        if interruptedSession == nil {
            Task { @MainActor in LocationActivityController.shared.stop() }
        }
        connectionState = initialConnectionState
    }

    func chooseTarget(_ target: LocationTarget) {
        selectedTarget = target
        addToHistory(target)
    }

    var resumeLocation: LocationTarget? {
        guard let lastLocation = locationHistory.first else { return nil }
        return lastLocation.id == dismissedResumeLocationID ? nil : lastLocation
    }

    func dismissResumeLocation() {
        guard let lastLocation = locationHistory.first else { return }
        dismissedResumeLocationID = lastLocation.id
        preferences.set(lastLocation.id, forKey: Self.dismissedResumeLocationKey)
    }

    func isFavourite(_ target: LocationTarget) -> Bool {
        favouriteLocations.contains { $0.id == target.id }
    }

    func toggleFavourite(_ target: LocationTarget) {
        if let index = favouriteLocations.firstIndex(where: { $0.id == target.id }) {
            favouriteLocations.remove(at: index)
        } else {
            favouriteLocations.insert(target, at: 0)
        }
        save(favouriteLocations, forKey: Self.favouritesKey)
    }

    func removeFavourite(_ target: LocationTarget) {
        favouriteLocations.removeAll { $0.id == target.id }
        save(favouriteLocations, forKey: Self.favouritesKey)
    }

    func renameFavourite(_ target: LocationTarget, to proposedName: String) {
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            !name.isEmpty,
            let index = favouriteLocations.firstIndex(where: { $0.id == target.id })
        else { return }

        let renamed = LocationTarget(
            name: name,
            subtitle: target.subtitle,
            latitude: target.latitude,
            longitude: target.longitude
        )
        favouriteLocations[index] = renamed
        if selectedTarget?.id == target.id {
            selectedTarget = renamed
        }
        save(favouriteLocations, forKey: Self.favouritesKey)
    }

    func removeFromHistory(_ target: LocationTarget) {
        locationHistory.removeAll { $0.id == target.id }
        save(locationHistory, forKey: Self.historyKey)
    }

    func clearLocationHistory() {
        locationHistory = []
        dismissedResumeLocationID = nil
        preferences.removeObject(forKey: Self.historyKey)
    }

    func clearFavouriteLocations() {
        favouriteLocations = []
        preferences.removeObject(forKey: Self.favouritesKey)
    }

    func setAppearance(_ appearance: AppAppearance) {
        self.appearance = appearance
        preferences.set(appearance.rawValue, forKey: Self.appearanceKey)
    }

    func setMapDisplayStyle(_ style: MapDisplayStyle) {
        mapDisplayStyle = style
        preferences.set(style.rawValue, forKey: Self.mapDisplayStyleKey)
    }

    func markReleaseNotesAsSeen() {
        shouldPresentReleaseNotes = false
        preferences.set(ReleaseNotes.current.identifier, forKey: Self.lastSeenReleaseKey)
    }

    func setKeepsAliveInBackground(_ isOn: Bool) {
        keepsAliveInBackground = isOn
        preferences.set(isOn, forKey: Self.keepsAliveInBackgroundKey)
        BackgroundKeepAlive.shared.isEnabled = isOn
    }

    func setLocationJitterRadius(_ radius: Double) {
        locationJitterRadius = radius
        preferences.set(radius, forKey: Self.locationJitterRadiusKey)
        deviceSession.jitterRadiusMetres = radius
    }

    func setSharesAnonymousUsageStatistics(_ enabled: Bool) {
        sharesAnonymousUsageStatistics = enabled
        preferences.set(enabled, forKey: Self.anonymousUsageStatisticsKey)

        if enabled, hasCompletedOnboarding {
            usageAnalytics.recordActivation(enabled: true)
        } else if !enabled {
            usageAnalytics.revokeLocalIdentity()
        }
    }

    func completeOnboarding() {
        // 新安装用户无需再看更新说明
        preferences.set(ReleaseNotes.current.identifier, forKey: Self.lastSeenReleaseKey)
        shouldPresentReleaseNotes = false
        preferences.set(
            sharesAnonymousUsageStatistics,
            forKey: Self.anonymousUsageStatisticsKey
        )
        preferences.set(true, forKey: Self.onboardingKey)
        hasCompletedOnboarding = true
        usageAnalytics.record(
            .onboardingCompleted,
            enabled: sharesAnonymousUsageStatistics
        )
        usageAnalytics.recordActivation(enabled: sharesAnonymousUsageStatistics)
    }

    func resetApp() async throws {
        deviceSession.reset()

        if let bundleIdentifier = Bundle.main.bundleIdentifier {
            preferences.removePersistentDomain(forName: bundleIdentifier)
        } else {
            preferences.removeObject(forKey: Self.onboardingKey)
        }

        selectedTarget = nil
        favouriteLocations = []
        locationHistory = []
        appearance = .automatic
        mapDisplayStyle = .standard
        sharesAnonymousUsageStatistics = false
        interruptedSession = nil
        activeSessionRecovery = nil
        isRestoringInterruptedSession = false
        interruptedSessionError = nil
        connectionState = initialConnectionState
        hasCompletedOnboarding = false
        usageAnalytics.revokeLocalIdentity()
    }

    /// WLOC MITM 可用条件：安装包带 WlocTunnel 扩展，且系统版本仍在 CVE 修复前。
    var wlocAvailable: Bool {
        LocalTunnelController.isBundled && WlocCompatibility.isVulnerable
    }

    var wlocUnavailableMessage: String {
        if !LocalTunnelController.isBundled {
            return "当前安装包不包含 WlocTunnel 扩展，无法启动 WLOC 本机代理。"
        }
        return WlocCompatibility.unsupportedMessage
    }

    var canStartLocationSession: Bool { wlocAvailable }

    private var initialConnectionState: ConnectionState {
        if !LocalTunnelController.isBundled { return .notConfigured }
        if !WlocCompatibility.isVulnerable { return .unsupported }
        return .ready
    }

    /// 记录跑步环线起点到历史（供 HomeView 在开跑时调用）。
    func recordLoopRunStart(_ target: LocationTarget) {
        addToHistory(target)
    }

    /// 快捷指令请求一次跑步环线（首页取走后清空）。
    func requestLoopRun(from target: LocationTarget?, kilometres: Double) {
        pendingLoopRunRequest = LoopRunRequest(target: target, kilometres: kilometres)
    }

    func clearPendingLoopRunRequest() {
        pendingLoopRunRequest = nil
    }

    /// WLOC MITM 路径：通过本机隧道 + Go 代理设置模拟位置。
    func startVirtualLocationSession(at target: LocationTarget) {
        guard wlocAvailable else {
            connectionState = LocalTunnelController.isBundled ? .unsupported : .notConfigured
            return
        }
        selectedTarget = target
        addToHistory(target)
        switch deviceSession.updateLocation(target) {
        case .updated, .failed:
            return
        case .unavailable:
            break
        }
        deviceSession.startVirtual(target: target)
    }

    func startLocationSession(at target: LocationTarget) async {
        await startLocationSession(
            at: target,
            selectedTarget: target,
            historyTarget: target,
            recovery: .fixed(at: target)
        )
    }

    func startWalkingLocationSession(
        at initialTarget: LocationTarget,
        destination: LocationTarget,
        paceMetresPerSecond: Double,
        mode: MovementMode
    ) async {
        await startLocationSession(
            at: initialTarget,
            selectedTarget: destination,
            historyTarget: destination,
            recovery: .walking(
                from: initialTarget,
                to: destination,
                paceMetresPerSecond: paceMetresPerSecond,
                mode: mode
            )
        )
    }

    private func startLocationSession(
        at deviceTarget: LocationTarget,
        selectedTarget: LocationTarget,
        historyTarget: LocationTarget,
        recovery: SessionRecoveryRecord
    ) async {
        guard wlocAvailable else {
            connectionState = LocalTunnelController.isBundled ? .unsupported : .notConfigured
            return
        }
        self.selectedTarget = selectedTarget
        dismissInterruptedSessionRecovery()
        activeSessionRecovery = recovery
        lastRecoverySaveDate = nil
        dismissedResumeLocationID = nil
        preferences.removeObject(forKey: Self.dismissedResumeLocationKey)
        addToHistory(historyTarget)
        switch deviceSession.updateLocation(deviceTarget) {
        case .updated:
            usageAnalytics.record(
                .activeLocationUpdated,
                enabled: sharesAnonymousUsageStatistics
            )
            return
        case .failed:
            return
        case .unavailable:
            break
        }

        pendingSessionAnalyticsEvent = recovery.kind == .walkingRoute
            ? .walkingStarted
            : .fixedLocationStarted
        deviceSession.startVirtual(target: deviceTarget)
    }

    func restoreRealLocationFromInterruptedSession() async {
        guard let recovery = interruptedSession else { return }
        guard wlocAvailable else {
            interruptedSessionError = wlocUnavailableMessage
            return
        }
        interruptedSessionError = nil
        isRestoringInterruptedSession = true
        restorationReachedActiveSession = false
        pendingSessionAnalyticsEvent = nil
        switch deviceSession.updateLocation(recovery.lastReportedLocation) {
        case .updated:
            restorationReachedActiveSession = true
            return
        case .failed:
            isRestoringInterruptedSession = false
            return
        case .unavailable:
            break
        }
        deviceSession.startVirtual(target: recovery.lastReportedLocation)
    }

    func cancelInterruptedSessionRestoration() {
        guard isRestoringInterruptedSession else { return }
        deviceSession.stop()
    }

    func completeInterruptedSessionRestorationAfterMobileData() {
        guard isRestoringInterruptedSession, restorationReachedActiveSession else { return }
        deviceSession.stop()
    }

    func dismissInterruptedSessionRecovery() {
        interruptedSession = nil
        interruptedSessionError = nil
        preferences.removeObject(forKey: Self.activeSessionRecoveryKey)
    }

    func stopLocationSession() {
        deviceSession.stop()
    }

    // MARK: - 外部入口（URL Scheme 与快捷指令）

    /// 从界面之外设置的位置，需要让地图跟着聚焦过去，否则用户跳回来看不出改到了哪。
    private(set) var pendingFocusTarget: LocationTarget?

    func clearPendingFocusTarget() {
        pendingFocusTarget = nil
    }

    /// 供 URL Scheme 与快捷指令使用：设置位置，并请求界面聚焦到该点。
    func startLocationSessionFromExternalEntry(at target: LocationTarget) async {
        pendingFocusTarget = target
        guard wlocAvailable else {
            externalEntryError = wlocUnavailableMessage
            return
        }
        startVirtualLocationSession(at: target)
    }

    /// 打开收藏选择器的请求。URL Scheme 是单向的，取不回列表，
    /// 因此改为把选择这一步交还给应用界面。
    private(set) var shouldPresentFavourites = false
    /// 外部入口失败时的提示。静默失败会让用户完全不知道发生了什么。
    private(set) var externalEntryError: String?

    func dismissFavouritesRequest() {
        shouldPresentFavourites = false
    }

    func clearExternalEntryError() {
        externalEntryError = nil
    }

    /// 支持以下地址：
    /// - `roamcontrol://simulate?favourite=公司`
    /// - `roamcontrol://simulate?q=39.9042,116.4074&name=公司`
    /// - `roamcontrol://simulate?lat=39.9042&lon=116.4074&datum=wgs84`
    /// - `roamcontrol://simulate?url=<地图分享链接或含链接的整段文本>`
    /// - `roamcontrol://restore`
    /// - `roamcontrol://favourites`
    /// URL Scheme 不受自签改写 Bundle ID 的影响，因此基于它的快捷指令可以直接分发。
    func handleOpenURL(_ url: URL) {
        // 「文件」或其他 App 分享的 GPX 是文件地址；导入需要界面上下文，交给首页处理。
        if url.isFileURL {
            pendingGPXURL = url
            return
        }
        guard url.scheme?.lowercased() == "roamcontrol" else { return }

        switch url.host?.lowercased() {
        case "simulate":
            handleSimulateURL(url)
        case "restore":
            handleRestoreURL()
        case "favourites", "favorites":
            externalEntryError = nil
            shouldPresentFavourites = true
        default:
            break
        }
    }

    private func handleSimulateURL(_ url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return
        }
        let items = components.queryItems ?? []
        externalEntryError = nil

        // 按收藏名定位。URL Scheme 取不回列表，但快捷指令可以把名字写在自己的菜单里
        // 再发过来，这样「选哪个」仍发生在快捷指令内，不必跳进应用再点一次。
        if
            let requested = Self.queryValue(["favourite", "favorite", "fav"], in: items)
                ?? Self.favouriteName(inRawURL: url)
        {
            selectFavourite(named: requested)
            return
        }

        // 先按明确给出的坐标处理；给的是链接或整段文本时才去解析。
        if let target = Self.locationTarget(from: items) {
            beginExternalSession(at: target)
            return
        }

        let candidates = ["url", "link", "text", "q", "address"]
        let parameterText = candidates
            .compactMap { name in
                items.first(where: { $0.name.lowercased() == name })?.value
            }
            .first(where: { !$0.isEmpty })

        // 兜底：参数为空或被截断时，直接在整个地址里找坐标。
        // 快捷指令那侧的编码链条一旦出问题，参数会丢，但链接内容往往还在地址里。
        guard let text = parameterText else {
            let decoded = url.absoluteString.removingPercentEncoding ?? url.absoluteString
            if let hit = MapLinkParser.extractCoordinate(from: decoded) {
                beginExternalSession(at: Self.locationTarget(
                    latitude: hit.latitude,
                    longitude: hit.longitude,
                    name: hit.name,
                    datum: hit.datum
                ))
                return
            }
            externalEntryError = "链接里没有可用的坐标。"
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let hit = await MapLinkParser.parse(text) else {
                self.externalEntryError = "无法从这段内容里识别坐标。支持苹果地图与高德的分享链接，或直接给出「纬度,经度」。"
                return
            }
            let target = Self.locationTarget(
                latitude: hit.latitude,
                longitude: hit.longitude,
                name: hit.name,
                datum: hit.datum
            )
            self.beginExternalSession(at: target)
        }
    }

    /// 兜底：收藏名多为中文，快捷指令那侧的编码链条一旦出问题，queryItems 就取不到值，
    /// 但名字往往还留在原始地址里。与坐标那条兜底同一个道理。
    private static func favouriteName(inRawURL url: URL) -> String? {
        let raw = url.absoluteString
        let decoded = raw.removingPercentEncoding ?? raw
        let keys = ["favourite=", "favorite=", "fav="]
        guard
            let range = keys.lazy
                .compactMap({ decoded.range(of: $0, options: .caseInsensitive) })
                .first
        else { return nil }

        let name = decoded[range.upperBound...]
            .prefix(while: { $0 != "&" })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// 名字由快捷指令里的手写文本给出，容许大小写、音调、全半角与首尾空格的差异；
    /// 完全对不上时再退一步做包含匹配，省去为长地名反复核对全称。
    private func selectFavourite(named requested: String) {
        let needle = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        let options: String.CompareOptions = [
            .caseInsensitive,
            .diacriticInsensitive,
            .widthInsensitive
        ]

        let exact = favouriteLocations.first {
            $0.name.compare(needle, options: options) == .orderedSame
        }
        let fuzzy = favouriteLocations.first {
            !needle.isEmpty && $0.name.range(of: needle, options: options) != nil
        }

        guard let match = exact ?? fuzzy else {
            externalEntryError = Self.favouriteNotFoundMessage(needle, among: favouriteLocations)
            return
        }
        beginExternalSession(at: match)
    }

    /// 名字对不上时把现有收藏一并列出，比只报错省一次回应用翻查。
    private static func favouriteNotFoundMessage(
        _ requested: String,
        among favourites: [LocationTarget]
    ) -> String {
        guard !favourites.isEmpty else {
            return "收藏还是空的。先在 xixi 里收藏几个地点，再用快捷指令按名字调用。"
        }
        let shown = 12
        let names = favourites.prefix(shown).map { "「\($0.name)」" }.joined(separator: "、")
        let more = favourites.count > shown ? "，共 \(favourites.count) 个" : ""
        return "收藏里没有「\(requested)」。当前收藏：\(names)\(more)"
    }

    private func beginExternalSession(at target: LocationTarget) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.canStartLocationSession else {
                self.externalEntryError = self.wlocUnavailableMessage
                return
            }
            await self.startLocationSessionFromExternalEntry(at: target)
        }
    }

    private func handleRestoreURL() {
        guard interruptedSession == nil else {
            Task { @MainActor [weak self] in
                await self?.restoreRealLocationFromInterruptedSession()
            }
            return
        }
        stopLocationSession()
    }

    /// 取第一个有值的同义参数名。地图应用与快捷指令给出的键名不统一，逐个试过为止。
    private static func queryValue(_ names: [String], in items: [URLQueryItem]) -> String? {
        for name in names {
            if
                let match = items.first(where: { $0.name.lowercased() == name })?.value,
                !match.isEmpty
            {
                return match
            }
        }
        return nil
    }

    private static func locationTarget(from items: [URLQueryItem]) -> LocationTarget? {
        func value(_ names: String...) -> String? {
            queryValue(names, in: items)
        }

        var latitude: Double?
        var longitude: Double?

        // 形式一：q=39.9042,116.4074
        // 快捷指令里只需拼一个变量，省掉拆分文本的步骤。
        if let combined = value("q", "coord", "coordinate", "coordinates") {
            let parts = combined
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 {
                latitude = Double(parts[0])
                longitude = Double(parts[1])
            }
        }

        // 形式二：lat=..&lon=..，部分输入法与地图应用会输出逗号小数。
        if latitude == nil || longitude == nil {
            func decimal(_ text: String) -> Double? {
                Double(text.replacingOccurrences(of: ",", with: "."))
            }
            latitude = value("lat", "latitude").flatMap(decimal)
            longitude = value("lon", "lng", "long", "longitude").flatMap(decimal)
        }

        guard
            let latitude,
            let longitude,
            (-90.0...90.0).contains(latitude),
            (-180.0...180.0).contains(longitude)
        else { return nil }

        return locationTarget(
            latitude: latitude,
            longitude: longitude,
            name: value("name"),
            datum: CoordinateDatum(parameter: value("datum", "coordsys", "crs")) ?? .gcj02
        )
    }

    /// 下发前会统一按 GCJ-02 换算一次。若来源本就是真实坐标，这里先反向补偿，
    /// 否则会被二次偏移数百米。
    private static func locationTarget(
        latitude: Double,
        longitude: Double,
        name: String?,
        datum: CoordinateDatum
    ) -> LocationTarget {
        var effectiveLatitude = latitude
        var effectiveLongitude = longitude

        if datum == .wgs84 {
            let compensated = CoordinateConverter.wgs84ToGcj02(
                latitude: latitude,
                longitude: longitude
            )
            effectiveLatitude = compensated.latitude
            effectiveLongitude = compensated.longitude
        }

        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return LocationTarget(
            name: (trimmedName?.isEmpty == false) ? trimmedName! : "来自快捷指令",
            subtitle: String(format: "%.5f, %.5f", latitude, longitude),
            latitude: effectiveLatitude,
            longitude: effectiveLongitude
        )
    }

    func appBecameActive() {
        guard hasCompletedOnboarding else { return }
        usageAnalytics.recordActivation(enabled: sharesAnonymousUsageStatistics)
    }

    private func addToHistory(_ target: LocationTarget) {
        locationHistory.removeAll { $0.id == target.id }
        locationHistory.insert(target, at: 0)
        locationHistory = Array(locationHistory.prefix(30))
        save(locationHistory, forKey: Self.historyKey)
    }

    private func applyDeviceSessionPhase(_ phase: DeviceSessionPhase) {
        switch phase {
        case .idle:
            pendingSessionAnalyticsEvent = nil
            if isRestoringInterruptedSession {
                let didRestore = restorationReachedActiveSession
                isRestoringInterruptedSession = false
                restorationReachedActiveSession = false
                if didRestore {
                    dismissInterruptedSessionRecovery()
                }
            }
            clearActiveSessionRecovery()
            LocationActivityController.shared.stop()
            connectionState = initialConnectionState
        case .openingTunnel, .discovering, .connecting, .stopping:
            connectionState = .connecting
        case .active(let target):
            connectionState = .active
            // 应用被划掉后仍需提醒位置是模拟的，这一步在所有入口上都会走到。
            // 关了实时活动开关时 start 内部直接跳过。移动细节随后由
            // PathSimulationController / JoystickController 的 refresh 补上。
            LocationActivityController.shared.start(liveActivityInput(for: target))
            if let event = pendingSessionAnalyticsEvent {
                usageAnalytics.record(event, enabled: sharesAnonymousUsageStatistics)
                pendingSessionAnalyticsEvent = nil
            }
            if isRestoringInterruptedSession {
                restorationReachedActiveSession = true
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(400))
                    guard let self, self.isRestoringInterruptedSession else { return }
                    self.deviceSession.stop()
                }
            } else {
                persistActiveSessionRecovery(at: target)
            }
        case .failed(let message):
            pendingSessionAnalyticsEvent = nil
            connectionState = .failed(message: message)
            // 会话可能是在运行中失败的（例如下发新坐标被拒），那时锁屏卡片正挂着。
            // 不收掉的话它会一直显示一个已经不存在的模拟位置，而隧道那边已经
            // 随会话结束关掉了。没有活动时 stop() 是空操作。
            LocationActivityController.shared.stop()
            if isRestoringInterruptedSession {
                isRestoringInterruptedSession = false
                restorationReachedActiveSession = false
                interruptedSessionError = message
            } else {
                clearActiveSessionRecovery()
            }
        }
    }

    /// 会话刚变 .active 时的实时活动初始输入。走路线的会话按恢复记录带上移动方式，
    /// 图标一开始就对；精确进度/速度随后由 PathSimulationController.refresh 覆盖。
    /// 定点/摇杆会话 movement 传 nil（摇杆随后自己 refresh 成「摇杆」）。
    private func liveActivityInput(for target: LocationTarget) -> LiveActivityInput {
        var movement: LiveActivityInput.Movement?
        if let recovery = activeSessionRecovery, recovery.isWalkingRoute {
            let mode = recovery.resolvedMode
            let pace = recovery.walkingPaceMetresPerSecond ?? mode.defaultSpeed.metresPerSecond
            movement = LiveActivityInput.Movement(
                modeLabel: mode.title,
                modeIcon: mode.liveActivitySymbolName,
                speedKmh: pace * 3.6,
                travelled: 0,
                total: 0,
                leg: 1,
                paused: false
            )
        }
        return LiveActivityInput(
            placeName: target.name,
            latitude: target.latitude,
            longitude: target.longitude,
            movement: movement
        )
    }

    private func persistActiveSessionRecovery(at target: LocationTarget) {
        guard var recovery = activeSessionRecovery else { return }
        let now = Date.now

        if
            recovery.kind == .walkingRoute,
            let destination = recovery.destination,
            destination.id == target.id,
            // 起点就是终点的闭合路径（跑步环线、首尾相接的 GPX 与手绘）：开局报的第一个位置
            // 也「等于终点」，但那时上一个位置还是起点本身，不是到了。不挡的话，一开跑记录
            // 就被当成「已到达」改成定点，闪退后就没法接着跑了。
            recovery.lastReportedLocation.id != destination.id
        {
            recovery = .fixed(at: destination)
        } else {
            recovery.lastReportedLocation = target
            recovery.updatedAt = now
        }
        activeSessionRecovery = recovery

        let shouldSave = lastRecoverySaveDate == nil
            || now.timeIntervalSince(lastRecoverySaveDate ?? .distantPast) >= 5
            || recovery.kind == .fixedLocation
        guard shouldSave, let data = try? JSONEncoder().encode(recovery) else { return }
        preferences.set(data, forKey: Self.activeSessionRecoveryKey)
        lastRecoverySaveDate = now
    }

    private func clearActiveSessionRecovery() {
        guard activeSessionRecovery != nil else { return }
        activeSessionRecovery = nil
        lastRecoverySaveDate = nil
        preferences.removeObject(forKey: Self.activeSessionRecoveryKey)
    }

    private func save(_ locations: [LocationTarget], forKey key: String) {
        guard let data = try? JSONEncoder().encode(locations) else { return }
        preferences.set(data, forKey: key)
    }

    private static func locations(forKey key: String, in preferences: UserDefaults) -> [LocationTarget] {
        guard
            let data = preferences.data(forKey: key),
            let locations = try? JSONDecoder().decode([LocationTarget].self, from: data)
        else {
            return []
        }
        return locations
    }

    private static func recoveryRecord(in preferences: UserDefaults) -> SessionRecoveryRecord? {
        guard
            let data = preferences.data(forKey: Self.activeSessionRecoveryKey),
            let recovery = try? JSONDecoder().decode(SessionRecoveryRecord.self, from: data)
        else { return nil }
        return recovery
    }

    private static func initialKeepAlivePreference(in preferences: UserDefaults) -> Bool {
        if preferences.object(forKey: Self.keepsAliveInBackgroundKey) != nil {
            return preferences.bool(forKey: Self.keepsAliveInBackgroundKey)
        }

        // 默认开启：关闭后切走应用，路径与摇杆模拟会在数十秒内停止。
        return true
    }

    private static func initialUsageStatisticsPreference(
        in preferences: UserDefaults
    ) -> Bool {
        if preferences.object(forKey: Self.anonymousUsageStatisticsKey) != nil {
            return preferences.bool(forKey: Self.anonymousUsageStatisticsKey)
        }

        // A missing preference is never treated as consent. Existing saved
        // choices continue unchanged when the app is upgraded.
        return false
    }
}

enum ConnectionState: Equatable {
    case notConfigured
    case unsupported
    case ready
    case connecting
    case active
    case failed(message: String)
}

/// 快捷指令请求的跑步环线参数。
struct LoopRunRequest {
    /// 起点；nil 表示使用当前位置。
    var target: LocationTarget?
    /// 目标距离，公里，范围 1–50。
    var kilometres: Double
}
