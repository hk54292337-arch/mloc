import CoreLocation
import SwiftUI

/// 更多移动方式的入口面板。
///
/// 汇集不依赖固定路线的移动能力：摇杆实时控制、跑步环线自动规划、GPX 轨迹导入、手绘路径。
/// 新增同类功能时在此追加一个分区即可，不必改动主界面。
struct MovementToolsSheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    let joystick: JoystickController
    let startTarget: LocationTarget?
    let isAvailable: Bool
    /// 现在能不能开始规划环线：路线在走、摇杆在跑时不行，要先停下。
    let isLoopRunAvailable: Bool
    let onBeginLoopRun: () -> Void
    let onImportGPX: () -> Void
    let onBeginDrawing: () -> Void

    var body: some View {
        NavigationStack {
            List {
                joystickSection
                loopRunSection
                trackSection
                tipSection
            }
            .navigationTitle("更多移动方式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: - 摇杆

    @ViewBuilder
    private var joystickSection: some View {
        Section {
            if joystick.isRunning {
                VStack(spacing: 12) {
                    // 摇杆本体已经浮在地图上，这里再放一个会有两套输入。
                    Label("摇杆已显示在地图上", systemImage: "dpad.fill")
                        .font(.subheadline.weight(.semibold))

                    Text(joystick.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button(role: .destructive) {
                        joystick.stop(using: appModel.deviceSession)
                    } label: {
                        Label("停止并恢复真实位置", systemImage: "location.slash.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } else {
                modePickers

                Button {
                    guard let startTarget else { return }
                    // 摇杆开起来之后是浮在地图上的，这张面板留着只会挡住它。
                    dismiss()
                    Task { await joystick.start(from: startTarget, using: appModel) }
                } label: {
                    Label("从当前选点开始", systemImage: "dpad.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.wlocAccent)
                .foregroundStyle(.wlocOnAccent)
                .controlSize(.large)
                .disabled(startTarget == nil || !isAvailable)

                if startTarget == nil {
                    Text("请先在地图上选择一个起点。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if !isAvailable {
                    Text("当前系统不支持 WLOC 定位。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if case .failed(let message) = joystick.phase {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        } header: {
            Text("摇杆")
        } footer: {
            Text("开始后摇杆会浮在地图上，可以拖住顶部横条挪到不挡路的位置。按住摇杆朝任意方向移动，松手即停。")
        }
    }

    @ViewBuilder
    private var modePickers: some View {
        Picker("移动方式", selection: joystickModeBinding) {
            ForEach(MovementMode.allCases) { item in
                Text(item.title).tag(item)
            }
        }
        .pickerStyle(.segmented)

        Picker("移动速度", selection: joystickSpeedBinding) {
            ForEach(joystickSpeedOptions) { item in
                Text(item.title).tag(item)
            }
        }
        .pickerStyle(.segmented)

        CustomSpeedSlider(mode: joystick.mode, speed: joystickSpeedBinding)
    }

    // MARK: - 跑步环线

    private var loopRunSection: some View {
        Section {
            Button {
                dismiss()
                onBeginLoopRun()
            } label: {
                toolRow(
                    title: "跑步环线",
                    detail: "选个公里数，自动规划一圈回到起点",
                    symbol: "figure.run"
                )
            }
            .disabled(!isLoopRunAvailable)
        } header: {
            Text("自动规划")
        } footer: {
            if !isLoopRunAvailable {
                Text("现在有路线在走或摇杆在用，先停下再规划。")
            }
        }
    }

    // MARK: - 轨迹与路径

    private var trackSection: some View {
        Section {
            Button {
                onImportGPX()
            } label: {
                toolRow(
                    title: "导入 GPX 轨迹",
                    detail: "沿轨迹文件中的路线移动",
                    symbol: "point.topleft.down.to.point.bottomright.curvepath"
                )
            }

            Button {
                dismiss()
                onBeginDrawing()
            } label: {
                toolRow(
                    title: "手绘路径",
                    detail: "在地图上依次点选多个点位",
                    symbol: "scribble.variable"
                )
            }
        } header: {
            Text("自定义路径")
        }
    }

    private var tipSection: some View {
        Section {
            Text("导入的 GPX 使用 WGS-84 坐标，应用会自动换算为地图所用坐标系，轨迹不会偏移。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("签名安装的用户：需要关闭「开启文件访问」。关闭后，在「文件」App 里打开 GPX 文件，点「分享」选择 xixi 即可导入。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func toolRow(title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.wlocAccentDeep)
                .frame(width: 26, height: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
    }

    // MARK: - 绑定

    private var joystickModeBinding: Binding<MovementMode> {
        Binding(
            get: { joystick.mode },
            set: { joystick.mode = $0 }
        )
    }

    private var joystickSpeedBinding: Binding<MovementSpeed> {
        Binding(
            get: { joystick.speed },
            set: { joystick.speed = $0 }
        )
    }

    /// 速度分段的选项：三个预设外加当前自定义档（存在时），避免分段控件无效选择。
    private var joystickSpeedOptions: [MovementSpeed] {
        joystick.speed.isCustom ? joystick.mode.speeds + [joystick.speed] : joystick.mode.speeds
    }
}
