import MapKit
import SwiftUI
import Translation
import UniformTypeIdentifiers

struct HomeView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mapModel = MapViewModel()
    @State private var routePlanner = RoutePlanner()
    @State private var pathSimulation = PathSimulationController()
    @State private var isShowingSettings: Bool
    @State private var isShowingSavedPlaces = false
    @State private var shouldRefreshRealLocationWhenActive = false
    @State private var visibleMapCamera: MapCamera?
    @State private var isPreparingRecoveredWalk = false
    @State private var recoveredWalkError: String?
    @State private var joystick = JoystickController()
    /// 摇杆浮层相对默认位置的偏移。存在这里而不是浮层内部，
    /// 用户挪开之后再开关一次面板，位置还在原处。
    @State private var joystickOverlayOffset: CGSize = .zero
    /// 全球搜索遇中文时的翻译配置；设置或 invalidate 它会触发下方的 translationTask。
    @State private var translationConfig: TranslationSession.Configuration?
    @State private var drawing = PathDrawingSession()
    /// 跑步环线：选公里数、自动规划一圈回到起点（入口在「更多移动方式」）。
    @State private var loopRun = LoopRunPlanner()
    /// 开跑前用户选的移动方式、速度与往返计划。环线只是临时借用「跑步」，路径收掉时还回去，
    /// 免得之后别的路线默认变成「跑步 + 上次的环线配速」。
    @State private var movementBeforeLoopRun: LoopRunMovementSnapshot?
    @State private var isShowingMovementTools = false
    @State private var isImportingGPX = false
    @State private var gpxError: String?
    @State private var isCardCollapsed = false
    /// 手动设的路线起点；nil 时按会话状态自动取（见 effectiveRouteOrigin）。
    @State private var routeOrigin: LocationTarget?
    /// 地球视图：收藏点以标签立在球面上，点一个就沿曲线飞过去。
    @State private var globe = GlobeController()
    /// 正在改备注的收藏（地图卡片、地球标签共用这一个入口）。
    @State private var remarkTarget: LocationTarget?
    @State private var remarkText = ""
    /// 边缘侧栏是否拉开。开关放在这里，选了入口、搜索、进地球时才能统一收起。
    @State private var isDockOpen = false
    /// 天气角标与天气卡：跟着用户当前的定位走，模拟时是模拟的位置，否则是真实位置。
    @State private var weather = WeatherViewModel()
    @State private var isWeatherCardPresented = false
    @AppStorage(WeatherSettings.enabledKey) private var isWeatherEnabled = true
    @FocusState private var isSearchFocused: Bool
    /// 手机倾斜时浮层的视差（只动玻璃层，地图本体不动）。
    @State private var parallax = TiltParallax()

    init(showSettingsInitially: Bool = false) {
        _isShowingSettings = State(initialValue: showSettingsInitially)
    }

    var body: some View {
        // 分段声明：一条很长的修饰符链会超出编译器的类型推断时限，拆开后每段单独推断。
        let screen = ZStack {
            MapReader { proxy in
                Map(position: $mapModel.cameraPosition, interactionModes: mapInteractionModes) {
                    // 备选方案先画、颜色浅；选中的那条随后画，压在它们上面。
                    alternativeRoutePolylines

                    if let route = routePlanner.route {
                        MapPolyline(route)
                            .stroke(Color.wlocAccentDeep, lineWidth: 6)
                    }

                    if drawing.points.count >= 2 {
                        MapPolyline(coordinates: drawing.points)
                            .stroke(.orange, lineWidth: 5)
                    }

                    // 绘制完成后 drawing 会被清空，手绘与 GPX 的折线改由这里画，
                    // 否则路径明明在跑，地图上却什么都看不到。
                    if pathSimulation.pathCoordinates.count >= 2 {
                        MapPolyline(coordinates: pathSimulation.pathCoordinates)
                            .stroke(.orange, lineWidth: 5)
                    }

                    ForEach(Array(drawing.points.enumerated()), id: \.offset) { item in
                        Marker(String(item.offset + 1), coordinate: item.element)
                            .tint(.orange)
                    }

                    if let coordinate = joystick.currentCoordinate {
                        Annotation("摇杆位置", coordinate: coordinate) {
                            Image(systemName: "dpad.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white, .purple)
                                .padding(5)
                                .background(.regularMaterial, in: Circle())
                        }
                    }

                    if shouldShowRealLocation {
                        UserAnnotation()
                    }

                    routeOriginMarker

                    loopRunContent

                    // 环线的起点由它自己的旗子标出（规划时与开跑后都是），这里再放一个蓝图钉就叠在一起了。
                    if !globe.isActive, !loopRun.isActive, !isLoopRunPathLoaded,
                       let target = mapModel.selectedLocation {
                        Marker(target.name, coordinate: target.coordinate)
                            .tint(.wlocAccentDeep)
                    }

                    if let coordinate = pathSimulation.currentCoordinate {
                        Annotation(
                            pathSimulation.mode.annotationTitle,
                            coordinate: coordinate
                        ) {
                            Image(systemName: pathSimulation.mode.annotationSymbolName)
                                .font(.title.weight(.semibold))
                                .foregroundStyle(.white, .green)
                                .padding(4)
                                .background(.regularMaterial, in: Circle())
                                .shadow(color: .black.opacity(0.22), radius: 7, y: 3)
                        }
                    }

                    routeChoiceBubbles

                    globeMarkers
                }
                .roamControlMapStyle(globe.showsGlobeStyle ? .satellite : appModel.mapDisplayStyle)
                // 让「我的位置」蓝点与精度圈保持系统原生蓝，不被 App 金色强调色染色；
                // 自定义标注都各自显式着色，不受这里影响。
                .tint(.blue)
                .mapControls {
                    MapScaleView()
                }
                .onMapCameraChange(frequency: .continuous) { context in
                    // 飞行中镜头是自己一帧一帧写的，不用再读回来：每帧改一次状态，
                    // 整个首页就要跟着重算一遍。飞完由 flyToPin / exitGlobe 补上最终镜头。
                    guard !globe.isFlying else { return }
                    visibleMapCamera = context.camera
                }
                .onTapGesture { point in
                    if isSearchFocused {
                        isSearchFocused = false
                        return
                    }

                    // 地球视图里点地图不选点，只能点标签；镜头还在飞（含界面已交还的最后一段）也不响应。
                    guard !globe.isActive, !globe.isFlying else { return }

                    guard let coordinate = proxy.convert(point, from: .local) else { return }

                    if drawing.isDrawing {
                        drawing.append(coordinate)
                        return
                    }

                    guard !pathSimulation.locksDestination else { return }

                    // 有多条方案时，点在耗时气泡或路线上是在挑路线，不是要换目的地。
                    if let index = routeAlternative(at: point, proxy: proxy) {
                        selectRouteAlternative(at: index)
                        return
                    }

                    Task { await mapModel.selectDroppedPin(at: coordinate) }
                }
            }
            .ignoresSafeArea()
            .overlay { dockShield }

            VStack(spacing: 12) {
                // 顶部只留天气与会话状态；搜索栏挪到了底部，照苹果地图。
                HStack {
                    if isWeatherEnabled, let snapshot = weather.snapshot {
                        WeatherBadge(snapshot: snapshot, onLongPress: showWeatherCard)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                    }

                    // 地球 / 移动方式 / 收藏与历史 / 设置 四个入口已收进屏幕边缘的侧栏（见下方 SideDock）。
                    Spacer()

                    Button {
                        isShowingSettings = true
                    } label: {
                        ConnectionBadge(state: appModel.connectionState)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("打开设置")

                }
                .animation(
                    reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.4, dampingFraction: 0.8),
                    value: isWeatherEnabled && weather.snapshot != nil
                )

            }
            .tiltParallax(parallax)
            .padding(.horizontal, 16)
            .frame(maxWidth: 560)
            .safeAreaPadding(.top)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .globeHidden(globe.isActive)

            // 底部浮层与顶部分离：卡片或建议列表再高，也不会把搜索栏挤出屏幕。
            VStack(spacing: 12) {
                HStack {
                    Spacer()

                    // 罗盘与「我的位置」收在同一粒玻璃胶囊里，照苹果地图
                    MapControlCapsule(
                        heading: normalisedMapHeading,
                        showsCompass: shouldShowMapCompass,
                        showsLocation: canRequestRealLocation,
                        isFindingLocation: mapModel.isFindingRealLocation,
                        reduceMotion: reduceMotion,
                        onResetHeading: resetMapHeading,
                        onShowLocation: showCurrentLocationNorthUp
                    )
                }

                if drawing.isDrawing {
                    drawingToolbar
                } else if loopRun.isActive {
                    loopRunCard
                } else if pathSimulation.hasUsablePath,
                          let destination = pathSimulation.destination ?? routePlanner.destination {
                    // 这里不能再看 routePlanner.route：手绘与 GPX 不产生 MKRoute，
                    // 按它判断会让这两种路径落到下面的选点卡片上，于是点「开始」
                    // 走的是「把位置设到这个点」，中间点位全被跳过。
                    RoutePreviewCard(
                        destination: destination,
                        originName: routePlanner.origin?.name ?? "当前位置",
                        simulation: pathSimulation,
                        isAvailable: isAvailable,
                        routeAlternatives: routePlanner.alternatives,
                        selectedRouteIndex: routePlanner.selectedIndex,
                        onSelectRoute: { selectRouteAlternative(at: $0) },
                        onChangeMode: { newMode in
                            pathSimulation.mode = newMode
                            // 手绘与 GPX 不经过路线规划器，换方式只换速度，不重新规划。
                            guard let target = routePlanner.destination else { return }
                            let origin = routePlanner.origin
                            Task { await previewRoute(to: target, from: origin, mode: newMode) }
                        },
                        onStart: {
                            // 手动起点只管这一趟，走起来后恢复自动取，免得下次预览又跳回去。
                            routeOrigin = nil
                            Task { await pathSimulation.start(using: appModel) }
                        },
                        onTogglePause: pathSimulation.togglePause,
                        onWalkBack: {
                            guard let returnTarget = pathSimulation.prepareReturnTrip() else { return }
                            routePlanner.retargetExistingRoute(to: returnTarget)
                            mapModel.show(returnTarget)
                        },
                        onChooseNewLocation: {
                            pathSimulation.reset()
                            routePlanner.clear()
                            mapModel.clearSelectedLocation()
                        },
                        onStop: {
                            pathSimulation.stop(using: appModel.deviceSession)
                        },
                        onDone: {
                            pathSimulation.reset()
                            routePlanner.clear()
                            mapModel.show(destination)
                        }
                    )
                    .collapsibleCard(isCollapsed: $isCardCollapsed)
                } else if showsSelectionCard {
                    LocationSelectionCard(
                        location: mapModel.selectedLocation,
                        lastLocation: isLocationSessionActive ? nil : appModel.resumeLocation,
                        isFavourite: mapModel.selectedLocation.map(appModel.isFavourite) ?? false,
                        isAvailable: isAvailable,
                        unavailableReason: appModel.wlocUnavailableMessage,
                        sessionPhase: appModel.deviceSession.phase,
                        isPreviewingWalkingRoute: routePlanner.isLoading,
                        isLocatingRouteOrigin: routePlanner.isLocatingOrigin,
                        walkingRouteError: routePlanner.errorMessage ?? unusableRouteMessage,
                        routeOrigin: routeOrigin,
                        routeOriginDistance: routeOriginDistance,
                        movementSummary: movementSummary,
                        wlocConfirmed: appModel.deviceSession.isWlocSessionActive
                            ? appModel.deviceSession.wlocLocationConfirmed
                            : nil,
                        wlocNeedsLocationRefresh: appModel.deviceSession.wlocNeedsLocationRefresh,
                        wlocRestoringRealLocation: appModel.deviceSession.wlocRestoringRealLocation,
                        wlocNeedsRestoreRefresh: appModel.deviceSession.wlocNeedsRestoreRefresh,
                        wlocRealLocationRestoredNotice: appModel.deviceSession.wlocRealLocationRestoredNotice,
                        onToggleFavourite: {
                            guard let target = mapModel.selectedLocation else { return }
                            appModel.toggleFavourite(target)
                        },
                        onEditRemark: {
                            guard let target = mapModel.selectedLocation else { return }
                            beginEditingRemark(target)
                        },
                        onClearSelection: {
                            pathSimulation.reset()
                            routePlanner.clear()
                            mapModel.clearSelectedLocation()
                        },
                        onDismissLast: {
                            appModel.dismissResumeLocation()
                            mapModel.prepareCurrentLocation(recenter: true)
                        },
                        onResumeLast: {
                            guard let target = appModel.resumeLocation else { return }
                            mapModel.show(target)
                            appModel.startVirtualLocationSession(at: target)
                        },
                        onPreviewWalkingRoute: {
                            guard let target = mapModel.selectedLocation else { return }
                            let origin = effectiveRouteOrigin
                            Task { await previewRoute(to: target, from: origin, mode: pathSimulation.mode) }
                        },
                        onSetRouteOrigin: {
                            guard let target = mapModel.selectedLocation else { return }
                            routeOrigin = target
                            pathSimulation.reset()
                            routePlanner.clear()
                            mapModel.clearSelectedLocation()
                        },
                        onClearRouteOrigin: {
                            routeOrigin = nil
                            pathSimulation.reset()
                            routePlanner.clear()
                            if appModel.deviceSession.phase == .idle {
                                mapModel.refreshRealLocationIfNeeded()
                            }
                        },
                        onStart: {
                            guard let target = mapModel.selectedLocation else { return }
                            appModel.startVirtualLocationSession(at: target)
                        },
                        onStop: {
                            appModel.stopLocationSession()
                        },
                        onLaunchLocationRefresh: {
                            appModel.deviceSession.launchWlocLocationRefresh()
                        }
                    )
                    .collapsibleCard(isCollapsed: $isCardCollapsed)
                } else {
                    searchBottomBlock
                }
            }
            .tiltParallax(parallax)
            .padding(.horizontal, 16)
            .frame(maxWidth: 560)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .globeHidden(globe.isActive)

            if joystick.isRunning {
                JoystickOverlay(
                    joystick: joystick,
                    offset: $joystickOverlayOffset,
                    onRecenter: { recenterOnJoystick() },
                    onStop: { joystick.stop(using: appModel.deviceSession) }
                )
                .padding(.trailing, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                .zIndex(8)
            }

            // 搜索、补全、画路径、规划跑步环线时侧栏整个让开，免得挡手（也免得环线面板开着时
            // 又进了手绘、摇杆、地球这些别的模式）；进了地球视图也一并收起。
            // 侧栏设到右侧时会与摇杆浮层重叠，摇杆有 zIndex(8)，始终压在侧栏之上，移动中优先拿触摸。
            SideDock(
                isOpen: $isDockOpen,
                isHidden: isSearchFocused || mapModel.isShowingSuggestions || drawing.isDrawing
                    || loopRun.isActive,
                onSelect: handleDockEntry
            )
            .globeHidden(globe.isActive)

            globeHUD

            if let message = mapModel.errorMessage ?? appModel.externalEntryError {
                VStack {
                    Spacer()
                    HStack(spacing: 6) {
                        Text(message)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(action: dismissErrorBanner) {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭提示")
                    }
                    .padding(.leading, 16)
                    .padding(.trailing, 6)
                    .padding(.vertical, 8)
                    .background(.red, in: Capsule())
                    .padding(.horizontal, 24)
                    .padding(.bottom, 196)
                }
                .transition(.opacity)
                .task(id: message) {
                    // 提示约 6 秒后自动收起；出现新提示时旧任务会被取消，取消后直接返回，
                    // 不能再去收起刚出现的新提示。
                    do {
                        try await Task.sleep(for: .seconds(6))
                    } catch {
                        return
                    }
                    dismissErrorBanner()
                }
            }

            if let recovery = appModel.interruptedSession {
                Color.black.opacity(0.34)
                    .ignoresSafeArea()

                VStack {
                    Spacer()
                    SessionRecoveryView(
                        recovery: recovery,
                        isAvailable: isAvailable,
                        isResuming: isPreparingRecoveredWalk,
                        isRestoring: appModel.isRestoringInterruptedSession,
                        errorMessage: recoveredWalkError ?? appModel.interruptedSessionError,
                        onResume: {
                            resumeInterruptedSession(recovery)
                        },
                        onRestore: {
                            recoveredWalkError = nil
                            pathSimulation.reset()
                            routePlanner.clear()
                            Task { await appModel.restoreRealLocationFromInterruptedSession() }
                        },
                        onAlreadyRestored: {
                            dismissInterruptedSessionRecovery()
                        },
                        onCancel: {
                            if appModel.isRestoringInterruptedSession {
                                appModel.cancelInterruptedSessionRestoration()
                            }
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                .zIndex(9)
            }
        }
        .weatherLayer(
            weather: weather,
            isPresented: $isWeatherCardPresented,
            isEnabled: isWeatherEnabled,
            location: weatherLocation,
            reduceMotion: reduceMotion
        )
        .loopRunLayer(planner: loopRun, mapModel: mapModel)
        .task {
            await LocalTunnelController.shared.prepare()
            if let interruptedLocation = appModel.interruptedSession?.lastReportedLocation {
                mapModel.center(on: interruptedLocation)
            } else if let lastLocation = appModel.resumeLocation {
                mapModel.center(on: lastLocation)
            }
            mapModel.prepareCurrentLocation(
                recenter: appModel.resumeLocation == nil && appModel.interruptedSession == nil
            )
            // 由快捷指令或 URL 冷启动进来时，onChange 已经错过了赋值时机。
            focusPendingTargetIfNeeded()
        }
        let observed = screen
        .onChange(of: appModel.pendingFocusTarget?.id) { _, _ in
            focusPendingTargetIfNeeded()
        }
        .onChange(of: appModel.shouldPresentFavourites) { _, requested in
            guard requested else { return }
            appModel.dismissFavouritesRequest()
            isShowingSavedPlaces = true
        }
        .onChange(of: appModel.externalEntryError) { _, message in
            guard message != nil else { return }
            // 与地图自身的错误提示一致，几秒后自动收起。
            Task {
                try? await Task.sleep(for: .seconds(5))
                appModel.clearExternalEntryError()
            }
        }
        .onChange(of: appModel.deviceSession.phase) { oldPhase, newPhase in
            pathSimulation.handleDeviceSessionPhase(
                newPhase,
                deviceSession: appModel.deviceSession
            )
            joystick.handleDeviceSessionPhase(
                newPhase,
                deviceSession: appModel.deviceSession
            )

            switch newPhase {
            case .openingTunnel, .discovering, .connecting, .active, .stopping:
                mapModel.invalidateRealLocationCache()
                // 新会话开始或正在停止：之前留下的「回中」标记作废，免得会话中途又去找真实位置。
                shouldRefreshRealLocationWhenActive = false
            case .idle, .failed:
                break
            }

            guard oldPhase == .stopping, newPhase == .idle else { return }
            shouldRefreshRealLocationWhenActive = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                guard shouldRefreshRealLocationWhenActive, scenePhase == .active, appModel.deviceSession.phase == .idle else { return }
                shouldRefreshRealLocationWhenActive = false
                mapModel.showRealLocationAfterSession()
            }
        }
        .onChange(of: pathSimulation.pathSourceTitle) { oldTitle, newTitle in
            let loopTitle = SimulatedPath.Source.loopRun.title
            guard oldTitle == loopTitle, newTitle != loopTitle, let saved = movementBeforeLoopRun else { return }
            movementBeforeLoopRun = nil
            // 先换方式再设速度：换方式会把速度重置成该方式的默认档
            pathSimulation.mode = saved.mode
            pathSimulation.speed = saved.speed
            pathSimulation.lapPlan = saved.lapPlan
        }
        .onChange(of: pathSimulation.phase) { _, newPhase in
            if newPhase == .moving {
                routePlanner.keepOnlySelectedAlternative()
            }
            guard newPhase == .arrived else { return }
            continueRouteIfLapsRemain()
        }
        .onChange(of: mapModel.pendingTranslationText) { _, text in
            // 全球搜索遇到中文时，用系统翻译转英文。Configuration 变化触发下方的
            // translationTask；同一实例要重新翻译得先 invalidate。
            guard text != nil else { return }
            if translationConfig == nil {
                translationConfig = TranslationSession.Configuration(
                    source: Locale.Language(identifier: "zh-Hans"),
                    target: Locale.Language(identifier: "en")
                )
            } else {
                translationConfig?.invalidate()
            }
        }
        .translationTask(translationConfig) { session in
            guard let text = mapModel.pendingTranslationText else { return }
            do {
                let response = try await session.translate(text)
                mapModel.finishTranslation(response.targetText)
            } catch {
                // 语言包没装、下载被拒等，退回用原文（中文大概率搜不到，会提示未找到）。
                mapModel.finishTranslation(nil)
            }
        }
        .onChange(of: mapModel.selectedLocation?.id) { _, selectedLocationID in
            // 起点是「我的位置」时先在后台定位，点预览时就不用干等。
            if selectedLocationID != nil, routeOrigin == nil, appModel.deviceSession.phase == .idle {
                mapModel.refreshRealLocationIfNeeded()
            }
            guard !pathSimulation.locksDestination else { return }
            // 手绘与 GPX 不经过 routePlanner，只看它会让这两种路径在用户
            // 另选地点后仍挂在卡片上，成了对不上的僵尸状态。
            guard let destination = pathSimulation.destination ?? routePlanner.destination else { return }
            if destination.id != selectedLocationID {
                pathSimulation.reset()
                routePlanner.clear()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }

            guard shouldRefreshRealLocationWhenActive else { return }
            shouldRefreshRealLocationWhenActive = false
            // 会话还在跑就不回中：此时找真实位置拿不到，只会白等。
            guard appModel.deviceSession.phase == .idle else { return }
            mapModel.showRealLocationAfterSession()
        }
        .onAppear {
            syncParallax()
        }
        .onDisappear {
            parallax.stop()
        }
        .onChange(of: scenePhase) { _, _ in
            syncParallax()
        }
        .onChange(of: reduceMotion) { _, _ in
            syncParallax()
        }
        return observed
        .sheet(isPresented: releaseNotesBinding) {
            WhatsNewSheet(note: ReleaseNotes.current) {
                appModel.markReleaseNotesAsSeen()
            }
        }
        .sheet(isPresented: $isShowingMovementTools) {
            MovementToolsSheet(
                joystick: joystick,
                startTarget: mapModel.selectedLocation ?? appModel.selectedTarget,
                isAvailable: isAvailable,
                isLoopRunAvailable: !pathSimulation.locksDestination && !joystick.isRunning,
                onBeginLoopRun: beginLoopRun,
                onImportGPX: {
                    isShowingMovementTools = false
                    isImportingGPX = true
                },
                onBeginDrawing: {
                    loopRun.close()
                    pathSimulation.reset()
                    routePlanner.clear()
                    drawing.begin()
                }
            )
            .environment(appModel)
        }
        .fileImporter(
            isPresented: $isImportingGPX,
            allowedContentTypes: [.xml, .data],
            allowsMultipleSelection: false
        ) { result in
            handleGPXImport(result)
        }
        .onChange(of: appModel.pendingGPXURL) { _, _ in
            importPendingGPX()
        }
        .onChange(of: appModel.pendingLoopRunRequest != nil) { _, hasRequest in
            guard hasRequest else { return }
            handlePendingLoopRunRequest()
        }
        .onAppear {
            importPendingGPX()
            handlePendingLoopRunRequest()
        }
        .alert("GPX 导入失败", isPresented: gpxErrorBinding) {
            Button("好") { gpxError = nil }
        } message: {
            Text(gpxError ?? "")
        }
        .alert("修改备注", isPresented: remarkBinding) {
            TextField("备注名称（如：公司、家）", text: $remarkText)
            Button("取消", role: .cancel) { remarkTarget = nil }
            Button("保存") { saveRemark() }
                .disabled(remarkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("给这个地点起个好认的名字，比如公司、家。")
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsView()
                .environment(appModel)
        }
        .sheet(isPresented: $isShowingSavedPlaces) {
            SavedPlacesView(
                favourites: appModel.favouriteLocations,
                history: appModel.locationHistory,
                isFavourite: appModel.isFavourite,
                onSelect: { target in
                    guard !pathSimulation.locksDestination else { return }
                    mapModel.show(target)
                },
                onToggleFavourite: appModel.toggleFavourite,
                onDeleteFavourite: appModel.removeFavourite,
                onRenameFavourite: appModel.renameFavourite,
                onDeleteHistory: appModel.removeFromHistory,
                onClearFavourites: appModel.clearFavouriteLocations,
                onClearHistory: appModel.clearLocationHistory
            )
        }
    }

    /// 收起顶部的红色提示（地图错误与外部入口错误一起收）。
    private func dismissErrorBanner() {
        mapModel.errorMessage = nil
        appModel.clearExternalEntryError()
    }

    private var isAvailable: Bool { appModel.wlocAvailable }

    private var shouldShowRealLocation: Bool {
        switch appModel.deviceSession.phase {
        case .active, .stopping:
            false
        case .idle, .openingTunnel, .discovering, .connecting, .failed:
            true
        }
    }

    private var canRequestRealLocation: Bool {
        switch appModel.deviceSession.phase {
        case .idle, .failed:
            true
        case .openingTunnel, .discovering, .connecting, .active, .stopping:
            false
        }
    }

    private var isLocationSessionActive: Bool {
        if case .active = appModel.deviceSession.phase { return true }
        return false
    }

    /// 规划用的起点：手动设的优先；模拟中显式传模拟位置，不让 MapKit 自己去解析当前位置。
    private var effectiveRouteOrigin: LocationTarget? {
        if let routeOrigin { return routeOrigin }
        if case .active(let target) = appModel.deviceSession.phase { return target }
        return nil
    }

    /// 路线点位不足时失败原因只记在模拟器里，选点卡替它显示，否则转一下圈就没了。
    private var unusableRouteMessage: String? {
        guard case .failed(let message) = pathSimulation.phase else { return nil }
        return message
    }

    /// 起点离选中地点多远，显示在选点卡的起点行；「我的位置」还没定到时为 nil。
    private var routeOriginDistance: CLLocationDistance? {
        guard
            let destination = mapModel.selectedLocation,
            let origin = effectiveRouteOrigin?.coordinate ?? mapModel.realLocationCoordinate
        else { return nil }
        return CLLocation(latitude: origin.latitude, longitude: origin.longitude)
            .distance(from: CLLocation(latitude: destination.latitude, longitude: destination.longitude))
    }

    private var normalisedMapHeading: Double {
        guard let heading = visibleMapCamera?.heading else { return 0 }
        let remainder = heading.truncatingRemainder(dividingBy: 360)
        return remainder >= 0 ? remainder : remainder + 360
    }

    /// 底部是否显示选点卡片：选了地点、模拟中、正在选路线起点、或有上次的位置可续用时才出现。
    /// 都没有时，底部只留搜索栏，照苹果地图。
    private var showsSelectionCard: Bool {
        mapModel.selectedLocation != nil
            || isLocationSessionActive
            || routeOrigin != nil
            || appModel.resumeLocation != nil
            || appModel.deviceSession.wlocRestoringRealLocation
            || appModel.deviceSession.wlocNeedsRestoreRefresh
            || appModel.deviceSession.wlocRealLocationRestoredNotice
    }

    /// 底部的搜索栏与补全列表；补全列表浮在搜索栏上面。
    private var searchBottomBlock: some View {
        VStack(spacing: 12) {
            if mapModel.isShowingSuggestions && !pathSimulation.locksDestination {
                // 补全结果常有十余条，不限高会撑满整屏，故限制高度并允许滚动。
                ScrollView {
                    SearchSuggestionsView(
                        suggestions: mapModel.searchSuggestions,
                        onSelect: { suggestion in
                            isSearchFocused = false
                            Task { await mapModel.selectSuggestion(suggestion) }
                        }
                    )
                }
                .frame(maxHeight: 280)
                .scrollBounceBehavior(.basedOnSize)
            }

            MapSearchBar(
                query: Binding(
                    get: { mapModel.searchQuery },
                    set: { mapModel.updateSearchQuery($0) }
                ),
                isFocused: $isSearchFocused,
                isSearching: mapModel.isSearching,
                isGlobal: mapModel.isGlobalSearch,
                onToggleGlobal: { mapModel.toggleGlobalSearch() },
                onSubmit: {
                    Task { await mapModel.search() }
                },
                onClear: mapModel.clearSearch
            )
            .disabled(pathSimulation.locksDestination)
        }
    }

    /// 视差只在前台、且没开「减弱动态效果」时运行，免得后台白耗电。
    private func syncParallax() {
        if reduceMotion || scenePhase != .active {
            parallax.stop()
        } else {
            parallax.start()
        }
    }

    private var shouldShowMapCompass: Bool {
        let heading = normalisedMapHeading
        return min(heading, 360 - heading) > 1
    }

    /// 走到终点后，若往返计划还有剩余趟数就自动折返，继续下一趟。
    ///
    /// 折返要同步三处：模拟器换成反向路径、路线规划器改目的地、地图镜头跟过去。
    /// 少同步一处，界面显示的目的地就会和实际走的方向对不上。
    ///
    /// 这里直接调 `start`，是因为位置会话此刻仍然活着：
    /// 它内部走的是 `updateLocation`，会把 `deviceSession.phase` 换成新的
    /// `.active(target)`，`handleDeviceSessionPhase` 接着把状态推回 `.moving`。
    private func continueRouteIfLapsRemain() {
        guard pathSimulation.wantsAnotherLeg else { return }
        guard let returnTarget = pathSimulation.prepareReturnTrip() else { return }

        routePlanner.retargetExistingRoute(to: returnTarget)
        mapModel.show(returnTarget)
        Task { await pathSimulation.start(using: appModel) }
    }

    // MARK: - 路线方案

    /// 地图点按离路线多近算「点在路线上」，单位为屏幕点。
    /// 折线本身 6pt 宽，而手指落点的误差远大于此，余量给足才点得中。
    private static let routeTapTolerance: CGFloat = 22

    /// 只在还能换路线时展示其余方案：开始移动后它们已被丢弃，
    /// 手绘与 GPX 则根本不经过路线规划器。
    private var showsRouteAlternatives: Bool {
        routePlanner.hasAlternatives
            && pathSimulation.hasUsablePath
            && !pathSimulation.locksDestination
            && !drawing.isDrawing
    }

    private var unselectedRouteAlternatives: [(offset: Int, element: RouteAlternative)] {
        routePlanner.alternatives.enumerated().filter { $0.offset != routePlanner.selectedIndex }
    }

    /// 未选中的方案，画成浅色折线。
    ///
    /// 和下面的气泡一样单独拆出来：地图内容本就很长，再内联两层嵌套闭包，
    /// 它们会并进外层一起做类型推断，容易拖到编译器放弃。
    @MapContentBuilder
    private var alternativeRoutePolylines: some MapContent {
        if showsRouteAlternatives {
            ForEach(unselectedRouteAlternatives, id: \.offset) { item in
                MapPolyline(item.element.route)
                    .stroke(Color.wlocAccentDeep.opacity(0.35), lineWidth: 6)
            }
        }
    }

    /// 每条方案的耗时气泡，按所选速度换算，改速度时跟着变。
    @MapContentBuilder
    private var routeChoiceBubbles: some MapContent {
        if showsRouteAlternatives {
            ForEach(Array(routePlanner.alternatives.enumerated()), id: \.offset) { item in
                Annotation("", coordinate: item.element.labelCoordinate, anchor: .bottom) {
                    RouteChoiceBubble(
                        duration: item.element.durationText(at: pathSimulation.speed),
                        badge: item.element.badge,
                        isSelected: item.offset == routePlanner.selectedIndex,
                        accessibilityText: item.element.accessibilityDescription(
                            number: item.offset + 1,
                            speed: pathSimulation.speed
                        ),
                        action: { selectRouteAlternative(at: item.offset) }
                    )
                }
            }
        }
    }

    /// 手动设的起点画成绿色标记；移动中、手绘与 GPX 时用不上。
    @MapContentBuilder
    private var routeOriginMarker: some MapContent {
        if let origin = routeOrigin,
           !pathSimulation.locksDestination,
           !drawing.isDrawing,
           !loopRun.isActive,
           pathSimulation.pathCoordinates.isEmpty {
            Marker("起点", systemImage: "location.circle.fill", coordinate: origin.coordinate)
                .tint(.green)
        }
    }

    /// 规划去往 `target` 的路线并载入模拟器，所有方案一起框进视野。
    ///
    /// 规划前先清空模拟器里的旧路径。路线卡以「模拟器里有可用路径」为显示条件，
    /// 不清的话，在卡片上换移动方式时，重新规划期间卡片还顶着上一种方式的旧路线；
    /// 新方式要是规划失败，报错又只显示在选点卡上——用户看不到，还能点「开始」
    /// 拿新速度去跑旧路线。清掉之后规划期间回到选点卡，显示「正在规划路线…」
    /// 或失败原因，与改用该显示条件之前的表现一致。
    private func previewRoute(
        to target: LocationTarget,
        from origin: LocationTarget?,
        mode: MovementMode
    ) async {
        pathSimulation.reset()
        let planned: MKRoute?
        if let origin {
            planned = await routePlanner.preview(to: target, from: origin, mode: mode)
        } else {
            planned = await routePlanner.preview(
                to: target,
                locatingOrigin: { await locateRealOrigin() },
                mode: mode
            )
        }
        guard let route = planned else { return }

        pathSimulation.prepare(route: route, destination: target, mode: mode)
        mapModel.show(routePlanner.alternatives.map(\.route))
    }

    /// 「我的位置」作为路线起点：等 wloc 自己把真实位置定到再用。
    private func locateRealOrigin() async -> LocationTarget? {
        guard let coordinate = await mapModel.realLocationForRoute() else { return nil }
        return LocationTarget(
            name: "我的位置",
            subtitle: "",
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
    }

    /// 换一条方案。只换路线本身：移动方式、速度、往返次数都保持不变；
    /// 镜头也不动——几条方案一开始就一起框进来了，切换时再跳一下只会晃眼。
    private func selectRouteAlternative(at index: Int) {
        guard
            !pathSimulation.locksDestination,
            let target = routePlanner.destination,
            let route = routePlanner.selectAlternative(at: index)
        else { return }

        pathSimulation.prepare(route: route, destination: target, mode: pathSimulation.mode)
    }

    /// 点按位置落在哪条方案上，都没落中时返回 nil。先看耗时气泡，再看路线本身。
    ///
    /// 气泡本身是按钮，正常情况下点按由它处理；但地图的点按手势是否也会同时
    /// 收到这一下，取决于系统怎么分配手势，不能指望。这里按气泡的最大尺寸
    /// 再判断一次——两边都触发也只是选中同一条方案，不会被误当成选新地点、
    /// 把整个规划清掉。
    private func routeAlternative(at point: CGPoint, proxy: MapProxy) -> Int? {
        guard showsRouteAlternatives else { return nil }
        let alternatives = routePlanner.alternatives

        // 气泡挨得近时判定框可能互相重叠，取中心离点按处最近的那个，
        // 与按钮自己处理点按时选中的是同一个。
        var hitBubble: (index: Int, distance: CGFloat)?
        for (index, alternative) in alternatives.enumerated() {
            guard let anchor = proxy.convert(alternative.labelCoordinate, to: .local) else { continue }
            let rect = RouteChoiceBubble.hitRect(
                anchoredAt: anchor,
                duration: alternative.durationText(at: pathSimulation.speed),
                badge: alternative.badge
            )
            guard rect.contains(point) else { continue }

            let distance = hypot(point.x - rect.midX, point.y - rect.midY)
            if distance < (hitBubble?.distance ?? .infinity) {
                hitBubble = (index, distance)
            }
        }
        if let hitBubble {
            return hitBubble.index
        }

        // 把屏幕上的容差换算成地图点：取点按处向右偏移容差后的位置，
        // 两点之间的地图点距离就是当前缩放级别下的容差。
        guard
            let tapCoordinate = proxy.convert(point, from: .local),
            let edgeCoordinate = proxy.convert(
                CGPoint(x: point.x + Self.routeTapTolerance, y: point.y),
                from: .local
            )
        else { return nil }

        let tap = MKMapPoint(tapCoordinate)
        let edge = MKMapPoint(edgeCoordinate)
        let tolerance = hypot(edge.x - tap.x, edge.y - tap.y)

        var nearest: (index: Int, distance: Double)?
        for (index, alternative) in alternatives.enumerated() {
            let distance = RouteGeometry.distance(from: tap, to: alternative.points)
            guard distance <= tolerance, distance < (nearest?.distance ?? .infinity) else { continue }
            nearest = (index, distance)
        }
        return nearest?.index
    }

    /// 快捷指令或 URL Scheme 设置位置后，把地图与卡片带到那个点上，
    /// 否则用户跳回应用只看到原来的画面，看不出改到了哪里。
    private func focusPendingTargetIfNeeded() {
        guard let target = appModel.pendingFocusTarget else { return }
        appModel.clearPendingFocusTarget()

        loopRun.close()
        pathSimulation.reset()
        routePlanner.clear()
        isCardCollapsed = false
        mapModel.show(target)
    }

    private func resetMapHeading() {
        guard let camera = visibleMapCamera else { return }
        let northUpCamera = MapCamera(
            centerCoordinate: camera.centerCoordinate,
            distance: camera.distance,
            heading: 0,
            pitch: camera.pitch
        )

        if reduceMotion {
            mapModel.cameraPosition = .camera(northUpCamera)
        } else {
            withAnimation(.easeInOut(duration: 0.3)) {
                mapModel.cameraPosition = .camera(northUpCamera)
            }
        }
    }

    private func showCurrentLocationNorthUp() {
        if reduceMotion {
            mapModel.showCurrentLocation()
        } else {
            withAnimation(.easeInOut(duration: 0.3)) {
                mapModel.showCurrentLocation()
            }
        }
    }

    /// 把镜头拉回摇杆当前位置，保留当前缩放。推着走时镜头不自动跟，走出视野点回中。
    private func recenterOnJoystick() {
        guard let coordinate = joystick.currentCoordinate else { return }
        let distance = visibleMapCamera?.distance ?? 1200
        let camera = MapCamera(centerCoordinate: coordinate, distance: distance, heading: 0, pitch: 0)
        if reduceMotion {
            mapModel.cameraPosition = .camera(camera)
        } else {
            withAnimation(.easeInOut(duration: 0.3)) {
                mapModel.cameraPosition = .camera(camera)
            }
        }
    }

    // MARK: - 修改备注

    private var remarkBinding: Binding<Bool> {
        Binding(
            get: { remarkTarget != nil },
            set: { if !$0 { remarkTarget = nil } }
        )
    }

    private func beginEditingRemark(_ target: LocationTarget) {
        remarkText = target.name
        remarkTarget = target
    }

    /// 改的是收藏的名字；卡片上正选中的同一个点跟着换，不然卡片还显示旧名字。
    private func saveRemark() {
        guard let target = remarkTarget else { return }
        let name = remarkText.trimmingCharacters(in: .whitespacesAndNewlines)
        remarkTarget = nil
        guard !name.isEmpty else { return }

        appModel.renameFavourite(target, to: name)
        mapModel.renameSelectedLocation(id: target.id, to: name)
    }

    /// 当前的移动方式与速度，例如「步行 5.0 km/h」。写在选点卡片的预览按钮上。
    private var movementSummary: String {
        pathSimulation.mode.title + " " + String(format: "%.1f km/h", pathSimulation.speed.kilometresPerHour)
    }

    // MARK: - 地球视图

    /// 镜头飞行中关掉地图手势，免得用户一碰就把动画打断。
    private var mapInteractionModes: MapInteractionModes {
        globe.isFlying ? [] : .all
    }

    private var globePlacements: [GlobePinPlacement] {
        guard globe.isActive else { return [] }
        return GlobePinLayout.placements(for: appModel.favouriteLocations, camera: visibleMapCamera)
    }

    @MapContentBuilder
    private var globeMarkers: some MapContent {
        ForEach(globePlacements) { placement in
            Annotation("", coordinate: placement.target.coordinate, anchor: placement.anchor) {
                GlobePinView(
                    placement: placement,
                    onSelect: { flyToPin(placement.target) },
                    onEditRemark: { beginEditingRemark(placement.target) }
                )
            }
        }

        if globe.isActive, case .active(let target) = appModel.deviceSession.phase {
            Annotation("", coordinate: target.coordinate, anchor: .center) {
                GlobeSimulationMarker()
            }
        }
    }

    /// 浮层始终在视图树里，靠透明度出入，免得插入移除时的转场和地图镜头动画搅在一起。
    private var globeHUD: some View {
        GlobeHUD(
            favouriteCount: appModel.favouriteLocations.count,
            isDestinationLocked: pathSimulation.locksDestination,
            isFlying: globe.isFlying,
            onClose: exitGlobe
        )
        .opacity(globe.isActive ? 1 : 0)
        .allowsHitTesting(globe.isActive)
        .accessibilityHidden(!globe.isActive)
        .animation(.easeInOut(duration: 0.3), value: globe.isActive)
    }

    /// 侧栏展开时盖在地图上的一层透明罩：地图上的第一下碰触（点、拖、捏）只负责把侧栏收起，
    /// 不穿透到地图——免得为了收菜单点一下就选了点、划一下就挪了图。收起之后再点再划才作用在地图上。
    ///
    /// 罩只盖地图这一层（挂在地图的 overlay 上，在搜索栏、卡片、按钮的下面），它们的第一下触摸照常生效；
    /// 早先侧栏自己铺的全屏罩把这些也一并吃掉，才有了「要点两下」。
    /// 用零距离的拖动手势：手指一落下就收，点、划、捏的第一根手指都算；罩上没有按钮，不会吃掉谁的点击。
    @ViewBuilder
    private var dockShield: some View {
        if isDockOpen {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .gesture(DragGesture(minimumDistance: 0).onChanged { _ in closeDockIfOpen() })
                .accessibilityHidden(true)
        }
    }

    /// 把展开着的侧栏收起来。地图上的碰触（见 `dockShield`）与长按天气角标都用它。
    private func closeDockIfOpen() {
        guard isDockOpen else { return }
        withAnimation(SideDock.closeAnimation(reduceMotion: reduceMotion)) {
            isDockOpen = false
        }
    }

    /// 喂给天气的位置（地图坐标）：用户定位到哪里，天气就看哪里。
    /// 位置会话进行中取模拟的位置（走路线、摇杆时它会跟着动，天气每挪出约 5 公里才重查一次）；
    /// 空闲时取真实位置。正在连接、停止中、真实位置还没拿到时没有，天气沿用上一个位置。
    private var weatherLocation: CLLocationCoordinate2D? {
        if case .active(let target) = appModel.deviceSession.phase {
            return target.coordinate
        }
        guard canRequestRealLocation else { return nil }
        return mapModel.realLocationCoordinate
    }

    /// 长按天气角标：弹出天气卡，已拉开的侧栏顺手收起。
    private func showWeatherCard() {
        closeDockIfOpen()
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.38, dampingFraction: 0.82)) {
            isWeatherCardPresented = true
        }
    }

    /// 侧栏里点了某个入口。侧栏自己会先收起，这里只管打开对应的功能。
    private func handleDockEntry(_ entry: DockEntry) {
        switch entry {
        case .globe:
            enterGlobe()
        case .movement:
            isShowingMovementTools = true
        case .saved:
            isShowingSavedPlaces = true
        case .settings:
            isShowingSettings = true
        }
    }

    /// 进入地球视图：先退到能看见整个球的高度。
    /// 用区域取景而不是手填视距，让 MapKit 按屏幕比例自己算，不必猜机型。
    private func enterGlobe() {
        // 上一次降落的最后一段界面已交还但镜头还在飞，此时不能再开一次。
        guard !globe.isActive, !globe.isFlying else { return }
        isSearchFocused = false
        globe.begin(returningTo: visibleMapCamera)

        let region = MKCoordinateRegion(
            center: globeFocusCoordinate(),
            span: MKCoordinateSpan(latitudeDelta: 110, longitudeDelta: 110)
        )
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 1.8)) {
            mapModel.cameraPosition = .region(region)
        }
    }

    /// 退出：沿曲线落回进入前的镜头。
    private func exitGlobe() {
        guard globe.isActive, !globe.isFlying else { return }
        guard !reduceMotion, let start = visibleMapCamera, let back = globe.returnCamera else {
            if let back = globe.returnCamera {
                mapModel.cameraPosition = .camera(back)
            }
            globe.end()
            return
        }

        globe.fly(
            along: GlobeFlightPath(high: start, low: back),
            apply: { camera in mapModel.cameraPosition = .camera(camera) },
            handover: { globe.handOver() },
            completion: {
                visibleMapCamera = back
                globe.end()
            }
        )
    }

    /// 点了地球上的某个收藏：镜头沿曲线切入，落地后像从收藏夹里选中一样选好这个点。
    private func flyToPin(_ target: LocationTarget) {
        guard globe.isActive, !globe.isFlying else { return }
        // 路线在跑时不能换目的地，收藏夹里选点也是同一条规矩；浮层的提示行会说明原因。
        guard !pathSimulation.locksDestination else { return }

        let landing = MapCamera(
            centerCoordinate: target.coordinate,
            distance: 1_800,
            heading: 0,
            pitch: 58
        )
        guard !reduceMotion, let start = visibleMapCamera else {
            mapModel.cameraPosition = .camera(landing)
            globe.end()
            mapModel.select(target)
            return
        }

        globe.fly(
            along: GlobeFlightPath(high: start, low: landing),
            apply: { camera in mapModel.cameraPosition = .camera(camera) },
            // 快落地时就把首页界面交还、点也选上：卡片随镜头一起落下，而不是落地后整屏硬切。
            handover: {
                globe.handOver()
                mapModel.select(target)
            },
            completion: {
                visibleMapCamera = landing
                globe.end()
            }
        )
    }

    /// 地球正对着哪里：模拟中的位置优先，其次选中的点、当前镜头，最后是第一个收藏。
    private func globeFocusCoordinate() -> CLLocationCoordinate2D {
        if case .active(let target) = appModel.deviceSession.phase {
            return target.coordinate
        }
        if let selected = mapModel.selectedLocation {
            return selected.coordinate
        }
        if let camera = visibleMapCamera {
            return camera.centerCoordinate
        }
        if let first = appModel.favouriteLocations.first {
            return first.coordinate
        }
        return CLLocationCoordinate2D(latitude: 30, longitude: 105)
    }

    private var releaseNotesBinding: Binding<Bool> {
        Binding(
            get: { appModel.shouldPresentReleaseNotes },
            set: { isPresented in
                if !isPresented { appModel.markReleaseNotesAsSeen() }
            }
        )
    }

    private var gpxErrorBinding: Binding<Bool> {
        Binding(
            get: { gpxError != nil },
            set: { if !$0 { gpxError = nil } }
        )
    }

    @ViewBuilder
    private var drawingToolbar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "scribble.variable")
                    .foregroundStyle(.wlocAccentDeep)
                Text("手绘路径")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Text("已选 " + String(drawing.pointCount) + " 点 · " + drawing.distanceText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("在地图上依次点按以添加点位，至少两个点。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                Button("撤销") { drawing.removeLast() }
                    .buttonStyle(.bordered)
                    .disabled(drawing.pointCount == 0)

                Button("取消") { drawing.cancel() }
                    .buttonStyle(.bordered)

                Button("完成") { finishDrawing() }
                    .buttonStyle(.borderedProminent)
                    .tint(.wlocAccent)
                    .foregroundStyle(.wlocOnAccent)
                    .disabled(!drawing.canFinish)
            }
        }
        .padding(14)
        // 与选点卡片、路线卡片同一层玻璃
        .cardSurface()
    }

    private func finishDrawing() {
        guard let destination = drawing.destinationTarget(), let path = drawing.finish() else {
            gpxError = "至少需要两个点才能生成路径。"
            return
        }

        routePlanner.clear()
        pathSimulation.prepare(path: path, destination: destination)
        mapModel.show(destination)
        drawing.cancel()
    }

    // MARK: - 跑步环线

    /// 路径里是不是正在走的环线。点了开始后环线面板就收起了，但箭头与起点旗子还要留在地图上。
    private var isLoopRunPathLoaded: Bool {
        pathSimulation.pathSourceTitle == SimulatedPath.Source.loopRun.title
    }

    /// 路径是不是被「沿路线返回」反过来走了：返回时终点会从环线起点换成「路线起点」。
    private var isLoopRunReversed: Bool {
        isLoopRunPathLoaded && pathSimulation.destination?.name != LoopRunPlanner.destinationName
    }

    private var loopRunCard: some View {
        LoopRunCard(
            planner: loopRun,
            isAvailable: isAvailable,
            isFavourite: loopRun.start.map { appModel.isFavourite($0) } ?? false,
            onStart: startLoopRun,
            onToggleFavourite: {
                if let start = loopRun.start { appModel.toggleFavourite(start) }
            },
            onClose: { loopRun.close() }
        )
        .collapsibleCard(isCollapsed: $isCardCollapsed)
    }

    /// 环线在地图上的样子：预览时画折线；预览与跑步中都有起点旗子和沿路的方向箭头。
    ///
    /// 跑起来之后折线由上面的 `pathCoordinates` 那段统一画，这里不再重复画一遍。
    /// 箭头按地图当前的旋转角修正朝向，转动地图时它们仍指向行进方向。
    @MapContentBuilder
    private var loopRunContent: some MapContent {
        if !globe.isActive, loopRun.isActive || isLoopRunPathLoaded {
            if loopRun.isActive, let candidate = loopRun.candidate {
                MapPolyline(coordinates: candidate.coordinates)
                    .stroke(.orange, lineWidth: 5)
            }

            if let start = loopRun.start {
                Marker("起点", systemImage: "flag.fill", coordinate: start.coordinate)
                    .tint(.green)
            }

            if let candidate = loopRun.candidate {
                ForEach(candidate.arrows) { arrow in
                    Annotation("", coordinate: arrow.coordinate, anchor: .center) {
                        LoopRunArrow(
                            bearing: arrow.bearing + (isLoopRunReversed ? 180 : 0) - normalisedMapHeading
                        )
                    }
                }
            }
        }
    }

    /// 从「更多移动方式」进来：撤掉手头的预览，以选中的点为起点开始规划；
    /// 没选点就用手动设的起点、模拟中的位置，最后才是真实的「我的位置」。
    private func beginLoopRun() {
        pathSimulation.reset()
        routePlanner.clear()
        isCardCollapsed = false
        isSearchFocused = false
        loopRun.begin(
            from: mapModel.selectedLocation ?? effectiveRouteOrigin,
            locatingStart: { await locateRealOrigin() }
        )
    }

    /// 点了「开始跑步」：把规划好的环线交给模拟器，以所选配速跑起来。
    /// 之后暂停、停止、进度都走路线卡，与别的路径一样。
    private func startLoopRun() {
        guard
            !joystick.isRunning,
            let path = loopRun.candidate?.path,
            let destination = loopRun.destinationTarget()
        else { return }

        if let start = loopRun.start {
            appModel.recordLoopRunStart(start)
        }

        let speed = loopRun.speed
        movementBeforeLoopRun = LoopRunMovementSnapshot(
            mode: pathSimulation.mode,
            speed: pathSimulation.speed,
            lapPlan: pathSimulation.lapPlan
        )
        // 手动起点只管这一趟，走起来后恢复自动取，与路线卡的「开始」一致。
        routeOrigin = nil
        routePlanner.clear()
        pathSimulation.prepare(path: path, destination: destination)
        // 先换方式再设速度：换方式会把速度重置成该方式的默认档
        pathSimulation.mode = .running
        pathSimulation.speed = speed
        pathSimulation.lapPlan = .oneWay
        loopRun.finish()
        isCardCollapsed = false
        Task { await pathSimulation.start(using: appModel) }
    }

    private func handleGPXImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            importGPX(from: url)

        case .failure(let error):
            gpxError = error.localizedDescription
        }
    }

    /// 取走从「文件」等 App 分享过来的 GPX（见 AppModel.handleOpenURL）。首页出现或收到时导入，取完即清空。
    private func importPendingGPX() {
        guard let url = appModel.pendingGPXURL else { return }
        appModel.pendingGPXURL = nil
        importGPX(from: url)
    }

    /// 取走快捷指令请求的跑步环线，打开环线面板（已经打开时更新起点与公里数）。
    private func handlePendingLoopRunRequest() {
        guard let request = appModel.pendingLoopRunRequest else { return }
        appModel.clearPendingLoopRunRequest()

        drawing.cancel()
        pathSimulation.reset()
        routePlanner.clear()
        isCardCollapsed = false
        isSearchFocused = false

        if loopRun.isActive {
            if let target = request.target { loopRun.setStart(target) }
            loopRun.setKilometres(request.kilometres)
        } else {
            loopRun.begin(
                from: request.target,
                locatingStart: { await locateRealOrigin() }
            )
            loopRun.setKilometres(request.kilometres)
        }
    }

    /// 设备会话是否在跑：连接中、模拟中、停止中都算。只有空闲和失败才算没在跑。
    /// 不用 `isBusy`，它不包括正在模拟的 `.active`。
    private var isSessionRunning: Bool {
        switch appModel.deviceSession.phase {
        case .idle, .failed:
            false
        default:
            true
        }
    }

    /// 导入 GPX：「导入」选择器与分享进来的文件共用这一条路径。
    private func importGPX(from url: URL) {
        // 替换路径会打乱正在跑的会话，所以模拟中先让用户停止。
        guard !isSessionRunning else {
            gpxError = "请先停止当前模拟，再导入 GPX。"
            return
        }
        let needsAccess = url.startAccessingSecurityScopedResource()
        defer {
            if needsAccess { url.stopAccessingSecurityScopedResource() }
        }

        do {
            let data = try Data(contentsOf: url)
            let parsed = try GPXDocument.coordinates(from: data)
            guard parsed.coordinates.count >= 2, let last = parsed.coordinates.last else {
                gpxError = "该轨迹点位不足，无法模拟移动。"
                return
            }

            let name = parsed.name ?? url.deletingPathExtension().lastPathComponent
            let path = SimulatedPath(
                coordinates: parsed.coordinates,
                source: .gpxFile(name: name),
                displayName: name
            )
            let destination = LocationTarget(
                name: name,
                subtitle: "GPX 轨迹终点",
                latitude: last.latitude,
                longitude: last.longitude
            )

            loopRun.close()
            routePlanner.clear()
            pathSimulation.prepare(path: path, destination: destination)
            mapModel.show(destination)
        } catch {
            gpxError = error.localizedDescription
        }
    }

    private func resumeInterruptedSession(_ recovery: SessionRecoveryRecord) {
        recoveredWalkError = nil

        guard recovery.isWalkingRoute, let destination = recovery.destination else {
            appModel.dismissInterruptedSessionRecovery()
            mapModel.show(recovery.lastReportedLocation)
            Task { await appModel.startLocationSession(at: recovery.lastReportedLocation) }
            return
        }

        isPreparingRecoveredWalk = true
        Task { @MainActor in
            // 用记录里的方式，而不是界面当前的：应用重启后后者已被重置为步行，
            // 会按步行档位去匹配驾车速度，误差可达十倍。
            let recoveredMode = recovery.resolvedMode
            // 恢复是接着原来那条路走下去，不是重新挑：只取首选一条，
            // 与引入多方案之前的行为一致。
            let route = await routePlanner.preview(
                to: destination,
                from: recovery.lastReportedLocation,
                mode: recoveredMode,
                includesAlternatives: false
            )
            guard let route else {
                recoveredWalkError = routePlanner.errorMessage
                    ?? "无法准备剩余的\(recoveredMode.routeTitle)。"
                isPreparingRecoveredWalk = false
                return
            }

            appModel.dismissInterruptedSessionRecovery()
            pathSimulation.prepare(route: route, destination: destination, mode: recoveredMode)
            if let rawPace = recovery.walkingPaceMetresPerSecond, rawPace > 0 {
                // 精确还原：正好等于某个预设就用预设，否则按自定义档还原——
                // 不再吸附到最近预设，不然自定义速度一恢复就被抹掉。
                let preset = recoveredMode.speeds.first { abs($0.metresPerSecond - rawPace) < 0.01 }
                pathSimulation.speed = preset ?? MovementMode.customSpeed(kmh: rawPace * 3.6)
            }
            mapModel.show(route)
            isPreparingRecoveredWalk = false
            await pathSimulation.start(using: appModel)
        }
    }

    private func dismissInterruptedSessionRecovery() {
        recoveredWalkError = nil
        isPreparingRecoveredWalk = false
        pathSimulation.reset()
        routePlanner.clear()
        appModel.dismissInterruptedSessionRecovery()
        mapModel.showRealLocationAfterSession()
    }
}

/// 开跑前的移动方式、速度、往返计划，见 `HomeView.movementBeforeLoopRun`。
private struct LoopRunMovementSnapshot {
    let mode: MovementMode
    let speed: MovementSpeed
    let lapPlan: RouteLapPlan
}

private extension View {
    @ViewBuilder
    func roamControlMapStyle(_ style: MapDisplayStyle) -> some View {
        switch style {
        case .standard:
            mapStyle(.standard(elevation: .realistic))
        case .satellite:
            mapStyle(.imagery(elevation: .realistic))
        case .hybrid:
            mapStyle(.hybrid(elevation: .realistic))
        }
    }
}

#Preview {
    HomeView()
        .environment(AppModel())
}
