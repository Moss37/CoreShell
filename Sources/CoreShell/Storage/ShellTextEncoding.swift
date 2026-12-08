import CoreFoundation
import Foundation

/// 通用文本编码探测与解码器（零第三方依赖，自动识别 UTF-8 / UTF-16 BOM / GB18030(GBK)）
public enum ShellTextEncoding: String, CaseIterable, Codable, Sendable {
    case auto
    case utf8
    case gbk
    case utf16

    public var stringEncoding: String.Encoding {
        switch self {
        case .auto, .utf8:
            return .utf8
        case .gbk:
            let cfEnc = CFStringEncodings.GB_18030_2000
            let nsEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEnc.rawValue))
            return String.Encoding(rawValue: nsEnc)
        case .utf16:
            return .utf16
        }
    }

    /// 将原始字节安全解码为字符串（支持自动探测编码，避免中文乱码）
    public static func decode(_ data: Data, preferred: ShellTextEncoding = .auto) -> String? {
        guard !data.isEmpty else { return "" }

        if preferred != .auto {
            if let direct = String(data: data, encoding: preferred.stringEncoding) {
                return stripBOMIfNeeded(direct)
            }
        }

        // 1. BOM 显式识别
        if data.count >= 3, data[0] == 0xEF, data[1] == 0xBB, data[2] == 0xBF {
            if let str = String(data: data.dropFirst(3), encoding: .utf8) {
                return str
            }
        }
        if data.count >= 2 {
            if data[0] == 0xFF, data[1] == 0xFE,
               let str = String(data: data, encoding: .utf16LittleEndian) {
                return stripBOMIfNeeded(str)
            }
            if data[0] == 0xFE, data[1] == 0xFF,
               let str = String(data: data, encoding: .utf16BigEndian) {
                return stripBOMIfNeeded(str)
            }
        }

        // 2. 严格 UTF-8 校验
        if let utf8 = String(data: data, encoding: .utf8) {
            return stripBOMIfNeeded(utf8)
        }

        // 3. 回退 GB18030 / GBK（覆盖绝大多数中文网页与本地 TXT 电子书）
        if let gbk = String(data: data, encoding: ShellTextEncoding.gbk.stringEncoding) {
            return stripBOMIfNeeded(gbk)
        }

        // 4. 最后回退 ISO-Latin-1 保证不返回 nil
        return String(data: data, encoding: .isoLatin1)
    }

    /// 将字符串编码为指定编码字节（支持 GBK URL 编码或本地保存）
    public static func encode(_ text: String, as encoding: ShellTextEncoding) -> Data? {
        text.data(using: encoding.stringEncoding)
    }

    private static func stripBOMIfNeeded(_ text: String) -> String {
        if text.hasPrefix("\u{FEFF}") {
            return String(text.dropFirst())
        }
        return text
    }
}
