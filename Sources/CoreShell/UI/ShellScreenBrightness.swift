import UIKit

/// 通用屏幕亮度会话控制器（进入特定页面调节亮度，离开时自动无损恢复系统原始亮度）
/// 适用于阅读器、付款码/二维码高亮页、视频播放器等通用场景
@MainActor
public final class ShellScreenBrightness {
    private var savedBrightness: CGFloat?
    private var isCustomActive = false

    public init() {}

    public var currentBrightness: CGFloat {
        UIScreen.main.brightness
    }

    /// 首次调节时自动快照系统亮度，并设置目标亮度（范围 0.0 ~ 1.0）
    public func setBrightness(_ value: CGFloat) {
        if !isCustomActive {
            savedBrightness = UIScreen.main.brightness
            isCustomActive = true
        }
        UIScreen.main.brightness = min(1.0, max(0.0, value))
    }

    /// 恢复进入页面前的系统原始亮度
    public func restoreSystemBrightness() {
        guard isCustomActive, let savedBrightness else { return }
        UIScreen.main.brightness = savedBrightness
        self.savedBrightness = nil
        self.isCustomActive = false
    }
}
