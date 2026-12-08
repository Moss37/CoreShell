import CryptoKit
import Foundation

public enum ShellCryptoError: Error, Equatable, Sendable {
    case encryptionFailed
    case decryptionFailed
}

/// 基于 Apple CryptoKit 的零依赖加密与签名工具（SHA-256 / HMAC-SHA256 / AES-GCM）
public enum ShellCrypto {
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    /// 内存有界流式计算本地文件 SHA-256 十六进制摘要（默认 64KB 分块，支持中途协作式取消）
    public static func sha256Hex(ofFileAt fileURL: URL, chunkSize: Int = 65_536) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        let readSize = max(4_096, chunkSize)
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: readSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func hmacSHA256Hex(message: Data, key: Data) -> String {
        let symmetricKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: symmetricKey)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    public static func hmacSHA256Hex(message: String, secret: String) -> String {
        hmacSHA256Hex(message: Data(message.utf8), key: Data(secret.utf8))
    }

    public static func generateSymmetricKey(bits: Int = 256) -> SymmetricKey {
        let size: SymmetricKeySize = switch bits {
        case 128: .bits128
        case 192: .bits192
        default: .bits256
        }
        return SymmetricKey(size: size)
    }

    public static func aesGCMSeal(_ plaintext: Data, using key: SymmetricKey) throws -> Data {
        do {
            let sealed = try AES.GCM.seal(plaintext, using: key)
            guard let combined = sealed.combined else {
                throw ShellCryptoError.encryptionFailed
            }
            return combined
        } catch {
            throw ShellCryptoError.encryptionFailed
        }
    }

    public static func aesGCMOpen(_ combined: Data, using key: SymmetricKey) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw ShellCryptoError.decryptionFailed
        }
    }
}
