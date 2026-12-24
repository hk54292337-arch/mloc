import BackgroundTasks
import Foundation

/// 自动刷新定位的后台载体。
///
/// 优先用 iOS 26+ 的 `BGContinuedProcessingTask`：系统在灵动岛显示带进度条的任务，
/// 并让 App 在后台继续把刷新跑完。提交不成功（系统不支持 / 当前不允许）时回退到
/// 画中画 `LocationRefreshPiP`。两条路都把一个 `work` 闭包跑到底——闭包里是真正的
/// 定位 pulse 与确认逻辑，由会话协调器提供。
///
/// `work` 接收一个进度回报闭包 `(完成比例 0...1, 说明文字)`，返回刷新是否成功。
@MainActor
final class LocationRefreshRunner {
    static let shared = LocationRefreshRunner()

    static let taskIdentifier = "\(Bundle.main.bundleIdentifier ?? "com.xixi.app").location.refresh"

    private var registered = false
    private var pendingWork: ((@escaping (Double, String) -> Void) async -> Bool)?
    private var pendingTitle = ""
    private var continuation: CheckedContinuation<Bool?, Never>?

    private init() {}

    /// 在 App 启动完成前调用（App.init）。注册后台持续任务的启动处理。
    static func registerLaunchHandler() {
        shared.register()
    }

    private func register() {
        guard !registered else { return }
        registered = true
        guard #available(iOS 26.0, *) else { return }
        _ = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.taskIdentifier,
            using: nil
        ) { task in
            Task { @MainActor in
                guard let continued = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.handle(continued)
            }
        }
    }

    /// 运行一次刷新。优先后台持续任务，提交失败回退画中画。
    func run(
        title: String,
        subtitle: String,
        work: @escaping (@escaping (Double, String) -> Void) async -> Bool
    ) async -> Bool {
        if #available(iOS 26.0, *) {
            if let result = await runContinuedTask(title: title, subtitle: subtitle, work: work) {
                return result
            }
        }
        return await LocationRefreshPiP.shared.run(title: title, subtitle: subtitle, work: work)
    }

    // MARK: - BGContinuedProcessingTask

    /// 返回 nil 表示提交失败（载体不可用），调用方据此回退画中画；
    /// 返回 Bool 表示刷新结果。
    @available(iOS 26.0, *)
    private func runContinuedTask(
        title: String,
        subtitle: String,
        work: @escaping (@escaping (Double, String) -> Void) async -> Bool
    ) async -> Bool? {
        guard continuation == nil else { return nil } // 同一时刻只跑一个
        pendingWork = work
        pendingTitle = title
        let request = BGContinuedProcessingTaskRequest(
            identifier: Self.taskIdentifier,
            title: title,
            subtitle: subtitle
        )
        request.strategy = .fail // 不排队：当下跑不了就让我们回退画中画

        return await withCheckedContinuation { (cont: CheckedContinuation<Bool?, Never>) in
            continuation = cont
            do {
                try BGTaskScheduler.shared.submit(request)
            } catch {
                continuation = nil
                pendingWork = nil
                cont.resume(returning: nil)
            }
        }
    }

    @available(iOS 26.0, *)
    private func handle(_ task: BGContinuedProcessingTask) {
        guard let work = pendingWork else {
            task.setTaskCompleted(success: false)
            finishContinuation(nil)
            return
        }
        pendingWork = nil
        let title = pendingTitle
        task.progress.totalUnitCount = 100

        task.expirationHandler = {
            // 系统要求尽快结束：把当前进度当作失败收尾，刷新逻辑自身会超时返回。
            Task { @MainActor in
                task.setTaskCompleted(success: false)
                self.finishContinuation(false)
            }
        }

        let report: (Double, String) -> Void = { fraction, sub in
            Task { @MainActor in
                task.progress.completedUnitCount = Int64((max(0, min(1, fraction)) * 100).rounded())
                task.updateTitle(title, subtitle: sub)
            }
        }

        Task { @MainActor in
            let ok = await work(report)
            task.progress.completedUnitCount = 100
            task.setTaskCompleted(success: ok)
            self.finishContinuation(ok)
        }
    }

    private func finishContinuation(_ value: Bool?) {
        guard let cont = continuation else { return }
        continuation = nil
        cont.resume(returning: value)
    }
}
