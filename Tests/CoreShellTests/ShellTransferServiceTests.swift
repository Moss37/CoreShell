import CoreShell
import CoreShellTesting
import Foundation
import XCTest

final class ShellTransferServiceTests: XCTestCase {

    // MARK: - 1. 离开页面再返回仍能观察同一任务最新进度，页面取消订阅不中断传输

    func testLeavingPageAndReturningContinuesObservingSameTransferProgress() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "TransferReenter")
        let clock = TestClock()
        let driver = ControllableTransferDriver()
        let service = sandbox.makeTransferService(driver: driver, clock: clock)

        let sourceURL = URL(string: "https://cdn.example.com/packages/AppV1.ipa")!
        let destinationURL = sandbox.fileURL("AppV1.ipa")

        let initial = await service.enqueue(
            ShellTransferRequest(
                sourceURL: sourceURL,
                destinationURL: destinationURL,
                displayName: "AppV1"
            )
        )
        await driver.waitForStart(of: sourceURL)

        // 模拟页面 A 进入并订阅进度，等待收到 25%
        let streamA = await service.updates(for: initial.id)
        let firstPageReceived25 = expectation(description: "First page observed 25% progress")
        let pageASubscription = Task {
            for await snapshot in streamA {
                if snapshot.state.progress?.bytesTransferred == 25 {
                    firstPageReceived25.fulfill()
                    break
                }
            }
        }

        try await driver.emitProgress(
            for: sourceURL,
            chunk: Data(repeating: 0x11, count: 25),
            bytesTransferred: 25,
            totalBytes: 100
        )
        await fulfillment(of: [firstPageReceived25], timeout: 2.0)

        // 模拟用户离开页面 A：取消页面订阅 Task，底层传输必须保持活跃
        pageASubscription.cancel()
        _ = await pageASubscription.value

        // 页面不在前台期间，传输继续推进到 75%
        clock.advance(by: 3)
        try await driver.emitProgress(
            for: sourceURL,
            chunk: Data(repeating: 0x22, count: 50),
            bytesTransferred: 75,
            totalBytes: 100
        )

        // 确定性确认服务内快照已更新到 75%
        var snapshotWhileAway = await service.task(id: initial.id)
        for _ in 0..<20 where snapshotWhileAway?.state.progress?.bytesTransferred != 75 {
            await Task.yield()
            snapshotWhileAway = await service.task(id: initial.id)
        }
        XCTAssertEqual(snapshotWhileAway?.state.progress?.bytesTransferred, 75)

        // 模拟用户重新进入下载页（页面 B）：订阅同一任务 ID，立即拿到 75% 快照并持续观察到 100% 完成
        let streamB = await service.updates(for: initial.id)
        let secondPageObserved75 = expectation(description: "Re-entered page immediately received 75%")
        let secondPageObservedDone = expectation(description: "Re-entered page observed completion")

        let pageBSubscription = Task {
            var didFulfill75 = false
            for await snapshot in streamB {
                if !didFulfill75, snapshot.state.progress?.bytesTransferred == 75 {
                    didFulfill75 = true
                    secondPageObserved75.fulfill()
                }
                if case .succeeded = snapshot.state {
                    secondPageObservedDone.fulfill()
                    break
                }
            }
        }

        await fulfillment(of: [secondPageObserved75], timeout: 2.0)

        let fullPayload = Data(repeating: 0xAB, count: 100)
        try await driver.complete(for: sourceURL, data: fullPayload)
        await fulfillment(of: [secondPageObservedDone], timeout: 2.0)
        _ = await pageBSubscription.value

        XCTAssertEqual(try Data(contentsOf: destinationURL), fullPayload)
        XCTAssertEqual(sandbox.stagingFileCount(), 0)
    }

    // MARK: - 2. 取消传输立即清理临时文件，且绝不损坏已有目标文件

    func testCancellationCleansStagingAndPreservesExistingTargetFileIntact() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "TransferCancel")
        let driver = ControllableTransferDriver()
        let service = sandbox.makeTransferService(driver: driver)

        let sourceURL = URL(string: "https://cdn.example.com/packages/Existing.ipa")!
        let destinationURL = sandbox.fileURL("Existing.ipa")
        let existingValidBytes = Data("EXISTING-VALID-BINARY-DO-NOT-CORRUPT".utf8)
        try existingValidBytes.write(to: destinationURL, options: .atomic)

        let enqueued = await service.enqueue(
            ShellTransferRequest(
                sourceURL: sourceURL,
                destinationURL: destinationURL,
                displayName: "Existing"
            )
        )
        await driver.waitForStart(of: sourceURL)

        // 真实向临时 .part 文件写入半截数据
        try await driver.emitProgress(
            for: sourceURL,
            chunk: Data("HALF-DOWNLOADED-NEW-CONTENT".utf8),
            bytesTransferred: 27,
            totalBytes: 200
        )
        XCTAssertEqual(sandbox.stagingFileCount(), 1)

        // 用户取消下载
        let cancelled = await service.cancel(id: enqueued.id)
        XCTAssertEqual(cancelled?.state, .cancelled)

        // 临时文件必须被清理，目标路径原有文件字节级完好无损
        XCTAssertEqual(sandbox.stagingFileCount(), 0)
        XCTAssertEqual(try Data(contentsOf: destinationURL), existingValidBytes)
    }

    // MARK: - 3. 失败清理临时文件，重试复用同一任务 ID 且不产生重复文件或重复记录

    func testFailureAndRetryReuseTaskIDCleanDirtyStagingAndNeverProduceDuplicateFiles() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "TransferRetry")
        let clock = TestClock()
        let driver = ControllableTransferDriver()
        let service = sandbox.makeTransferService(driver: driver, clock: clock)

        let sourceURL = URL(string: "https://cdn.example.com/books/chapter_bundle.zip")!
        let destinationURL = sandbox.fileURL("chapter_bundle.zip")
        let stream = await service.updates()

        let failedExp = expectation(description: "First attempt failed")
        let succeededExp = expectation(description: "Retry attempt succeeded")

        let observer = Task {
            for await snapshot in stream {
                if case .failed(.networkUnavailable) = snapshot.state {
                    failedExp.fulfill()
                }
                if case .succeeded = snapshot.state {
                    succeededExp.fulfill()
                    break
                }
            }
        }

        let initial = await service.enqueue(
            ShellTransferRequest(
                sourceURL: sourceURL,
                destinationURL: destinationURL,
                displayName: "ChapterBundle",
                deduplicationKey: "book:1001:bundle"
            )
        )
        await driver.waitForStart(of: sourceURL)

        // 活跃期间再次用同 deduplicationKey 或同目标路径入队，必须幂等复用同一任务 ID
        let duplicateEnqueue = await service.enqueue(
            ShellTransferRequest(
                sourceURL: sourceURL,
                destinationURL: destinationURL,
                displayName: "ChapterBundle",
                deduplicationKey: "book:1001:bundle"
            )
        )
        XCTAssertEqual(duplicateEnqueue.id, initial.id)
        let countDuringActive = await service.allTasks().count
        XCTAssertEqual(countDuringActive, 1)

        // 第 1 次尝试注入脏临时文件后失败
        await driver.fail(
            for: sourceURL,
            error: .networkUnavailable,
            dirtyStagingBytes: Data("CORRUPTED-PARTIAL-ZIP".utf8)
        )
        await fulfillment(of: [failedExp], timeout: 2.0)

        XCTAssertEqual(sandbox.stagingFileCount(), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationURL.path))

        // 调用 retry(id:) 原地重试：任务 ID 不变、总记录数仍为 1、attemptCount 变为 2
        clock.advance(by: 10)
        let expectedZip = Data("VALID-FINAL-ZIP-ARCHIVE-BYTES".utf8)
        await driver.enqueuePreset(.succeed(expectedZip), for: sourceURL)

        let retried = await service.retry(id: initial.id)
        XCTAssertEqual(retried?.id, initial.id)
        await fulfillment(of: [succeededExp], timeout: 2.0)
        _ = await observer.value

        let allTasks = await service.allTasks()
        XCTAssertEqual(allTasks.count, 1)
        XCTAssertEqual(allTasks.first?.id, initial.id)
        XCTAssertEqual(allTasks.first?.attemptCount, 2)

        let downloadedFiles = try FileManager.default.contentsOfDirectory(
            at: sandbox.downloadsURL,
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(downloadedFiles.count, 1)
        XCTAssertEqual(try Data(contentsOf: destinationURL), expectedZip)
        XCTAssertEqual(sandbox.stagingFileCount(), 0)
    }

    // MARK: - 4. 并发槽位上限调度 + TestClock 零等待驱动自动退避重试与 TTL 过期

    func testConcurrencyQueueSlotsTestClockBackoffAndCacheTTLExpiration() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "TransferQueueClock")
        let clock = TestClock()
        let driver = ControllableTransferDriver()
        let service = sandbox.makeTransferService(driver: driver, maxConcurrentTransfers: 1, clock: clock)

        let url1 = URL(string: "https://cdn.example.com/pkg1.ipa")!
        let url2 = URL(string: "https://cdn.example.com/pkg2.ipa")!

        // maxConcurrentTransfers = 1：t1 立即运行，t2 保持 queued
        let t1 = await service.enqueue(
            ShellTransferRequest(
                sourceURL: url1,
                destinationURL: sandbox.fileURL("pkg1.ipa"),
                retryPolicy: ShellRetryPolicy(maxRetries: 1, baseDelay: 5.0, maxDelay: 5.0)
            )
        )
        let t2 = await service.enqueue(
            ShellTransferRequest(
                sourceURL: url2,
                destinationURL: sandbox.fileURL("pkg2.ipa")
            )
        )

        await driver.waitForStart(of: url1)
        let t2WhileWaiting = await service.task(id: t2.id)
        XCTAssertEqual(t2WhileWaiting?.state, .queued)

        // t1 第 1 次失败，自动进入 5 秒退避等待（挂载在 TestClock 上，无需真实等待 5 秒）
        await driver.fail(for: url1, error: .timeout)
        await clock.waitForSleepers(atLeast: 1)
        XCTAssertEqual(clock.pendingSleeperCount, 1)

        // 推进 4 秒尚未到达 5 秒退避阈值，仍在等待
        clock.advance(by: 4.0)
        XCTAssertEqual(clock.pendingSleeperCount, 1)

        // 再推进 1 秒到达 5 秒，立即唤醒 t1 的自动重试并完成，随后自动拉起队列中的 t2
        let t1Stream = await service.updates(for: t1.id)
        let t1Done = expectation(description: "t1 finished after virtual backoff")
        let t1Watcher = Task {
            for await snap in t1Stream {
                if case .succeeded = snap.state {
                    t1Done.fulfill()
                    break
                }
            }
        }

        clock.advance(by: 1.0)
        await driver.waitForStart(of: url1)
        try await driver.complete(for: url1, data: Data("PKG-1".utf8))
        await fulfillment(of: [t1Done], timeout: 2.0)
        _ = await t1Watcher.value

        // t1 释放并发槽位后，t2 自动启动
        await driver.waitForStart(of: url2)
        try await driver.complete(for: url2, data: Data("PKG-2".utf8))

        // 同时验证同一 TestClock 注入 ShellDiskCache 时的精确 TTL 控制
        let cache = sandbox.makeDiskCache(name: "ClockTTL", clock: clock)
        let saved = await cache.set(Data("cached-v1".utf8), forKey: "feed", ttl: 60)
        XCTAssertTrue(saved)

        clock.advance(by: 59)
        let stillValid = await cache.data(forKey: "feed")
        XCTAssertEqual(stillValid, Data("cached-v1".utf8))

        clock.advance(by: 1)
        let expiredNow = await cache.data(forKey: "feed")
        XCTAssertNil(expiredNow)
    }

    // MARK: - 5. ShellRuntime 依赖注入与会话退出自动取消会话绑定传输

    func testRuntimeInjectedTransferServiceCancelsSessionBoundTransfersOnLogout() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "RuntimeSessionTransfer")
        let clock = TestClock()
        let driver = ControllableTransferDriver()
        let runtime = sandbox.makeRuntime(clock: clock, transferDriver: driver)

        let sourceURL = URL(string: "https://cdn.example.com/private/user_export.zip")!
        let destURL = sandbox.fileURL("user_export.zip")

        let stream = await runtime.transfers.updates()
        let cancelledExp = expectation(description: "Session-bound transfer cancelled on logout")
        let watcher = Task {
            for await snap in stream where snap.state == .cancelled {
                cancelledExp.fulfill()
                break
            }
        }

        let snap = await runtime.transfers.enqueue(
            ShellTransferRequest(
                sourceURL: sourceURL,
                destinationURL: destURL,
                bindToCurrentSession: true
            )
        )
        await driver.waitForStart(of: sourceURL)
        try await driver.emitProgress(
            for: sourceURL,
            chunk: Data("SENSITIVE-USER-DATA".utf8),
            bytesTransferred: 19,
            totalBytes: 100
        )

        // 触发会话退出：绑定当前会话的进行中传输必须被自动取消且清理临时文件
        runtime.session.logout()
        await fulfillment(of: [cancelledExp], timeout: 2.0)
        _ = await watcher.value

        let finalSnap = await runtime.transfers.task(id: snap.id)
        XCTAssertEqual(finalSnap?.state, .cancelled)
        XCTAssertEqual(sandbox.stagingFileCount(), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destURL.path))
    }

    // MARK: - 6. 排队中的会话绑定任务在会话退出后绝不跨会话启动（0 次驱动调用、0 个目标文件）

    func testQueuedSessionBoundTransferNeverStartsAfterLogoutWhenSlotReleases() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "QueuedSessionGuard")
        let clock = TestClock()
        let driver = ControllableTransferDriver()
        let session = ShellSession(
            keychain: InMemoryKeychainStorage(),
            userCache: sandbox.makeDiskCache(name: "QueuedSessionCache", clock: clock)
        )
        let service = sandbox.makeTransferService(
            driver: driver,
            maxConcurrentTransfers: 1,
            session: session,
            clock: clock
        )

        let blockerURL = URL(string: "https://cdn.example.com/public/blocker.bin")!
        let sessionURL = URL(string: "https://cdn.example.com/private/account_a_secret.zip")!
        let blockerDest = sandbox.fileURL("blocker.bin")
        let sessionDest = sandbox.fileURL("account_a_secret.zip")

        // 1) 普通任务占住唯一并发槽位
        let blockerSnap = await service.enqueue(
            ShellTransferRequest(
                sourceURL: blockerURL,
                destinationURL: blockerDest,
                bindToCurrentSession: false
            )
        )
        await driver.waitForStart(of: blockerURL)

        // 2) 在旧会话中入队会话绑定任务，此时必须处于 .queued
        let queuedSessionSnap = await service.enqueue(
            ShellTransferRequest(
                sourceURL: sessionURL,
                destinationURL: sessionDest,
                bindToCurrentSession: true
            )
        )
        XCTAssertEqual(queuedSessionSnap.state, .queued)

        let sessionStream = await service.updates(for: queuedSessionSnap.id)
        let sessionCancelledExp = expectation(description: "Queued session task transitioned to .cancelled")
        let blockerSucceededExp = expectation(description: "Blocker task finished")
        let blockerStream = await service.updates(for: blockerSnap.id)

        let sessionWatcher = Task {
            for await snap in sessionStream {
                if case .running = snap.state {
                    XCTFail("Queued task from old session must NEVER transition to .running after logout")
                }
                if snap.state == .cancelled {
                    sessionCancelledExp.fulfill()
                    break
                }
            }
        }
        let blockerWatcher = Task {
            for await snap in blockerStream {
                if case .succeeded = snap.state {
                    blockerSucceededExp.fulfill()
                    break
                }
            }
        }

        // 3) 退出旧会话，再释放唯一槽位
        session.logout()
        try await driver.complete(for: blockerURL, data: Data("PUBLIC-OK".utf8))

        await fulfillment(of: [blockerSucceededExp, sessionCancelledExp], timeout: 2.0)
        _ = await sessionWatcher.value
        _ = await blockerWatcher.value

        let finalSessionSnap = await service.task(id: queuedSessionSnap.id)
        XCTAssertEqual(finalSessionSnap?.state, .cancelled)
        let sessionDriverAttempts = await driver.attemptCount(for: sessionURL)
        XCTAssertEqual(sessionDriverAttempts, 0, "Driver must never be invoked for expired-session queued task")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionDest.path))
        XCTAssertEqual(sandbox.stagingFileCount(), 0)
    }

    // MARK: - 7. 多服务实例/多 Runtime 共享暂存目录时，查询与清理绝不误删其他存活实例的活跃 .part 文件

    func testSharedStagingDirectoryAcrossMultipleServicesDoesNotDeleteActivePartFiles() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "SharedStagingOwnership")
        let driverA = ControllableTransferDriver()
        let driverB = ControllableTransferDriver()

        // 两个独立 ShellRuntime 共享同一 cacheRootURL（因此共享同一 CoreShellTransfersStaging 暂存目录）
        let runtimeA = ShellRuntime(
            cacheDirectoryURL: sandbox.cacheRootURL,
            kvStorage: InMemoryKVStorage(),
            keychain: InMemoryKeychainStorage(),
            hud: SpyHUD(),
            transfers: DefaultShellTransferService(
                driver: driverA,
                stagingDirectory: sandbox.transfersStagingURL
            )
        )
        let runtimeB = ShellRuntime(
            cacheDirectoryURL: sandbox.cacheRootURL,
            kvStorage: InMemoryKVStorage(),
            keychain: InMemoryKeychainStorage(),
            hud: SpyHUD(),
            transfers: DefaultShellTransferService(
                driver: driverB,
                stagingDirectory: sandbox.transfersStagingURL
            )
        )

        // 预埋一个已销毁旧实例遗留的废弃受管 .part 文件，以及一个非受管外部文件
        let deadOwnerID = UUID().uuidString
        let staleOrphanPart = sandbox.transfersStagingURL
            .appendingPathComponent(".coreshell-transfer.\(deadOwnerID).stale-\(UUID().uuidString).part")
        let externalFile = sandbox.transfersStagingURL.appendingPathComponent("external_keep.note")
        try Data("STALE".utf8).write(to: staleOrphanPart)
        try Data("KEEP".utf8).write(to: externalFile)

        // 服务 A 启动下载并写入第一块数据到暂存文件
        let sourceA = URL(string: "https://cdn.example.com/pkg/RuntimeA.ipa")!
        let destA = sandbox.fileURL("RuntimeA.ipa")
        let snapA = await runtimeA.transfers.enqueue(
            ShellTransferRequest(sourceURL: sourceA, destinationURL: destA)
        )
        await driverA.waitForStart(of: sourceA)
        try await driverA.emitProgress(
            for: sourceA,
            chunk: Data("FIRST-CHUNK-FROM-A-".utf8),
            bytesTransferred: 19,
            totalBytes: 38
        )

        let streamA = await runtimeA.transfers.updates(for: snapA.id)
        let doneA = expectation(description: "Service A completed download intact after Service B queried and purged")
        let watcherA = Task {
            for await snap in streamA {
                if case .succeeded = snap.state {
                    doneA.fulfill()
                    break
                }
            }
        }

        // 服务 B 首次调用 allTasks() 并显式触发 purgeOrphanStagingFiles()
        let bTasks = await runtimeB.transfers.allTasks()
        XCTAssertTrue(bTasks.isEmpty)
        await runtimeB.transfers.purgeOrphanStagingFiles()

        // 验证：废弃旧实例文件已被回收，外部文件与服务 A 的活跃 .part 文件完好保留（总数为 2）
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleOrphanPart.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalFile.path))
        XCTAssertEqual(sandbox.stagingFileCount(), 2)

        // 服务 A 继续完成下载并提交到目标路径，核对字节完整无损
        let expectedBytes = Data("FINAL-COMPLETE-PAYLOAD-FROM-SERVICE-A".utf8)
        try await driverA.complete(for: sourceA, data: expectedBytes)
        await fulfillment(of: [doneA], timeout: 2.0)
        _ = await watcherA.value

        XCTAssertEqual(try Data(contentsOf: destA), expectedBytes)
        try? FileManager.default.removeItem(at: externalFile)
        XCTAssertEqual(sandbox.stagingFileCount(), 0)
    }

    // MARK: - 8. 提交前文件完整性校验（期望长度、流式 SHA-256、自定义校验器），失败时保护旧目标文件完好

    func testPreCommitIntegrityLengthSHA256AndValidatorPreserveExistingFileOnMismatch() async throws {
        let sandbox = TemporaryStorageSandbox(prefix: "TransferIntegrity")
        let driver = ControllableTransferDriver()
        let service = sandbox.makeTransferService(driver: driver)

        let destURL = sandbox.fileURL("SignedPackage.ipa")
        let preservedOldBytes = Data("PRESERVED-OLD-PACKAGE-V1".utf8)
        try preservedOldBytes.write(to: destURL, options: .atomic)

        let validNewBytes = Data(repeating: 0x7E, count: 90_000) // > 64KB，覆盖多块流式 SHA-256 读取
        let validSHA256 = ShellCrypto.sha256Hex(validNewBytes)

        // 1) 长度校验失败 -> 旧文件完好，临时文件清空
        let badLengthURL = URL(string: "https://cdn.example.com/pkg/bad_length.ipa")!
        await driver.enqueuePreset(.succeed(Data("TOO-SHORT".utf8)), for: badLengthURL)
        let lenSnap = await service.enqueue(
            ShellTransferRequest(
                sourceURL: badLengthURL,
                destinationURL: destURL,
                integrity: ShellTransferIntegrity(expectedBytes: Int64(validNewBytes.count))
            )
        )
        let lenFinal = await waitForTerminalSnapshot(id: lenSnap.id, in: service)
        if case .failed(.integrityCheckFailed) = lenFinal?.state {
            // expected
        } else {
            XCTFail("Expected integrityCheckFailed for length mismatch, got \(String(describing: lenFinal?.state))")
        }
        XCTAssertEqual(try Data(contentsOf: destURL), preservedOldBytes)
        XCTAssertEqual(sandbox.stagingFileCount(), 0)

        // 2) SHA-256 校验失败 -> 旧文件完好，临时文件清空
        let badHashURL = URL(string: "https://cdn.example.com/pkg/bad_hash.ipa")!
        let tamperedBytes = Data(repeating: 0x7F, count: validNewBytes.count)
        await driver.enqueuePreset(.succeed(tamperedBytes), for: badHashURL)
        let hashSnap = await service.enqueue(
            ShellTransferRequest(
                sourceURL: badHashURL,
                destinationURL: destURL,
                integrity: ShellTransferIntegrity(
                    expectedBytes: Int64(validNewBytes.count),
                    expectedSHA256Hex: validSHA256.uppercased()
                )
            )
        )
        let hashFinal = await waitForTerminalSnapshot(id: hashSnap.id, in: service)
        if case .failed(.integrityCheckFailed) = hashFinal?.state {
            // expected
        } else {
            XCTFail("Expected integrityCheckFailed for SHA-256 mismatch, got \(String(describing: hashFinal?.state))")
        }
        XCTAssertEqual(try Data(contentsOf: destURL), preservedOldBytes)
        XCTAssertEqual(sandbox.stagingFileCount(), 0)

        // 3) 自定义提交前校验器拒绝 -> 旧文件完好，临时文件清空
        let badMagicURL = URL(string: "https://cdn.example.com/pkg/bad_magic.ipa")!
        await driver.enqueuePreset(.succeed(validNewBytes), for: badMagicURL)
        let customSnap = await service.enqueue(
            ShellTransferRequest(
                sourceURL: badMagicURL,
                destinationURL: destURL,
                integrity: ShellTransferIntegrity(
                    expectedBytes: Int64(validNewBytes.count),
                    expectedSHA256Hex: validSHA256
                ),
                beforeCommitValidator: { stagedURL in
                    let prefix = try FileHandle(forReadingFrom: stagedURL).read(upToCount: 2) ?? Data()
                    guard prefix == Data([0x50, 0x4B]) else {
                        throw ShellError.integrityCheckFailed(reason: "Missing ZIP magic header")
                    }
                }
            )
        )
        let customFinal = await waitForTerminalSnapshot(id: customSnap.id, in: service)
        if case let .failed(.integrityCheckFailed(reason)) = customFinal?.state {
            XCTAssertTrue(reason.contains("ZIP"))
        } else {
            XCTFail("Expected custom validator failure, got \(String(describing: customFinal?.state))")
        }
        XCTAssertEqual(try Data(contentsOf: destURL), preservedOldBytes)
        XCTAssertEqual(sandbox.stagingFileCount(), 0)

        // 4) 长度 + 流式 SHA-256 + 自定义校验器全部通过 -> 原子替换旧文件为新内容
        var validZipBytes = Data([0x50, 0x4B])
        validZipBytes.append(validNewBytes)
        let validZipSHA = ShellCrypto.sha256Hex(validZipBytes)
        let okURL = URL(string: "https://cdn.example.com/pkg/valid_release.ipa")!
        await driver.enqueuePreset(.succeed(validZipBytes), for: okURL)

        let okSnap = await service.enqueue(
            ShellTransferRequest(
                sourceURL: okURL,
                destinationURL: destURL,
                integrity: ShellTransferIntegrity(
                    expectedBytes: Int64(validZipBytes.count),
                    expectedSHA256Hex: validZipSHA
                ),
                beforeCommitValidator: { stagedURL in
                    let fh = try FileHandle(forReadingFrom: stagedURL)
                    defer { try? fh.close() }
                    let header = try fh.read(upToCount: 2)
                    guard header == Data([0x50, 0x4B]) else {
                        throw ShellError.integrityCheckFailed(reason: "Invalid archive header")
                    }
                }
            )
        )
        let okFinal = await waitForTerminalSnapshot(id: okSnap.id, in: service)
        XCTAssertEqual(okFinal?.state, .succeeded(destinationURL: destURL, totalBytes: Int64(validZipBytes.count)))
        XCTAssertEqual(try Data(contentsOf: destURL), validZipBytes)
        XCTAssertEqual(sandbox.stagingFileCount(), 0)
    }

    private func waitForTerminalSnapshot(
        id: ShellTransferID,
        in service: any ShellTransferService
    ) async -> ShellTransferSnapshot? {
        let stream = await service.updates(for: id)
        for await snap in stream where snap.state.isTerminal {
            return snap
        }
        return await service.task(id: id)
    }
}
