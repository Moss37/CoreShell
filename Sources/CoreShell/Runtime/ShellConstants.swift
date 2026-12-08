import Foundation

/// CoreShell 内部与对外默认配置常量中心（集中管理目录名、凭证 Key、网络/重试/防抖与诊断默认阈值）
public enum ShellConstants {
    public enum Storage {
        public static let defaultCacheDirectory = "CoreShellCache"
        public static let defaultUserCacheDirectory = "CoreShellUserCache"
        public static let defaultLogDirectory = "CoreShellLogs"
        public static let defaultLogFilePrefix = "coreshell"
        public static let defaultCredentialKeys = ["auth.access_token", "auth.refresh_token"]
        public static let posixLocaleID = "en_US_POSIX"
        public static let logDayFormat = "yyyy-MM-dd"
        public static let logTimestampFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    }

    public enum Network {
        public static let defaultRequestTimeout: TimeInterval = 30.0
        public static let defaultUploadTimeout: TimeInterval = 60.0
        public static let defaultPingTimeout: TimeInterval = 4.0
        public static let defaultPingInterval: TimeInterval = 10.0
        public static let defaultNodeCooldownSeconds: TimeInterval = 30.0
        public static let defaultNodeJitterMarginMs: Double = 25.0
        public static let defaultBatchConcurrency = 3
        public static let idempotencyHeaderKey = "Idempotency-Key"
    }

    public enum UI {
        public static let defaultToastCooldown: TimeInterval = 1.5
        public static let defaultToastDuration: TimeInterval = 2.0
        public static let redactedPlaceholder = "[REDACTED]"
    }

    public enum Diagnostics {
        public static let maxErrorRecords = 10
        public static let maxTimingSamples = 30
        public static let maxMemoryLogRecords = 200
        public static let maxHitchRecords = 30
        public static let hitchThresholdMs: Double = 250.0
    }
}
