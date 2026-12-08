@testable import CoreShell
import CoreShellTesting
import Foundation
import Security
import XCTest

final class ShellVerifiableStorageTests: XCTestCase {

    // MARK: - 1. Keychain 凭证原位更新与失败保旧

    func testKeychainInPlaceUpdatePreservesOldCredentialWhenUpdateFailsAndRebuiltInstanceReadsOldValue() throws {
        let backend = FaultInjectingKeychainBackend()
        let keychain = SystemKeychainStorage(service: "com.coreshell.test.auth", backend: backend)

        // 1) 首次创建走 SecItemAdd，绝不调用 SecItemDelete
        try keychain.setString("token-v1", forKey: "access_token")
        XCTAssertEqual(backend.addCount, 1)
        XCTAssertEqual(backend.deleteCount, 0)
        XCTAssertEqual(try keychain.string(forKey: "access_token"), "token-v1")

        // 2) 更新已有项走 SecItemUpdate 原位更新，不删旧项、不重新 Add
        try keychain.setString("token-v2", forKey: "access_token", accessibility: .whenUnlockedThisDeviceOnly)
        XCTAssertEqual(backend.addCount, 1)
        XCTAssertEqual(backend.deleteCount, 0)
        XCTAssertEqual(try keychain.string(forKey: "access_token"), "token-v2")

        // 3) 注入下一次更新失败：抛出 osStatus，且绝不删除旧凭证
        backend.failNextUpdate(with: errSecInteractionNotAllowed)
        XCTAssertThrowsError(try keychain.setString("token-v3", forKey: "access_token")) { error in
            XCTAssertEqual(error as? ShellKeychainError, .osStatus(errSecInteractionNotAllowed))
        }
        XCTAssertEqual(backend.deleteCount, 0)

        // 4) 重建新实例读回：旧凭证依然完整可读
        let rebuilt = SystemKeychainStorage(service: "com.coreshell.test.auth", backend: backend)
        XCTAssertEqual(try rebuilt.string(forKey: "access_token"), "token-v2")
    }

    func testKeychainBiometricUpdateFailurePreservesExistingCredentialAcrossRebuiltInstance() async throws {
        let backend = FaultInjectingKeychainBackend()
        let keychain = SystemKeychainStorage(service: "com.coreshell.test.bio", backend: backend)

        // 首次创建生物识别保护凭证
        try await keychain.setBiometricString("bio-secret-v1", forKey: "bio_token")
        XCTAssertEqual(backend.addCount, 1)
        XCTAssertEqual(backend.deleteCount, 0)

        // 注入下一次更新失败：必须抛出错误且保留旧值
        backend.failNextUpdate(with: errSecAuthFailed)
        do {
            try await keychain.setBiometricString("bio-secret-v2", forKey: "bio_token")
            XCTFail("Expected biometric update failure")
        } catch let error as ShellKeychainError {
            XCTAssertEqual(error, .osStatus(errSecAuthFailed))
        }
        XCTAssertEqual(backend.deleteCount, 0)

        // 重建新实例读回：旧凭证仍在生物识别命名空间且保持 AccessControl
        XCTAssertEqual(backend.storedString(service: "com.coreshell.test.bio.biometric", account: "bio_token"), "bio-secret-v1")
        XCTAssertEqual(backend.storedHasAccessControl(service: "com.coreshell.test.bio.biometric", account: "bio_token"), true)
    }

    func testKeychainSameKeyPlainAndBiometricDoNotDowngradeProtection() async throws {
        let backend = FaultInjectingKeychainBackend()
        let service = "com.coreshell.test.isolation"
        let keychain = SystemKeychainStorage(service: service, backend: backend)

        // 同一 key 先存普通凭证，再存生物识别凭证
        try keychain.setString("plain-v1", forKey: "shared_key")
        XCTAssertEqual(backend.storedHasAccessControl(service: service, account: "shared_key"), false)

        try await keychain.setBiometricString("bio-v1", forKey: "shared_key")

        // 生物识别条目位于独立命名空间且确实附带 AccessControl（绝非静默更新普通条目）
        XCTAssertEqual(backend.storedHasAccessControl(service: "\(service).biometric", account: "shared_key"), true)
        XCTAssertEqual(backend.storedString(service: "\(service).biometric", account: "shared_key"), "bio-v1")
        // 普通条目未被意外破坏
        XCTAssertEqual(try keychain.string(forKey: "shared_key"), "plain-v1")
    }

    // MARK: - 2. ShellDiskCache 严格写入、故障回滚与重建实例读回

    func testDiskCacheStrictWriteDistinguishesErrorsAndPreservesOldValueAndTTLAcrossRebuiltInstance() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "VerifiableDiskCache")
        let clock = TestClock(initialDate: Date(timeIntervalSince1970: 1_700_000_000))
        let v1 = Data("payload-v1".utf8)
        let v2 = Data("payload-v2-longer".utf8)

        do {
            let faultIO = FaultInjectingDiskCacheFileIO()
            let cache = ShellDiskCache(
                directoryName: "StrictCache",
                maxBytes: 64,
                maxMemoryBytes: 64,
                baseDirectory: sandbox.rootURL,
                clock: clock,
                fileIO: faultIO
            )

            try await cache.setStrict(v1, forKey: "profile", ttl: 60)
            let cachedV1 = await cache.data(forKey: "profile")
            XCTAssertEqual(cachedV1, v1)

            // 1) 超预算写入：明确抛出 .exceedsBudget，且不破坏旧值
            let oversized = Data(repeating: 0xAA, count: 128)
            do {
                try await cache.setStrict(oversized, forKey: "profile", ttl: 60)
                XCTFail("Expected .exceedsBudget")
            } catch let error as ShellDiskCacheError {
                XCTAssertEqual(error, .exceedsBudget(byteCount: 128, maxBytes: 64))
            }

            // 2) 数据文件写入失败：明确抛出 .dataWriteFailed，旧值完好
            faultIO.failNextDataWrite(message: "disk full")
            do {
                try await cache.setStrict(v2, forKey: "profile", ttl: 300)
                XCTFail("Expected .dataWriteFailed")
            } catch let error as ShellDiskCacheError {
                XCTAssertEqual(error, .dataWriteFailed(underlying: "disk full"))
            }
            let afterDataFail = await cache.data(forKey: "profile")
            XCTAssertEqual(afterDataFail, v1)

            // 3) 索引提交失败：明确抛出 .indexCommitFailed，回滚未提交新文件，旧值与旧 TTL 完整保留
            faultIO.failNextIndexCommit(message: "index io error")
            do {
                try await cache.setStrict(v2, forKey: "profile", ttl: 300)
                XCTFail("Expected .indexCommitFailed")
            } catch let error as ShellDiskCacheError {
                XCTAssertEqual(error, .indexCommitFailed(underlying: "index io error"))
            }
            let afterIndexFail = await cache.data(forKey: "profile")
            XCTAssertEqual(afterIndexFail, v1)

            // 便捷 Bool 接口在索引提交失败时同样必须返回 false（不能假阳性返回 true）
            faultIO.failNextIndexCommit(message: "index io error 2")
            let boolResult = await cache.set(v2, forKey: "profile", ttl: 300)
            XCTAssertFalse(boolResult)

            // 校验磁盘目录中仅有 1 个索引文件 + 1 个旧数据文件，无未提交的新文件残留
            let diskFiles = try FileManager.default.contentsOfDirectory(at: cache.directoryURL, includingPropertiesForKeys: nil)
            XCTAssertEqual(diskFiles.count, 2)
        }

        // 4) 重建全新 ShellDiskCache 实例（使用默认 SystemDiskCacheFileIO）从真实磁盘读回：
        //    - 在原 60s TTL 内仍能读回 v1
        let rebuilt = ShellDiskCache(
            directoryName: "StrictCache",
            maxBytes: 64,
            maxMemoryBytes: 64,
            baseDirectory: sandbox.rootURL,
            clock: clock
        )
        let rebuiltBeforeExpiry = await rebuilt.data(forKey: "profile")
        XCTAssertEqual(rebuiltBeforeExpiry, v1)

        //    - 推进时钟超过原 60s TTL（61s），证明旧 TTL 未被失败的 300s 覆盖污染
        clock.advance(by: 61)
        let rebuiltAfterExpiry = await rebuilt.data(forKey: "profile")
        XCTAssertNil(rebuiltAfterExpiry)
    }

    func testDiskCacheStrictWriteSuccessRecoversDataAndTTLAfterRebuildingInstance() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "VerifiableDiskCacheSuccess")
        let clock = TestClock(initialDate: Date(timeIntervalSince1970: 1_700_000_000))

        do {
            let writer = ShellDiskCache(
                directoryName: "CommittedCache",
                maxBytes: 1024,
                maxMemoryBytes: 1024,
                baseDirectory: sandbox.rootURL,
                clock: clock
            )
            try await writer.setStrict(Data("committed-v1".utf8), forKey: "session_meta", ttl: 120)
        }

        // 重建全新实例（冷启动恢复）验证数据与 TTL
        clock.advance(by: 60)
        let reader1 = ShellDiskCache(
            directoryName: "CommittedCache",
            maxBytes: 1024,
            maxMemoryBytes: 1024,
            baseDirectory: sandbox.rootURL,
            clock: clock
        )
        let recovered = await reader1.data(forKey: "session_meta")
        XCTAssertEqual(recovered, Data("committed-v1".utf8))

        // 超过 120s 后再次重建实例，应判定过期并清理
        clock.advance(by: 61)
        let reader2 = ShellDiskCache(
            directoryName: "CommittedCache",
            maxBytes: 1024,
            maxMemoryBytes: 1024,
            baseDirectory: sandbox.rootURL,
            clock: clock
        )
        let expired = await reader2.data(forKey: "session_meta")
        XCTAssertNil(expired)
    }

    // MARK: - 3. 破坏性读取路径回归与存储健康诊断

    /// P1 复现回归：索引暂时不可读时绝不删除数据文件、绝不回写空索引；恢复正常 I/O 后原数据与 TTL 均完整可读
    func testDiskCacheTemporaryIndexReadFailureDoesNotDeleteFilesOrOverwriteEmptyIndex() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "IndexReadRecovery")
        let clock = TestClock(initialDate: Date(timeIntervalSince1970: 1_700_000_000))
        let payload = Data([0x01, 0x02, 0x03])

        // 1) 先正常写入 3 字节数据（TTL 120s）并释放实例
        do {
            let writer = ShellDiskCache(
                directoryName: "IndexRecovery",
                maxBytes: 1024,
                maxMemoryBytes: 1024,
                baseDirectory: sandbox.rootURL,
                clock: clock
            )
            try await writer.setStrict(payload, forKey: "k", ttl: 120)
        }

        // 2) 注入索引读取失败重新打开：必须 0 次删除文件、0 次回写空索引，并报告准确诊断
        do {
            let faultIO = FaultInjectingDiskCacheFileIO()
            faultIO.failNextIndexRead(message: "device locked")
            let degraded = ShellDiskCache(
                directoryName: "IndexRecovery",
                maxBytes: 1024,
                maxMemoryBytes: 1024,
                baseDirectory: sandbox.rootURL,
                clock: clock,
                fileIO: faultIO
            )

            let diag = await degraded.diagnostics()
            XCTAssertEqual(diag.indexStatus, .temporarilyUnreadable(reason: "device locked"))
            XCTAssertTrue(diag.cleanupSkipped)
            XCTAssertEqual(faultIO.removeCount, 0)
            XCTAssertEqual(faultIO.indexCommitCount, 0)

            // 再次读取若仍失败应抛 .indexUnavailable 而非返回 nil
            faultIO.failNextIndexRead(message: "still locked")
            do {
                _ = try await degraded.readStrict(forKey: "k")
                XCTFail("Expected .indexUnavailable")
            } catch let error as ShellDiskCacheError {
                XCTAssertEqual(error, .indexUnavailable(status: .temporarilyUnreadable(reason: "still locked")))
            }
            XCTAssertEqual(faultIO.removeCount, 0)
            XCTAssertEqual(faultIO.indexCommitCount, 0)
        }

        // 3) 恢复正常 I/O 重建新实例：原 3 字节数据与 120s TTL 完整恢复
        clock.advance(by: 60)
        let recovered = ShellDiskCache(
            directoryName: "IndexRecovery",
            maxBytes: 1024,
            maxMemoryBytes: 1024,
            baseDirectory: sandbox.rootURL,
            clock: clock
        )
        let readBack = try await recovered.readStrict(forKey: "k")
        XCTAssertEqual(readBack, payload)
        let healthyDiag = await recovered.diagnostics()
        XCTAssertEqual(healthyDiag.indexStatus, .loaded(entryCount: 1))
        XCTAssertFalse(healthyDiag.cleanupSkipped)

        clock.advance(by: 61)
        let afterTTL = try await recovered.readStrict(forKey: "k")
        XCTAssertNil(afterTTL)
    }

    /// P1 复现回归：单个数据文件暂时不可读时绝不移除索引映射；严格读取抛错，恢复后原数据仍可读
    func testDiskCacheTemporaryDataFileReadFailurePreservesIndexMappingAndRecovers() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "DataReadRecovery")
        let clock = TestClock(initialDate: Date(timeIntervalSince1970: 1_700_000_000))
        let payload = Data([0x04, 0x05, 0x06])

        do {
            let faultIO = FaultInjectingDiskCacheFileIO()
            let cache = ShellDiskCache(
                directoryName: "DataRecovery",
                maxBytes: 1024,
                maxMemoryBytes: 1024,
                baseDirectory: sandbox.rootURL,
                clock: clock,
                fileIO: faultIO
            )
            try await cache.setStrict(payload, forKey: "k", ttl: 300)
            await cache.clearMemory()

            // 注入数据文件读取失败：严格读取抛 .dataReadFailed，不删索引
            faultIO.failNextDataRead(message: "transient EACCES")
            do {
                _ = try await cache.readStrict(forKey: "k")
                XCTFail("Expected .dataReadFailed")
            } catch let error as ShellDiskCacheError {
                XCTAssertEqual(error, .dataReadFailed(underlying: "transient EACCES"))
            }

            let diag = await cache.diagnostics()
            XCTAssertEqual(diag.readFailureCount, 1)
            XCTAssertEqual(diag.lastReadFailureCategory, "dataReadFailed")

            // I/O 恢复后同一实例立即读回成功
            let recoveredSameInstance = try await cache.readStrict(forKey: "k")
            XCTAssertEqual(recoveredSameInstance, payload)
        }

        // 重建新实例冷启动读回同样完整
        let rebuilt = ShellDiskCache(
            directoryName: "DataRecovery",
            maxBytes: 1024,
            maxMemoryBytes: 1024,
            baseDirectory: sandbox.rootURL,
            clock: clock
        )
        let recoveredRebuilt = try await rebuilt.readStrict(forKey: "k")
        XCTAssertEqual(recoveredRebuilt, payload)
    }

    /// P2 验收：传入自定义 fileIO 时同样参与同目录协调，交错写入不同 key 不互盖索引；不兼容 fileIO 严格打开报错
    func testDiskCacheCustomFileIOSharesDirectoryCoordinatorAndDetectsIncompatibleFileIO() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "CustomFileIOCoord")
        let clock = TestClock(initialDate: Date(timeIntervalSince1970: 1_700_000_000))
        let sharedIO = FaultInjectingDiskCacheFileIO()

        do {
            let cacheA = ShellDiskCache(
                directoryName: "SharedCustomIO",
                maxBytes: 2048,
                maxMemoryBytes: 2048,
                baseDirectory: sandbox.rootURL,
                clock: clock,
                fileIO: sharedIO
            )
            let cacheB = ShellDiskCache(
                directoryName: "SharedCustomIO",
                maxBytes: 2048,
                maxMemoryBytes: 2048,
                baseDirectory: sandbox.rootURL,
                clock: clock,
                fileIO: sharedIO
            )

            try await cacheA.setStrict(Data("value-A".utf8), forKey: "keyA", ttl: 300)
            try await cacheB.setStrict(Data("value-B".utf8), forKey: "keyB", ttl: 300)

            // 同一目录已有活跃实例时，使用不兼容的另一个 fileIO 严格打开应明确报错
            let conflictingIO = FaultInjectingDiskCacheFileIO()
            XCTAssertThrowsError(
                try ShellDiskCache.openStrict(
                    directoryName: "SharedCustomIO",
                    maxBytes: 2048,
                    maxMemoryBytes: 2048,
                    baseDirectory: sandbox.rootURL,
                    clock: clock,
                    fileIO: conflictingIO
                )
            ) { error in
                guard case .incompatibleDirectoryFileIO = error as? ShellDiskCacheError else {
                    XCTFail("Expected .incompatibleDirectoryFileIO, got \(error)")
                    return
                }
            }
        }

        // 第三个默认实例冷启动验收：A 与 B 交错写入的两个 key 全部完好
        let coldStart = ShellDiskCache(
            directoryName: "SharedCustomIO",
            maxBytes: 2048,
            maxMemoryBytes: 2048,
            baseDirectory: sandbox.rootURL,
            clock: clock
        )
        let valA = try await coldStart.readStrict(forKey: "keyA")
        let valB = try await coldStart.readStrict(forKey: "keyB")
        XCTAssertEqual(valA, Data("value-A".utf8))
        XCTAssertEqual(valB, Data("value-B".utf8))
    }

    /// 诊断验收：未知版本的索引跳过清理，绝不删除未知版本数据文件
    func testDiskCacheUnsupportedIndexVersionSkipsCleanupAndReportsDiagnostics() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "FutureIndexVersion")
        let dir = sandbox.rootURL.appendingPathComponent("FutureCache", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let futureDataFile = dir.appendingPathComponent("future_blob_001")
        try Data("future-data".utf8).write(to: futureDataFile)
        let futureIndex = dir.appendingPathComponent("_coreshell_cache_index_v1.json")
        try Data("{\"version\":99,\"entries\":{}}".utf8).write(to: futureIndex)

        let cache = ShellDiskCache(
            directoryName: "FutureCache",
            maxBytes: 1024,
            maxMemoryBytes: 1024,
            baseDirectory: sandbox.rootURL
        )
        let diag = await cache.diagnostics()
        XCTAssertEqual(diag.indexStatus, .unsupportedVersion(found: 99, supported: 1))
        XCTAssertTrue(diag.cleanupSkipped)
        XCTAssertTrue(FileManager.default.fileExists(atPath: futureDataFile.path))
    }
}
