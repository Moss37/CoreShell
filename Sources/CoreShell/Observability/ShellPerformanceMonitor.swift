#if DEBUG
import Darwin
import Foundation
import UIKit

/// 实时性能采样快照（FPS / 内存 MB / CPU %）
public struct ShellPerformanceSample: Equatable, Sendable {
    public let fps: Int
    public let memoryMB: Double
    public let cpuPercent: Double
    public let timestamp: Date

    public init(fps: Int, memoryMB: Double, cpuPercent: Double, timestamp: Date = Date()) {
        self.fps = fps
        self.memoryMB = memoryMB
        self.cpuPercent = cpuPercent
        self.timestamp = timestamp
    }

    public var compactText: String {
        String(format: "%d FPS · %.1f MB · %.0f%%", fps, memoryMB, cpuPercent)
    }
}

/// 主线程卡顿记录
public struct ShellMainThreadHitchRecord: Equatable, Sendable {
    public let timestamp: Date
    public let durationMs: Double

    public init(timestamp: Date = Date(), durationMs: Double) {
        self.timestamp = timestamp
        self.durationMs = durationMs
    }
}

/// 启动任务耗时记录
public struct ShellLaunchTaskMetricRecord: Equatable, Sendable {
    public let identifier: String
    public let durationMs: Double
    public let succeeded: Bool
    public let timestamp: Date

    public init(identifier: String, durationMs: Double, succeeded: Bool, timestamp: Date = Date()) {
        self.identifier = identifier
        self.durationMs = durationMs
        self.succeeded = succeeded
        self.timestamp = timestamp
    }
}

/// 线程安全的性能记录仓库（存储卡顿样本与冷启动任务耗时）
public actor ShellPerformanceStore {
    public static let shared = ShellPerformanceStore()

    private var hitches: [ShellMainThreadHitchRecord] = []
    private var launchTasks: [ShellLaunchTaskMetricRecord] = []
    private let maxHitchCount: Int

    public init(maxHitchCount: Int = 30) {
        self.maxHitchCount = max(1, maxHitchCount)
    }

    public func recordHitch(durationMs: Double, timestamp: Date = Date()) {
        hitches.insert(ShellMainThreadHitchRecord(timestamp: timestamp, durationMs: durationMs), at: 0)
        if hitches.count > maxHitchCount {
            hitches.removeLast(hitches.count - maxHitchCount)
        }
    }

    public func recentHitches() -> [ShellMainThreadHitchRecord] {
        hitches
    }

    public func recordLaunchTask(identifier: String, durationMs: Double, succeeded: Bool) {
        launchTasks.append(
            ShellLaunchTaskMetricRecord(
                identifier: identifier,
                durationMs: durationMs,
                succeeded: succeeded
            )
        )
    }

    public func launchTaskRecords() -> [ShellLaunchTaskMetricRecord] {
        launchTasks
    }

    public func clearHitches() {
        hitches.removeAll()
    }

    public func resetAll() {
        hitches.removeAll()
        launchTasks.removeAll()
    }
}

/// 调试期性能监控器（CADisplayLink FPS + Mach 内存/CPU 采集 + 主线程卡顿看门狗 + 可拖动悬浮条）
@MainActor
public final class ShellPerformanceMonitor {
    public static let shared = ShellPerformanceMonitor()

    private nonisolated(unsafe) var displayLink: CADisplayLink?
    private nonisolated(unsafe) var hitchTask: Task<Void, Never>?
    private var frameCount = 0
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var currentFPS = 60

    public private(set) var latestSample = ShellPerformanceSample(fps: 60, memoryMB: 0, cpuPercent: 0)
    public private(set) var isHUDVisible = false
    public var onSampleUpdate: (@MainActor (ShellPerformanceSample) -> Void)?

    private weak var hudView: ShellPerformanceHUDView?

    public init() {}

    deinit {
        displayLink?.invalidate()
        hitchTask?.cancel()
    }

    public func startSampling() {
        guard displayLink == nil else { return }
        lastFrameTimestamp = 0
        frameCount = 0

        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link

        startHitchWatchdog()
    }

    public func stopSampling() {
        displayLink?.invalidate()
        displayLink = nil
        hitchTask?.cancel()
        hitchTask = nil
    }

    public func setPerformanceHUDVisible(_ visible: Bool, in window: UIWindow? = nil) {
        if visible {
            startSampling()
            guard let targetWindow = window.orOptional(UIApplication.shellKeyWindow) else {
                isHUDVisible = true
                return
            }
            if hudView == nil {
                let hud = ShellPerformanceHUDView()
                let topOffset = targetWindow.safeAreaInsets.top + 8
                hud.frame = CGRect(x: 16, y: max(48, topOffset), width: 210, height: 28)
                targetWindow.addSubview(hud)
                hudView = hud
            }
            hudView?.update(with: currentSnapshot())
            isHUDVisible = true
        } else {
            hudView?.removeFromSuperview()
            hudView = nil
            isHUDVisible = false
            stopSampling()
        }
    }

    public func currentSnapshot() -> ShellPerformanceSample {
        let sample = ShellPerformanceSample(
            fps: currentFPS,
            memoryMB: Self.currentMemoryFootprintMB(),
            cpuPercent: Self.currentCPUUsagePercent()
        )
        latestSample = sample
        return sample
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        if lastFrameTimestamp == 0 {
            lastFrameTimestamp = link.timestamp
            return
        }
        frameCount += 1
        let delta = link.timestamp - lastFrameTimestamp
        if delta >= 1.0 {
            currentFPS = min(120, max(1, Int(round(Double(frameCount) / delta))))
            frameCount = 0
            lastFrameTimestamp = link.timestamp
            let sample = currentSnapshot()
            hudView?.update(with: sample)
            onSampleUpdate?(sample)
        }
    }

    private func startHitchWatchdog(thresholdMs: Double = 250.0) {
        hitchTask?.cancel()
        hitchTask = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { break }

                let probeStart = CFAbsoluteTimeGetCurrent()
                await MainActor.run { }
                let delayMs = (CFAbsoluteTimeGetCurrent() - probeStart) * 1000.0
                if delayMs >= thresholdMs {
                    await ShellPerformanceStore.shared.recordHitch(durationMs: delayMs)
                }
            }
        }
    }

    // MARK: - Mach 底层系统指标采集

    public nonisolated static func currentMemoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let result: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }

    public nonisolated static func currentCPUUsagePercent() -> Double {
        var threadList: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &threadList, &threadCount) == KERN_SUCCESS,
              let list = threadList else {
            return 0
        }
        defer {
            let size = vm_size_t(Int(threadCount) * MemoryLayout<thread_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: list), size)
        }

        var totalCPU = 0.0
        for index in 0..<Int(threadCount) {
            var threadInfo = thread_basic_info()
            var infoCount = mach_msg_type_number_t(THREAD_INFO_MAX)
            let kr: kern_return_t = withUnsafeMutablePointer(to: &threadInfo) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) { intPtr in
                    thread_info(list[index], thread_flavor_t(THREAD_BASIC_INFO), intPtr, &infoCount)
                }
            }
            if kr == KERN_SUCCESS && (threadInfo.flags & TH_FLAGS_IDLE) == 0 {
                totalCPU += (Double(threadInfo.cpu_usage) / Double(TH_USAGE_SCALE)) * 100.0
            }
        }
        return totalCPU
    }
}

/// 可拖动半透明性能悬浮条（实时显示 FPS · RAM · CPU）
@MainActor
public final class ShellPerformanceHUDView: UIView {
    private let label = UILabel()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.78)
        layer.cornerRadius = 14
        layer.masksToBounds = true

        label.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        label.textColor = .systemGreen
        label.textAlignment = .center
        label.text = "60 FPS · -- MB · --%"
        addSubview(label)
        label.shell.pinEdges(to: self, inset: 4)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func update(with sample: ShellPerformanceSample) {
        label.text = sample.compactText
        if sample.fps < 30 {
            label.textColor = .systemRed
        } else if sample.fps < 50 {
            label.textColor = .systemOrange
        } else {
            label.textColor = .systemGreen
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let superview else { return }
        let translation = gesture.translation(in: superview)
        center = CGPoint(
            x: min(max(bounds.width / 2, center.x + translation.x), superview.bounds.width - bounds.width / 2),
            y: min(max(bounds.height / 2 + 20, center.y + translation.y), superview.bounds.height - bounds.height / 2 - 20)
        )
        gesture.setTranslation(.zero, in: superview)
    }
}
#endif
