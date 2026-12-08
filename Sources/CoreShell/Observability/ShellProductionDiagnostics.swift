import Foundation
import MetricKit
import UIKit

/// 生产环境诊断报告类型
public enum ShellDiagnosticKind: String, Codable, Equatable, Sendable {
    case metricPayload
    case crashDiagnostic
    case hangDiagnostic
    case cpuException
    case diskWriteException
    case foregroundOOM
}

/// 标准化生产环境诊断上报模型
public struct ShellDiagnosticReport: Codable, Equatable, Sendable {
    public let id: String
    public let kind: ShellDiagnosticKind
    public let timestamp: Date
    public let summary: String
    public let jsonPayload: Data?
    public let metadata: [String: String]

    public init(
        id: String = UUID().uuidString,
        kind: ShellDiagnosticKind,
        timestamp: Date = Date(),
        summary: String,
        jsonPayload: Data? = nil,
        metadata: [String: String] = [:]
    ) {
        self.id = id
        self.kind = kind
        self.timestamp = timestamp
        self.summary = summary
        self.jsonPayload = jsonPayload
        self.metadata = metadata
    }
}

/// 原生 MetricKit 生产环境诊断采集器（Release 构建可用，零第三方依赖）
/// 自动采集系统级 Crash / Hang / CPU / DiskWrite 诊断及每日性能指标
public final class ShellMetricKitCollector: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    public static let shared = ShellMetricKitCollector()

    private let lock = NSLock()
    private var isStarted = false
    private var onReport: (@Sendable (ShellDiagnosticReport) -> Void)?
    private var recentReports: [ShellDiagnosticReport] = []
    private let maxStoredReports = 30

    private override init() {
        super.init()
    }

    /// 启动 MetricKit 订阅（幂等）
    public func start(onReport: (@Sendable (ShellDiagnosticReport) -> Void)? = nil) {
        let shouldAdd: Bool = lock.withLock {
            if let onReport {
                self.onReport = onReport
            }
            if isStarted { return false }
            isStarted = true
            return true
        }
        if shouldAdd {
            MXMetricManager.shared.add(self)
        }
    }

    public func stop() {
        let shouldRemove: Bool = lock.withLock {
            guard isStarted else { return false }
            isStarted = false
            return true
        }
        if shouldRemove {
            MXMetricManager.shared.remove(self)
        }
    }

    public func storedReports() -> [ShellDiagnosticReport] {
        lock.withLock { recentReports }
    }

    public func emitReport(_ report: ShellDiagnosticReport) {
        let handler: (@Sendable (ShellDiagnosticReport) -> Void)? = lock.withLock {
            recentReports.insert(report, at: 0)
            if recentReports.count > maxStoredReports {
                recentReports.removeLast(recentReports.count - maxStoredReports)
            }
            return onReport
        }
        Shell.log.warning("[\(report.kind.rawValue)] \(report.summary)", category: "Diagnostics")
        handler?(report)
    }

    public func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            let report = ShellDiagnosticReport(
                kind: .metricPayload,
                timestamp: payload.timeStampEnd,
                summary: "MetricKit daily payload (\(payload.timeStampBegin) ~ \(payload.timeStampEnd))",
                jsonPayload: payload.jsonRepresentation()
            )
            emitReport(report)
        }
    }

    public func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let rawJSON = payload.jsonRepresentation()
            let crashCount = payload.crashDiagnostics?.count ?? 0
            let hangCount = payload.hangDiagnostics?.count ?? 0
            let cpuCount = payload.cpuExceptionDiagnostics?.count ?? 0
            let diskCount = payload.diskWriteExceptionDiagnostics?.count ?? 0

            if crashCount > 0 {
                emitReport(ShellDiagnosticReport(
                    kind: .crashDiagnostic,
                    timestamp: payload.timeStampEnd,
                    summary: "MetricKit crash diagnostics count=\(crashCount)",
                    jsonPayload: rawJSON,
                    metadata: ["count": "\(crashCount)"]
                ))
            }
            if hangCount > 0 {
                emitReport(ShellDiagnosticReport(
                    kind: .hangDiagnostic,
                    timestamp: payload.timeStampEnd,
                    summary: "MetricKit hang diagnostics count=\(hangCount)",
                    jsonPayload: rawJSON,
                    metadata: ["count": "\(hangCount)"]
                ))
            }
            if cpuCount > 0 {
                emitReport(ShellDiagnosticReport(
                    kind: .cpuException,
                    timestamp: payload.timeStampEnd,
                    summary: "MetricKit CPU exception diagnostics count=\(cpuCount)",
                    jsonPayload: rawJSON,
                    metadata: ["count": "\(cpuCount)"]
                ))
            }
            if diskCount > 0 {
                emitReport(ShellDiagnosticReport(
                    kind: .diskWriteException,
                    timestamp: payload.timeStampEnd,
                    summary: "MetricKit disk write exception diagnostics count=\(diskCount)",
                    jsonPayload: rawJSON,
                    metadata: ["count": "\(diskCount)"]
                ))
            }
        }
    }
}

/// 前台 OOM（FOOM）启发式监测状态快照
public struct ShellFOOMSessionMarker: Codable, Equatable, Sendable {
    public var appVersion: String
    public var osVersion: String
    public var wasInForeground: Bool
    public var didTerminateCleanly: Bool
    public var memoryWarningCount: Int
    public var lastHeartbeat: Date

    public init(
        appVersion: String,
        osVersion: String,
        wasInForeground: Bool,
        didTerminateCleanly: Bool,
        memoryWarningCount: Int,
        lastHeartbeat: Date
    ) {
        self.appVersion = appVersion
        self.osVersion = osVersion
        self.wasInForeground = wasInForeground
        self.didTerminateCleanly = didTerminateCleanly
        self.memoryWarningCount = memoryWarningCount
        self.lastHeartbeat = lastHeartbeat
    }
}

/// 生产环境前台 OOM（FOOM）启发式检测器
/// 通过对比上次会话终止标记、App/OS 版本变更与内存警告记录，识别疑似前台 OOM
public final class ShellFOOMDetector: @unchecked Sendable {
    public static let storageKey = "coreshell.diagnostics.foom_marker"

    private let storage: any ShellKVStorage
    private let clock: any ShellClock
    private let lock = NSLock()
    private var currentMarker: ShellFOOMSessionMarker?

    public init(
        storage: any ShellKVStorage = Shell.kvStorage,
        clock: any ShellClock = SystemShellClock()
    ) {
        self.storage = storage
        self.clock = clock
    }

    /// 冷启动时调用：检查上一次会话是否疑似发生前台 OOM，并写入本次启动标记
    @discardableResult
    public func evaluatePreviousSessionAndMarkLaunch(
        appVersion: String,
        osVersion: String
    ) -> ShellDiagnosticReport? {
        let previous = storage.get(ShellFOOMSessionMarker.self, forKey: Self.storageKey)
        var detectedReport: ShellDiagnosticReport?

        if let previous,
           previous.wasInForeground,
           !previous.didTerminateCleanly,
           previous.appVersion == appVersion,
           previous.osVersion == osVersion {
            detectedReport = ShellDiagnosticReport(
                kind: .foregroundOOM,
                timestamp: clock.now(),
                summary: "Suspected Foreground OOM (app=\(appVersion), os=\(osVersion), memoryWarnings=\(previous.memoryWarningCount))",
                metadata: [
                    "appVersion": previous.appVersion,
                    "osVersion": previous.osVersion,
                    "memoryWarningCount": "\(previous.memoryWarningCount)"
                ]
            )
        }

        let fresh = ShellFOOMSessionMarker(
            appVersion: appVersion,
            osVersion: osVersion,
            wasInForeground: true,
            didTerminateCleanly: false,
            memoryWarningCount: 0,
            lastHeartbeat: clock.now()
        )
        lock.withLock { currentMarker = fresh }
        storage.set(fresh, forKey: Self.storageKey)
        return detectedReport
    }

    public func markDidEnterBackground() {
        updateCurrent { marker in
            marker.wasInForeground = false
            marker.lastHeartbeat = clock.now()
        }
    }

    public func markWillEnterForeground() {
        updateCurrent { marker in
            marker.wasInForeground = true
            marker.lastHeartbeat = clock.now()
        }
    }

    public func markMemoryWarningReceived() {
        updateCurrent { marker in
            marker.memoryWarningCount += 1
            marker.lastHeartbeat = clock.now()
        }
    }

    public func markCleanTermination() {
        updateCurrent { marker in
            marker.didTerminateCleanly = true
            marker.wasInForeground = false
            marker.lastHeartbeat = clock.now()
        }
    }

    private func updateCurrent(_ mutate: (inout ShellFOOMSessionMarker) -> Void) {
        let updated: ShellFOOMSessionMarker? = lock.withLock {
            guard var marker = currentMarker else { return nil }
            mutate(&marker)
            currentMarker = marker
            return marker
        }
        if let updated {
            storage.set(updated, forKey: Self.storageKey)
        }
    }
}
