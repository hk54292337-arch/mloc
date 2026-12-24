import CoreLocation
import Foundation
import MapKit
import Observation

enum PathSimulationPhase: Equatable {
    case idle
    case preparing
    case moving
    case paused
    case arrived
    case stopping
    case failed(String)
}

/// 沿一条既定路径推进模拟位置。
///
/// 控制器只关心「路径」与「速度」两件事，不关心路径来自 MapKit 路线、
/// GPX 文件还是手绘。新增路径来源时无需改动此处。
@MainActor
@Observable
final class PathSimulationController {
    private(set) var phase: PathSimulationPhase = .idle {
        didSet { syncKeepAlive() }
    }
    private(set) var currentCoordinate: CLLocationCoordinate2D?
    private(set) var distanceTravelled: CLLocationDistance = 0
    private(set) var totalDistance: CLLocationDistance = 0

    /// 需要由地图自行绘制的路径坐标。
    ///
    /// 只在手绘与 GPX 时填充：MapKit 路线由 `routePlanner.route` 画成蓝色折线，
    /// 再画一遍只会重叠。另外 `path` 排除在观察之外，界面直接读它不会刷新，
    /// 所以这里单独存一份被观察的坐标串。
    private(set) var pathCoordinates: [CLLocationCoordinate2D] = []

    /// 路径来源的名称，例如「手绘路径」「GPX 轨迹」。
    /// MapKit 路线留空，由界面按当前移动方式显示「步行路线」一类。
    private(set) var pathSourceTitle: String?

    /// 当前移动方式。切换后：自定义速度夹进新方式的范围保留，否则重置为默认档。
    var mode: MovementMode = .walking {
        didSet {
            guard oldValue != mode else { return }
            speed = mode.migratedSpeed(from: speed)
        }
    }

    var speed: MovementSpeed = MovementMode.walking.defaultSpeed

    /// 往返计划。到达终点后是否自动折返、折返几次。
    var lapPlan: RouteLapPlan = .oneWay

    /// 已走完的段数。走完整条路线一次算一段，一次往返是两段。
    /// 折返时不清零，只有换路线或重置才归零。
    private(set) var completedLegs: Int = 0

    @ObservationIgnored
    private(set) var path: SimulatedPath?
    @ObservationIgnored
    private(set) var destination: LocationTarget?
    @ObservationIgnored
    private var routeStart: LocationTarget?
    @ObservationIgnored
    private var movementTask: Task<Void, Never>?
    @ObservationIgnored
    private var holdsKeepAlive = false

    /// 是否已载入可用路径。界面据此决定显示路线卡片还是选点卡片。
    ///
    /// 不能用 `path != nil` 判断：那个属性排除在观察之外，
    /// 界面不会因为它从 nil 变成有值而重绘。`totalDistance` 是被观察的。
    var hasUsablePath: Bool {
        totalDistance > 0
    }

    var progress: Double {
        guard totalDistance > 0 else { return 0 }
        return min(max(distanceTravelled / totalDistance, 0), 1)
    }

    var remainingDistance: CLLocationDistance {
        max(totalDistance - distanceTravelled, 0)
    }

    var remainingDuration: TimeInterval {
        guard speed.metresPerSecond > 0 else { return 0 }
        return remainingDistance / speed.metresPerSecond
    }

    var locksDestination: Bool {
        switch phase {
        case .preparing, .moving, .paused, .arrived, .stopping:
            true
        case .idle, .failed:
            false
        }
    }

    /// 到达终点后是否还该继续折返。
    ///
    /// 只在 `.arrived` 时为真——移动途中判断没有意义，
    /// 而停止、失败时更不该自动续跑。
    var wantsAnotherLeg: Bool {
        phase == .arrived && lapPlan.allowsAnotherLeg(after: completedLegs)
    }

    /// 形如「第 2 趟 / 共 4 趟」。单程不显示，不限次数时只报当前趟数。
    var lapProgressText: String? {
        guard lapPlan != .oneWay else { return nil }

        guard let total = lapPlan.totalLegs else {
            return "第 " + String(completedLegs + 1) + " 趟"
        }
        let current = min(completedLegs + 1, total)
        return "第 " + String(current) + " 趟 / 共 " + String(total) + " 趟"
    }

    // MARK: - 准备路径

    /// 载入任意来源的路径。
    func prepare(path newPath: SimulatedPath, destination newDestination: LocationTarget) {
        movementTask?.cancel()
        movementTask = nil

        path = newPath
        totalDistance = newPath.totalDistance
        distanceTravelled = 0
        completedLegs = 0
        currentCoordinate = nil
        destination = newDestination

        if let startCoordinate = newPath.startCoordinate {
            routeStart = LocationTarget(
                name: "路线起点",
                subtitle: newDestination.name + " 的起点",
                latitude: startCoordinate.latitude,
                longitude: startCoordinate.longitude
            )
        } else {
            routeStart = nil
        }

        if case .route(let routeMode) = newPath.source {
            mode = routeMode
            // MapKit 路线由 routePlanner 画，这里不再给地图第二份坐标。
            pathCoordinates = []
            pathSourceTitle = nil
        } else {
            pathCoordinates = newPath.coordinates
            pathSourceTitle = newPath.source.title
        }

        phase = newPath.isUsable
            ? .idle
            : .failed("该路线缺少足够细节，无法模拟移动。")
    }

    /// 从 MapKit 路线载入，内部转换为统一路径模型。
    func prepare(
        route: MKRoute,
        destination newDestination: LocationTarget,
        mode routeMode: MovementMode
    ) {
        let converted = SimulatedPath(
            route: route,
            mode: routeMode,
            displayName: newDestination.name
        )
        prepare(path: converted, destination: newDestination)
    }

    /// 到达终点后原路返回。
    func prepareReturnTrip() -> LocationTarget? {
        guard
            phase == .arrived,
            let currentPath = path,
            let returnDestination = routeStart,
            let previousDestination = destination,
            currentPath.isUsable
        else { return nil }

        movementTask?.cancel()
        movementTask = nil

        path = currentPath.reversed()
        totalDistance = currentPath.totalDistance
        distanceTravelled = 0
        currentCoordinate = nil
        destination = returnDestination
        routeStart = previousDestination
        // 画出来是同一条线，但顺序跟着路径一起翻转，免得别处按首尾取点时取反。
        pathCoordinates.reverse()
        phase = .idle
        return returnDestination
    }

    // MARK: - 运行控制

    func start(using appModel: AppModel) async {
        guard
            let currentPath = path,
            currentPath.isUsable,
            let destination,
            phase == .idle || isFailed
        else { return }
        if !appModel.wlocAvailable {
            phase = .failed("当前系统不支持 WLOC 定位。")
            return
        }
        guard let startCoordinate = currentPath.startCoordinate else {
            phase = .failed("该路线缺少起点，无法开始移动。")
            return
        }

        movementTask?.cancel()
        distanceTravelled = 0
        currentCoordinate = startCoordinate
        phase = .preparing

        await appModel.startWalkingLocationSession(
            at: movementTarget(at: startCoordinate, destination: destination),
            destination: destination,
            paceMetresPerSecond: speed.metresPerSecond,
            mode: mode
        )

        if case .idle = appModel.deviceSession.phase, phase == .preparing {
            phase = .failed("xixi 无法启动移动会话。")
        }
    }

    func togglePause() {
        switch phase {
        case .moving:
            phase = .paused
        case .paused:
            phase = .moving
        case .idle, .preparing, .arrived, .stopping, .failed:
            break
        }
        pushLiveActivity()
    }

    /// 把当前移动状态推给实时活动（灵动岛 / 锁屏）。没有活跃活动时是空操作。
    private func pushLiveActivity() {
        guard let destination else { return }
        let coordinate = currentCoordinate ?? destination.coordinate
        LocationActivityController.shared.refresh(LiveActivityInput(
            placeName: destination.name,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            movement: LiveActivityInput.Movement(
                modeLabel: mode.title,
                modeIcon: mode.liveActivitySymbolName,
                speedKmh: speed.metresPerSecond * 3.6,
                travelled: distanceTravelled,
                total: totalDistance,
                leg: completedLegs + 1,
                paused: phase == .paused
            )
        ))
    }

    func stop(using deviceSession: LocalDeviceSessionCoordinator) {
        guard locksDestination || isFailed else { return }
        movementTask?.cancel()
        movementTask = nil

        if case .idle = deviceSession.phase {
            currentCoordinate = nil
            distanceTravelled = 0
            phase = .idle
            return
        }

        phase = .stopping
        deviceSession.stop()
    }

    func handleDeviceSessionPhase(
        _ devicePhase: DeviceSessionPhase,
        deviceSession: LocalDeviceSessionCoordinator
    ) {
        switch devicePhase {
        case .active:
            guard phase == .preparing else { return }
            phase = .moving
            beginMovement(using: deviceSession)

        case .stopping:
            if locksDestination || isFailed {
                movementTask?.cancel()
                movementTask = nil
                phase = .stopping
            }

        case .idle:
            guard phase == .stopping else { return }
            movementTask?.cancel()
            movementTask = nil
            currentCoordinate = nil
            distanceTravelled = 0
            phase = .idle

        case .failed(let message):
            guard locksDestination || phase == .preparing else { return }
            movementTask?.cancel()
            movementTask = nil
            currentCoordinate = nil
            phase = .failed(message)

        case .openingTunnel, .discovering, .connecting:
            break
        }
    }

    /// 移动期间需要持续下发坐标，应用被挂起就会停下，故仅在此期间占用保活。
    private func syncKeepAlive() {
        let needed = phase == .moving
        guard needed != holdsKeepAlive else { return }
        holdsKeepAlive = needed
        if needed {
            BackgroundKeepAlive.shared.acquire()
        } else {
            BackgroundKeepAlive.shared.release()
        }
    }

    func reset() {
        movementTask?.cancel()
        movementTask = nil
        path = nil
        destination = nil
        routeStart = nil
        currentCoordinate = nil
        distanceTravelled = 0
        totalDistance = 0
        completedLegs = 0
        pathCoordinates = []
        pathSourceTitle = nil
        phase = .idle
    }

    // MARK: - 内部

    private var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    private func beginMovement(using deviceSession: LocalDeviceSessionCoordinator) {
        movementTask?.cancel()
        movementTask = Task { @MainActor [weak self, weak deviceSession] in
            var lastTick = Date.now

            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let deviceSession else { return }

                let now = Date.now
                let elapsed = now.timeIntervalSince(lastTick)
                lastTick = now

                if self.phase == .paused {
                    continue
                }
                guard
                    self.phase == .moving,
                    let destination = self.destination,
                    let currentPath = self.path
                else { return }

                self.distanceTravelled = min(
                    self.totalDistance,
                    self.distanceTravelled + (self.speed.metresPerSecond * elapsed)
                )

                guard let coordinate = currentPath.coordinate(at: self.distanceTravelled) else {
                    self.phase = .failed("xixi 无法沿此路线移动。")
                    return
                }

                self.currentCoordinate = coordinate
                let reachedDestination = self.distanceTravelled >= self.totalDistance
                let target = reachedDestination
                    ? destination
                    : self.movementTarget(at: coordinate, destination: destination)

                guard deviceSession.updateLocation(target) == .updated else {
                    self.phase = .failed("移动尚未结束，位置会话就已终止。")
                    return
                }

                self.pushLiveActivity()

                if reachedDestination {
                    self.currentCoordinate = destination.coordinate
                    // 必须先记一段再改 phase：界面监听的是 phase 的变化，
                    // 回调里会读 wantsAnotherLeg 决定要不要自动折返，
                    // 反过来写的话它读到的还是上一段的计数。
                    self.completedLegs += 1
                    self.phase = .arrived
                    self.pushLiveActivity()
                    return
                }
            }
        }
    }

    private func movementTarget(
        at coordinate: CLLocationCoordinate2D,
        destination: LocationTarget
    ) -> LocationTarget {
        let percent = Int((progress * 100).rounded())
        return LocationTarget(
            name: mode.title + "前往 " + destination.name,
            subtitle: "已完成 " + String(percent) + "%",
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
    }
}
