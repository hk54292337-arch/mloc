import CoreLocation
import Foundation
import Observation

/// 摇杆的方向输入。
///
/// `x` 向东为正，`y` 向北为正，模长表示速度比例（0 到 1）。
struct JoystickVector: Equatable, Sendable {
    var x: Double
    var y: Double

    static let zero = JoystickVector(x: 0, y: 0)

    /// 归一化后的模长，超过 1 时截断。
    var magnitude: Double {
        min(sqrt(x * x + y * y), 1.0)
    }

    /// 方位角，正北为 0，顺时针递增。
    var bearingRadians: Double {
        atan2(x, y)
    }

    /// 八方位索引：正北 0、顺时针每 45° 一格（北/东北/东…）；未推动时为 -1。
    var compassIndex: Int {
        guard magnitude > 0 else { return -1 }
        let degrees = (bearingRadians * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        return Int((degrees / 45).rounded()) % 8
    }

    /// 低于该阈值视为未推动，避免手指轻微抖动导致漂移。
    var isActive: Bool {
        magnitude > 0.05
    }
}

enum JoystickPhase: Equatable {
    case idle
    case preparing
    case active
    case stopping
    case failed(String)
}

/// 摇杆驱动的实时位置模拟。
///
/// 与沿既定路径推进的 `PathSimulationController` 不同，
/// 摇杆没有预设路径，而是根据当前方向与速度实时推算下一个坐标。
@MainActor
@Observable
final class JoystickController {
    private(set) var phase: JoystickPhase = .idle {
        didSet { syncKeepAlive() }
    }
    private(set) var currentCoordinate: CLLocationCoordinate2D?
    private(set) var travelledDistance: CLLocationDistance = 0

    /// 当前移动方式。切换后：自定义速度夹进新方式的范围保留，否则重置为默认档。
    var mode: MovementMode = .walking {
        didSet {
            guard oldValue != mode else { return }
            speed = mode.migratedSpeed(from: speed)
        }
    }

    var speed: MovementSpeed = MovementMode.walking.defaultSpeed

    /// 当前摇杆方向，由界面持续写入。
    var vector: JoystickVector = .zero

    @ObservationIgnored
    private var originName: String = "摇杆位置"
    @ObservationIgnored
    private var movementTask: Task<Void, Never>?
    @ObservationIgnored
    private var holdsKeepAlive = false

    /// 每次推进的间隔。取值比路径模拟更短，以获得更跟手的反馈。
    private static let tickInterval: Duration = .milliseconds(500)

    var isRunning: Bool {
        switch phase {
        case .preparing, .active, .stopping: true
        case .idle, .failed: false
        }
    }

    var isMoving: Bool {
        phase == .active && vector.isActive
    }

    /// 当前状态的一句话描述。浮层与「更多移动方式」面板共用，
    /// 两处各写一份迟早会走样。
    var statusText: String {
        switch phase {
        case .preparing:
            return "正在建立位置会话…"
        case .active:
            let metres = Int(travelledDistance.rounded())
            return mode.title + " · 已移动 " + String(metres) + " 米"
        case .stopping:
            return "正在恢复真实位置…"
        case .idle:
            return "未开始"
        case .failed(let message):
            return message
        }
    }

    // MARK: - 生命周期

    func start(from origin: LocationTarget, using appModel: AppModel) async {
        guard phase == .idle || isFailed else { return }
        if !appModel.wlocAvailable {
            phase = .failed("当前系统不支持 WLOC 定位。")
            return
        }

        movementTask?.cancel()
        travelledDistance = 0
        currentCoordinate = origin.coordinate
        originName = origin.name
        vector = .zero
        phase = .preparing

        await appModel.startLocationSession(at: origin)

        if case .idle = appModel.deviceSession.phase, phase == .preparing {
            phase = .failed("xixi 无法启动摇杆会话。")
        }
    }

    func stop(using deviceSession: LocalDeviceSessionCoordinator) {
        guard isRunning || isFailed else { return }
        movementTask?.cancel()
        movementTask = nil
        vector = .zero

        if case .idle = deviceSession.phase {
            currentCoordinate = nil
            travelledDistance = 0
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
            phase = .active
            beginMovement(using: deviceSession)

        case .stopping:
            if isRunning || isFailed {
                movementTask?.cancel()
                movementTask = nil
                phase = .stopping
            }

        case .idle:
            guard phase == .stopping else { return }
            movementTask?.cancel()
            movementTask = nil
            currentCoordinate = nil
            travelledDistance = 0
            vector = .zero
            phase = .idle

        case .failed(let message):
            guard isRunning else { return }
            movementTask?.cancel()
            movementTask = nil
            phase = .failed(message)

        case .openingTunnel, .discovering, .connecting:
            break
        }
    }

    /// 摇杆运行期间需要持续下发坐标，应用被挂起就会停下，故仅在此期间占用保活。
    private func syncKeepAlive() {
        let needed = phase == .active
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
        currentCoordinate = nil
        travelledDistance = 0
        vector = .zero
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
                try? await Task.sleep(for: Self.tickInterval)
                guard !Task.isCancelled, let self, let deviceSession else { return }
                guard self.phase == .active else { return }

                let now = Date.now
                let elapsed = now.timeIntervalSince(lastTick)
                lastTick = now

                let input = self.vector
                guard input.isActive, let origin = self.currentCoordinate else { continue }

                // 轻微的速度浮动，让移动轨迹不至于过分机械。
                let jitter = Double.random(in: 0.92...1.08)
                let step = self.speed.metresPerSecond * input.magnitude * elapsed * jitter
                guard step > 0 else { continue }

                let next = GeoMath.coordinate(
                    from: origin,
                    bearingRadians: input.bearingRadians,
                    distance: step
                )
                guard GeoMath.isValid(next) else { continue }

                self.currentCoordinate = next
                self.travelledDistance += step

                let target = self.movementTarget(at: next)
                guard deviceSession.updateLocation(target) == .updated else {
                    self.phase = .failed("摇杆移动时位置会话已终止。")
                    return
                }

                self.pushLiveActivity()
            }
        }
    }

    /// 把摇杆移动状态推给实时活动（灵动岛 / 锁屏）。没有活跃活动时是空操作。
    private func pushLiveActivity() {
        guard let coordinate = currentCoordinate else { return }
        LocationActivityController.shared.refresh(LiveActivityInput(
            placeName: "",
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            movement: LiveActivityInput.Movement(
                modeLabel: "摇杆",
                modeIcon: "dpad.fill",
                speedKmh: speed.metresPerSecond * 3.6,
                travelled: travelledDistance,
                total: 0,
                leg: 1,
                paused: false
            )
        ))
    }

    private func movementTarget(at coordinate: CLLocationCoordinate2D) -> LocationTarget {
        let metres = Int(travelledDistance.rounded())
        return LocationTarget(
            name: mode.title + "中",
            subtitle: "已移动 " + String(metres) + " 米",
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
    }
}
