import MapKit
import SwiftUI

struct RoutePreviewCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let destination: LocationTarget
    /// 副标题里的起点名称，例如「当前位置」或手动设的地点名。
    let originName: String
    let simulation: PathSimulationController
    let isAvailable: Bool
    /// 本次规划得到的全部方案。少于两条时不显示方案选择，卡片与过去一致；
    /// 手绘与 GPX 不经过路线规划器，这里始终为空。
    let routeAlternatives: [RouteAlternative]
    let selectedRouteIndex: Int
    let onSelectRoute: (Int) -> Void
    let onChangeMode: (MovementMode) -> Void
    let onStart: () -> Void
    let onTogglePause: () -> Void
    let onWalkBack: () -> Void
    let onChooseNewLocation: () -> Void
    let onStop: () -> Void
    let onDone: () -> Void

    @State private var isConfirmingStop = false

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView(.vertical, showsIndicators: false) {
                    cardContent
                }
                .frame(maxHeight: 460)
            } else {
                cardContent
            }
        }
        .padding(18)
        .cardSurface()
        .confirmationDialog(
            "停止\(mode.title)并恢复真实位置？",
            isPresented: $isConfirmingStop,
            titleVisibility: .visible
        ) {
            Button("停止并恢复", role: .destructive, action: onStop)
            Button("继续\(mode.title)", role: .cancel) {}
        } message: {
            Text("你的路线进度将被重置。")
        }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: phaseSymbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(phaseColour)
                    .frame(width: 32)

                VStack(alignment: .leading, spacing: 3) {
                    Text(phaseTitle)
                        .font(.headline)

                    Text(phaseSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                }

                Spacer(minLength: 0)

                if canClose {
                    Button(action: onDone) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭\(routeTitle)")
                }
            }

            if showsProgress {
                ProgressView(value: simulation.progress)
                    .tint(simulation.phase == .arrived ? .green : .wlocAccentDeep)
            }

            routeMetrics

            if canChoosePace && routeAlternatives.count >= 2 {
                routeChoices
            }

            if canChoosePace {
                pacePicker
            }

            controls
            footer
        }
    }

    @ViewBuilder
    private var pacePicker: some View {
        VStack(spacing: 10) {
            if dynamicTypeSize.isAccessibilitySize {
                Picker("移动方式", selection: modeBinding) {
                    ForEach(MovementMode.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.menu)

                Picker("移动速度", selection: speedBinding) {
                    ForEach(speedOptions) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.menu)
            } else {
                Picker("移动方式", selection: modeBinding) {
                    ForEach(MovementMode.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                Picker("移动速度", selection: speedBinding) {
                    ForEach(speedOptions) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }

            CustomSpeedSlider(mode: simulation.mode, speed: speedBinding)

            lapPlanRow
        }
    }

    /// 往返次数。五个选项做成分段控件会挤成一团，无论字号都用下拉。
    private var lapPlanRow: some View {
        HStack {
            Text("往返")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            Picker("往返", selection: lapPlanBinding) {
                ForEach(RouteLapPlan.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }

    /// 几条路线方案并排，与地图上的耗时气泡联动——点哪一处都能切换。
    ///
    /// 只在拿到两条及以上方案、且还没开始移动时出现；只有一条时卡片与过去一致。
    @ViewBuilder
    private var routeChoices: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 8) {
                routeChoiceButtons
            }
        } else {
            HStack(spacing: 8) {
                routeChoiceButtons
            }
        }
    }

    private var routeChoiceButtons: some View {
        ForEach(Array(routeAlternatives.enumerated()), id: \.offset) { item in
            routeChoiceButton(item.element, at: item.offset)
        }
    }

    /// 单个方案按钮。样式与上方的距离、耗时小卡一致，选中时描一圈蓝边。
    private func routeChoiceButton(_ alternative: RouteAlternative, at index: Int) -> some View {
        let isSelected = index == selectedRouteIndex
        let distance = RouteMetricFormat.distance(alternative.distance)
        let detail = alternative.badge.map { distance + " · " + $0 } ?? distance

        return Button {
            onSelectRoute(index)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(alternative.durationText(at: simulation.speed))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSelected ? Color.wlocAccentDeep : Color.primary)

                Text(detail)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(isSelected ? Color.wlocAccent : Color.clear, lineWidth: 1.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(alternative.accessibilityDescription(number: index + 1, speed: simulation.speed))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var routeMetrics: some View {
        let distance = RouteMetric(
            title: showsProgress ? "剩余" : "距离",
            value: distanceText,
            symbol: "point.topleft.down.to.point.bottomright.curvepath"
        )
        let duration = RouteMetric(
            title: simulation.phase == .arrived ? "状态" : "移动中",
            value: durationText,
            symbol: simulation.phase == .arrived ? "checkmark.circle" : "clock"
        )
        let arrival = RouteMetric(
            title: "到达",
            value: arrivalText,
            symbol: "flag.checkered"
        )

        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 8) {
                distance
                duration
                arrival
            }
        } else {
            HStack(spacing: 10) {
                distance
                duration
                arrival
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch simulation.phase {
        case .idle:
            Button(action: onStart) {
                Label("开始\(mode.title)", systemImage: mode.symbolName)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.wlocAccent)
            .foregroundStyle(.wlocOnAccent)
            .controlSize(.large)
            .disabled(!isAvailable)

        case .preparing:
            HStack(spacing: 10) {
                ProgressView()
                Text("正在开始\(mode.title)会话…")
                    .font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity)

        case .moving, .paused:
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 10) {
                        pauseButton
                        stopWalkingButton(showTitle: true)
                    }
                } else {
                    HStack(spacing: 10) {
                        pauseButton
                        stopWalkingButton(showTitle: false)
                    }
                }
            }

        case .arrived:
            Button(action: onWalkBack) {
                Label("沿路线返回", systemImage: "arrow.uturn.backward")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.wlocAccent)
            .foregroundStyle(.wlocOnAccent)
            .controlSize(.large)

            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 10) {
                        newLocationButton
                        stopAtArrivalButton(showTitle: true)
                    }
                } else {
                    HStack(spacing: 10) {
                        newLocationButton
                        stopAtArrivalButton(showTitle: false)
                    }
                }
            }

        case .stopping:
            HStack(spacing: 10) {
                ProgressView()
                Text("正在恢复真实位置…")
                    .font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity)

        case .failed:
            Button(action: onStart) {
                Label("重试", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.wlocAccent)
            .foregroundStyle(.wlocOnAccent)
            .controlSize(.large)
            .disabled(!isAvailable)
        }
    }

    private var pauseButton: some View {
                Button(action: onTogglePause) {
                    Label(
                        simulation.phase == .paused ? "继续" : "暂停",
                        systemImage: simulation.phase == .paused ? "play.fill" : "pause.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.wlocAccent)
                .foregroundStyle(.wlocOnAccent)
                .controlSize(.large)
    }

    @ViewBuilder
    private func stopWalkingButton(showTitle: Bool) -> some View {
                Button(role: .destructive) {
                    isConfirmingStop = true
                } label: {
            if showTitle {
                Label("停止并恢复", systemImage: "stop.fill")
                    .frame(maxWidth: .infinity)
            } else {
                Image(systemName: "stop.fill")
                    .frame(width: 28)
            }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel("停止\(mode.title)并恢复真实位置")
    }

    private var newLocationButton: some View {
        Button(action: onChooseNewLocation) {
            Label("新位置", systemImage: "mappin.and.ellipse")
                    .frame(maxWidth: .infinity)
            }
        .buttonStyle(.bordered)
            .controlSize(.large)
    }

    @ViewBuilder
    private func stopAtArrivalButton(showTitle: Bool) -> some View {
                Button(role: .destructive) {
                    isConfirmingStop = true
                } label: {
            if showTitle {
                Label("停止并恢复", systemImage: "location.slash.fill")
                    .frame(maxWidth: .infinity)
            } else {
                Image(systemName: "location.slash.fill")
                    .frame(width: 28)
            }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel("停止并恢复真实位置")
    }

    @ViewBuilder
    private var footer: some View {
        switch simulation.phase {
        case .idle:
            Text(isAvailable
                 ? "你的位置将以所选速度沿此路线移动。"
                 : "当前系统不支持 WLOC 定位（需要修复 CVE-2026-114015 之前的版本）。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .fixedSize(horizontal: false, vertical: true)

        case .preparing:
            Text("如出现飞行模式提示，请按提示操作。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .fixedSize(horizontal: false, vertical: true)

        case .moving:
            Text("请保持 xixi 运行。\(mode.title)过程中你可以使用其他应用。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .fixedSize(horizontal: false, vertical: true)

        case .paused:
            Text("你的模拟位置将保持在此处，直到你恢复。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .fixedSize(horizontal: false, vertical: true)

        case .arrived:
            Text("在你停止并恢复真实位置之前，目标位置将一直生效。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .fixedSize(horizontal: false, vertical: true)

        case .stopping:
            EmptyView()

        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var canClose: Bool {
        switch simulation.phase {
        case .idle, .failed:
            true
        case .preparing, .moving, .paused, .arrived, .stopping:
            false
        }
    }

    private var canChoosePace: Bool {
        switch simulation.phase {
        case .idle, .failed:
            true
        case .preparing, .moving, .paused, .arrived, .stopping:
            false
        }
    }

    private var showsProgress: Bool {
        switch simulation.phase {
        case .moving, .paused, .arrived:
            true
        case .idle, .preparing, .stopping, .failed:
            false
        }
    }

    /// 界面文案一律跟随当前所选的移动方式，否则选了驾车却满屏「步行」。
    private var mode: MovementMode {
        simulation.mode
    }

    /// 卡片标题。手绘与 GPX 报自己的来源，MapKit 路线按当前移动方式报。
    private var routeTitle: String {
        simulation.pathSourceTitle ?? mode.routeTitle
    }

    private var phaseTitle: String {
        switch simulation.phase {
        case .idle: routeTitle
        case .preparing: "正在准备\(mode.title)"
        case .moving: "移动中"
        case .paused: "\(mode.title)已暂停"
        case .arrived: "已到达"
        case .stopping: "正在结束\(mode.title)"
        case .failed: "\(mode.title)功能不可用"
        }
    }

    private var phaseSubtitle: String {
        switch simulation.phase {
        case .idle, .preparing, .failed:
            "\(originName)到 \(destination.name)"
        case .moving, .paused:
            movingSubtitle
        case .arrived:
            arrivedSubtitle
        case .stopping:
            "正在恢复这台 iPhone 的真实位置"
        }
    }

    /// 移动中的副标题。设了往返时在最前面带上当前趟数。
    private var movingSubtitle: String {
        let percent = Int((simulation.progress * 100).rounded())
        let base = "前往 \(destination.name) · \(percent)%"
        guard let lap = simulation.lapProgressText else { return base }
        return lap + " · " + base
    }

    /// 到达后的副标题。走完往返计划时报出总趟数，单程沿用原文案。
    private var arrivedSubtitle: String {
        let base = "位置已生效：\(destination.name)"
        guard simulation.lapPlan != .oneWay, simulation.completedLegs > 1 else { return base }
        return "已完成 \(simulation.completedLegs) 趟 · " + base
    }

    private var phaseSymbol: String {
        switch simulation.phase {
        case .idle, .preparing, .moving: mode.symbolName
        case .paused: "pause.circle.fill"
        case .arrived: "checkmark.circle.fill"
        case .stopping: "location.slash.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private var phaseColour: Color {
        switch simulation.phase {
        case .arrived: .green
        case .failed: .red
        case .idle, .preparing, .moving, .paused, .stopping: .wlocAccentDeep
        }
    }

    private var modeBinding: Binding<MovementMode> {
        Binding(
            get: { simulation.mode },
            set: { onChangeMode($0) }
        )
    }

    private var speedBinding: Binding<MovementSpeed> {
        Binding(
            get: { simulation.speed },
            set: { simulation.speed = $0 }
        )
    }

    /// 速度分段的选项：三个预设，外加当前自定义档（存在时）——否则分段控件
    /// 选中的是表里没有的 tag，会被判为无效选择。
    private var speedOptions: [MovementSpeed] {
        simulation.speed.isCustom ? simulation.mode.speeds + [simulation.speed] : simulation.mode.speeds
    }

    private var lapPlanBinding: Binding<RouteLapPlan> {
        Binding(
            get: { simulation.lapPlan },
            set: { simulation.lapPlan = $0 }
        )
    }

    private var distanceText: String {
        let distance = showsProgress ? simulation.remainingDistance : simulation.totalDistance
        return RouteMetricFormat.distance(distance)
    }

    /// 预计耗时一律按所选速度自己算，不用 MapKit 的 `expectedTravelTime`——
    /// 那是按真实路况估的，与这里要走的速度对不上，手绘和 GPX 更是没有这个值。
    private var durationText: String {
        guard simulation.phase != .arrived else { return "已到达" }
        return RouteMetricFormat.duration(simulation.remainingDuration)
    }

    private var arrivalText: String {
        guard simulation.phase != .arrived else { return "现在" }
        return Date.now
            .addingTimeInterval(simulation.remainingDuration)
            .formatted(date: .omitted, time: .shortened)
    }
}

private struct RouteMetric: View {
    let title: String
    let value: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Text(value)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(value)")
    }
}

/// 路线距离与耗时的展示格式。
///
/// 路线卡、方案按钮与地图上的耗时气泡共用这一份。几处各写一套的话，单位和
/// 取整迟早走样——同一条路线卡片上写 26 分钟、气泡上写 25 分钟，看的人只会
/// 以为哪里算错了。
enum RouteMetricFormat {
    static func distance(_ distance: CLLocationDistance) -> String {
        if Locale.current.region?.identifier == "GB" {
            return ukDistance(distance)
        }

        let formatter = MeasurementFormatter()
        formatter.locale = .current
        formatter.unitOptions = .naturalScale
        formatter.unitStyle = .short
        formatter.numberFormatter.maximumFractionDigits = 1
        return formatter.string(from: Measurement(value: distance, unit: UnitLength.meters))
    }

    static func duration(_ duration: TimeInterval) -> String {
        let minutes = max(1, Int((duration / 60).rounded()))
        guard minutes >= 60 else { return "\(minutes) 分钟" }

        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        return remainingMinutes == 0
            ? "\(hours) 小时"
            : "\(hours) 小时 \(remainingMinutes) 分钟"
    }

    private static func ukDistance(_ distance: CLLocationDistance) -> String {
        let metresPerMile = 1_609.344
        guard distance >= metresPerMile else {
            let yards = max(0, distance / 0.9144)
            return "\(Int(yards.rounded())) 码"
        }

        let miles = distance / metresPerMile
        return miles.formatted(
            .number.precision(.fractionLength(miles < 10 ? 1 : 0))
        ) + " 英里"
    }
}
