import Foundation

/// 中文简繁字体脚本目标
public enum ShellChineseScript: String, CaseIterable, Codable, Sendable {
    case simplified
    case traditional

    public var displayName: String {
        switch self {
        case .simplified: return "简体中文"
        case .traditional: return "繁体中文"
        }
    }
}

/// 通用中文简繁互转工具（基于系统 ICU Transform，零第三方依赖且支持离线实时转换）
public enum ShellChineseConverter: Sendable {
    private static let hansToHant = StringTransform(rawValue: "Hans-Hant")
    private static let hantToHans = StringTransform(rawValue: "Hant-Hans")

    /// 将输入文本转换为简体或繁体中文
    public static func convert(_ text: String, to script: ShellChineseScript) -> String {
        guard !text.isEmpty else { return text }
        let transform: StringTransform = (script == .traditional) ? hansToHant : hantToHans
        return text.applyingTransform(transform, reverse: false).or(text)
    }
}
