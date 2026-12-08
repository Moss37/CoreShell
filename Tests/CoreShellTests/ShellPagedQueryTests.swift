@testable import CoreShell
import Foundation
import UIKit
import XCTest

/// 确定性异步门闩：用于在测试中精确控制多个并发请求的完成顺序
private actor ControlledPageGate<Value: Sendable> {
    struct RequestRecord: Sendable {
        let query: String
        let cursor: Int?
    }

    private var requests: [RequestRecord] = []
    private var counters: [String: Int] = [:]
    private var pending: [(key: String, continuation: CheckedContinuation<Result<Value, Error>, Never>)] = []
    private var arrivalWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func enqueue(key: String, query: String, cursor: Int?) async throws -> Value {
        requests.append(RequestRecord(query: query, cursor: cursor))
        let result: Result<Value, Error> = await withCheckedContinuation { continuation in
            pending.append((key: key, continuation: continuation))
            if let waiters = arrivalWaiters.removeValue(forKey: key) {
                for waiter in waiters {
                    waiter.resume()
                }
            }
        }
        return try result.get()
    }

    func enqueueNumbered(prefix: String, query: String, cursor: Int?) async throws -> Value {
        let next = (counters[prefix] ?? 0) + 1
        counters[prefix] = next
        return try await enqueue(key: "\(prefix)-\(next)", query: query, cursor: cursor)
    }

    func waitUntilArrived(key: String) async {
        if pending.contains(where: { $0.key == key }) {
            return
        }
        await withCheckedContinuation { continuation in
            arrivalWaiters[key, default: []].append(continuation)
        }
    }

    func resolve(key: String, with result: Result<Value, Error>) {
        guard let index = pending.firstIndex(where: { $0.key == key }) else {
            XCTFail("Expected pending request for key '\(key)'")
            return
        }
        let entry = pending.remove(at: index)
        entry.continuation.resume(returning: result)
    }

    func recordedRequests() -> [RequestRecord] {
        requests
    }
}

private struct TestPageError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

final class ShellPagedQueryTests: XCTestCase {
    @MainActor
    private final class StubRowView: UIView {
        var text = ""
    }

    /// 验收 1：输入 A 后改为 B，即使 A 最后返回，页面也只显示 B
    @MainActor
    func testReplaceQueryAWithBOutOfOrderOnlyShowsB() async {
        let gate = ControlledPageGate<ShellPageResult<String, Int>>()
        let query = ShellPagedQuery<String, String, Int> { keyword, cursor in
            try await gate.enqueue(key: "\(keyword)#\(cursor ?? 0)", query: keyword, cursor: cursor)
        }
        let list = ShellCollectionList<String, StubRowView> { row, item, _ in
            row.text = item
        }.bind(query: query)

        let taskA = query.replace(query: "A")
        await gate.waitUntilArrived(key: "A#0")

        let taskB = query.replace(query: "B")
        await gate.waitUntilArrived(key: "B#0")

        // B 先返回，A 晚于 B 返回（且故意不抛 CancellationError，验证 requestID + generation 兜底）
        await gate.resolve(key: "B#0", with: .success(ShellPageResult(items: ["B-1", "B-2"], nextCursor: 2)))
        await taskB.value
        XCTAssertEqual(list.currentItems, ["B-1", "B-2"])
        XCTAssertTrue(list.hasMore)

        await gate.resolve(key: "A#0", with: .success(ShellPageResult(items: ["A-1"], nextCursor: nil)))
        await taskA.value

        XCTAssertEqual(query.snapshot.query, "B")
        XCTAssertEqual(query.snapshot.items, ["B-1", "B-2"])
        XCTAssertEqual(list.currentItems, ["B-1", "B-2"])
        XCTAssertTrue(list.hasMore)
        XCTAssertEqual(list.currentState, .loaded)
    }

    /// 验收 3：刷新期间，上一轮分页的成功、失败和结束回调均不得改变新列表
    @MainActor
    func testStaleLoadMoreSuccessFailureAndFinishDoNotAffectRefreshedList() async {
        // 3A: 验证 ShellPagedQuery 刷新后丢弃旧分页成功与失败响应
        let gate = ControlledPageGate<ShellPageResult<String, Int>>()
        let query = ShellPagedQuery<String, String, Int> { keyword, cursor in
            try await gate.enqueueNumbered(prefix: "req", query: keyword, cursor: cursor)
        }
        let list = ShellCollectionList<String, StubRowView> { row, item, _ in
            row.text = item
        }.bind(query: query)

        // 首批 A（seq 1）
        let initTask = query.replace(query: "feed")
        await gate.waitUntilArrived(key: "req-1")
        await gate.resolve(key: "req-1", with: .success(ShellPageResult(items: ["A1"], nextCursor: 1)))
        await initTask.value
        XCTAssertEqual(list.currentItems, ["A1"])

        // 旧分页（seq 2）开始后挂起
        let staleLoadMore = query.loadMore()
        await gate.waitUntilArrived(key: "req-2")

        // 用户触发刷新（seq 3），得到新列表 B 且仍有下一页
        let refreshTask = query.refresh()
        await gate.waitUntilArrived(key: "req-3")
        await gate.resolve(key: "req-3", with: .success(ShellPageResult(items: ["B1", "B2"], nextCursor: 2)))
        await refreshTask?.value
        XCTAssertEqual(list.currentItems, ["B1", "B2"])
        XCTAssertTrue(list.hasMore)

        // 旧分页晚到并声明 nextCursor = nil，不得覆盖 B 或关闭 hasMore
        await gate.resolve(key: "req-2", with: .success(ShellPageResult(items: ["A2-stale"], nextCursor: nil)))
        await staleLoadMore?.value
        XCTAssertEqual(list.currentItems, ["B1", "B2"])
        XCTAssertTrue(list.hasMore)
        XCTAssertEqual(list.footerState, .hidden)

        // 再测旧分页失败晚到同样不得影响新列表
        let staleLoadMoreFail = query.loadMore()
        await gate.waitUntilArrived(key: "req-4")
        let refreshTask2 = query.refresh()
        await gate.waitUntilArrived(key: "req-5")
        await gate.resolve(key: "req-5", with: .success(ShellPageResult(items: ["C1"], nextCursor: 1)))
        await refreshTask2?.value

        await gate.resolve(key: "req-4", with: .failure(TestPageError(message: "旧分页超时")))
        await staleLoadMoreFail?.value
        XCTAssertEqual(list.currentItems, ["C1"])
        XCTAssertTrue(list.hasMore)
        XCTAssertEqual(list.footerState, .hidden)
        XCTAssertNil(query.snapshot.lastFailure)

        // 3B: 验证 ShellCollectionList 命令式接口的 finishLoadMore / failLoadMore / append 统一代际校验
        let manualList = ShellCollectionList<String, StubRowView> { row, item, _ in
            row.text = item
        }
        manualList.reload(items: ["Old-1"], hasMore: true)
        let oldGen = manualList.currentGeneration

        manualList.reload(items: ["New-1"], hasMore: true)
        XCTAssertFalse(manualList.append(items: ["Old-2"], hasMore: false, generation: oldGen))
        XCTAssertFalse(manualList.failLoadMore(message: "旧分页失败", generation: oldGen))
        XCTAssertFalse(manualList.finishLoadMore(hasMore: false, generation: oldGen))

        XCTAssertEqual(manualList.currentItems, ["New-1"])
        XCTAssertTrue(manualList.hasMore)
        XCTAssertEqual(manualList.footerState, .hidden)
        XCTAssertEqual(manualList.currentState, .loaded)
    }

    /// 验收 4：第三页加载失败时，前两页继续可读；点击重试后只请求第三页一次
    @MainActor
    func testThirdPageFailureKeepsPreviousPagesAndRetriesOnlyThirdPageOnce() async {
        let gate = ControlledPageGate<ShellPageResult<String, Int>>()
        let query = ShellPagedQuery<String, String, Int> { keyword, cursor in
            if cursor == 2 {
                return try await gate.enqueueNumbered(prefix: "p3-attempt", query: keyword, cursor: cursor)
            }
            return try await gate.enqueue(key: "p-\(cursor ?? 0)", query: keyword, cursor: cursor)
        }

        let list = ShellCollectionList<String, StubRowView> { row, item, _ in
            row.text = item
        }.bind(query: query)

        // 第 1 页成功
        let p1 = query.replace(query: "novels")
        await gate.waitUntilArrived(key: "p-0")
        await gate.resolve(key: "p-0", with: .success(ShellPageResult(items: ["1", "2"], nextCursor: 1)))
        await p1.value

        // 第 2 页成功
        let p2 = query.loadMore()
        await gate.waitUntilArrived(key: "p-1")
        await gate.resolve(key: "p-1", with: .success(ShellPageResult(items: ["3", "4"], nextCursor: 2)))
        await p2?.value
        XCTAssertEqual(list.currentItems, ["1", "2", "3", "4"])

        // 第 3 页失败
        let p3Fail = query.loadMore()
        await gate.waitUntilArrived(key: "p3-attempt-1")
        await gate.resolve(key: "p3-attempt-1", with: .failure(TestPageError(message: "第三页网络超时")))
        await p3Fail?.value

        // 断言：前两页继续可读，不展示全屏错误，底部展示“重试本页”
        XCTAssertEqual(list.currentItems, ["1", "2", "3", "4"])
        XCTAssertTrue(list.isStatusOverlayHidden)
        XCTAssertFalse(list.isLoadMoreFooterHidden)
        XCTAssertEqual(list.footerState, .failed(message: "第三页网络超时"))
        XCTAssertTrue(list.hasMore)

        // 点击底部“重试本页”：仅请求第三页一次，不重新刷新第 1/2 页
        list.triggerRetryLoadMore()
        await gate.waitUntilArrived(key: "p3-attempt-2")
        await gate.resolve(key: "p3-attempt-2", with: .success(ShellPageResult(items: ["5", "6"], nextCursor: nil)))

        // 等待异步状态写回完成
        for _ in 0..<20 where list.currentItems.count < 6 {
            await Task.yield()
        }

        XCTAssertEqual(list.currentItems, ["1", "2", "3", "4", "5", "6"])
        XCTAssertFalse(list.hasMore)
        XCTAssertEqual(list.footerState, .hidden)
        XCTAssertTrue(list.isLoadMoreFooterHidden)

        let requests = await gate.recordedRequests()
        XCTAssertEqual(requests.map(\.cursor), [nil, 1, 2, 2])
    }

    /// P2 回归：列表已有内容时刷新失败，应保留内容并显示顶部刷新失败轻提示，而非隐藏错误与重试按钮
    @MainActor
    func testRefreshFailureWithExistingItemsShowsBannerInsteadOfHidingError() async {
        let gate = ControlledPageGate<ShellPageResult<String, Int>>()
        let query = ShellPagedQuery<String, String, Int> { keyword, cursor in
            try await gate.enqueueNumbered(prefix: "r", query: keyword, cursor: cursor)
        }
        let list = ShellCollectionList<String, StubRowView> { row, item, _ in
            row.text = item
        }.bind(query: query)

        let initTask = query.replace(query: "hot")
        await gate.waitUntilArrived(key: "r-1")
        await gate.resolve(key: "r-1", with: .success(ShellPageResult(items: ["Item-1"], nextCursor: nil)))
        await initTask.value
        XCTAssertTrue(list.isRefreshErrorBannerHidden)

        let refreshFail = query.refresh()
        await gate.waitUntilArrived(key: "r-2")
        await gate.resolve(key: "r-2", with: .failure(TestPageError(message: "刷新失败，请稍后重试")))
        await refreshFail?.value

        // 保留旧内容，隐藏全屏遮罩，显示顶部轻提示条
        XCTAssertEqual(list.currentItems, ["Item-1"])
        XCTAssertTrue(list.isStatusOverlayHidden)
        XCTAssertFalse(list.isRefreshErrorBannerHidden)
        XCTAssertEqual(list.refreshErrorMessage, "刷新失败，请稍后重试")

        // 点击顶部重试按钮，刷新成功后轻提示消失
        list.triggerRetryRefresh()
        await gate.waitUntilArrived(key: "r-3")
        await gate.resolve(key: "r-3", with: .success(ShellPageResult(items: ["Item-2"], nextCursor: nil)))
        for _ in 0..<20 where list.currentItems != ["Item-2"] {
            await Task.yield()
        }

        XCTAssertEqual(list.currentItems, ["Item-2"])
        XCTAssertTrue(list.isRefreshErrorBannerHidden)
        XCTAssertNil(list.refreshErrorMessage)
    }

    /// 补丁 1（P1）：当前请求取消后应清理活跃状态并允许再次操作；旧请求取消不能清除新请求的加载态
    @MainActor
    func testCancellationClearsCurrentActiveOperationAndAllowsRetryWhileStaleCancellationDoesNotClearNewRequest() async {
        let gate = ControlledPageGate<ShellPageResult<String, Int>>()
        let query = ShellPagedQuery<String, String, Int> { keyword, cursor in
            try await gate.enqueueNumbered(prefix: "\(keyword)#\(cursor ?? 0)", query: keyword, cursor: cursor)
        }

        // 1) 取消当前 loadMore 请求：应清理 activeOperation，保留已有条目和游标，且可再次 loadMore
        let p1 = query.replace(query: "books")
        await gate.waitUntilArrived(key: "books#0-1")
        await gate.resolve(key: "books#0-1", with: .success(ShellPageResult(items: ["P1"], nextCursor: 1)))
        await p1.value

        let cancelledLoadMore = query.loadMore()
        await gate.waitUntilArrived(key: "books#1-1")
        await gate.resolve(key: "books#1-1", with: .failure(CancellationError()))
        await cancelledLoadMore?.value

        XCTAssertNil(query.snapshot.activeOperation)
        XCTAssertEqual(query.snapshot.items, ["P1"])
        XCTAssertEqual(query.snapshot.nextCursor, 1)
        XCTAssertNil(query.snapshot.lastFailure)

        let retriedLoadMore = query.loadMore()
        XCTAssertNotNil(retriedLoadMore)
        await gate.waitUntilArrived(key: "books#1-2")
        await gate.resolve(key: "books#1-2", with: .success(ShellPageResult(items: ["P2"], nextCursor: nil)))
        await retriedLoadMore?.value
        XCTAssertEqual(query.snapshot.items, ["P1", "P2"])
        XCTAssertFalse(query.snapshot.hasMore)

        // 2) 取消旧请求 A 时，绝不能清掉新请求 B 的 activeOperation
        let staleTaskA = query.replace(query: "A")
        await gate.waitUntilArrived(key: "A#0-1")

        let activeTaskB = query.replace(query: "B")
        await gate.waitUntilArrived(key: "B#0-1")
        XCTAssertEqual(query.snapshot.activeOperation, .initialLoad)

        await gate.resolve(key: "A#0-1", with: .failure(CancellationError()))
        await staleTaskA.value
        XCTAssertEqual(query.snapshot.activeOperation, .initialLoad)
        XCTAssertEqual(query.snapshot.query, "B")

        await gate.resolve(key: "B#0-1", with: .success(ShellPageResult(items: ["B1"], nextCursor: nil)))
        await activeTaskB.value
        XCTAssertNil(query.snapshot.activeOperation)
        XCTAssertEqual(query.snapshot.items, ["B1"])
    }

    /// 补丁 2（P2）：游标未前进时停止自动翻页且不重复追加；短暂网络错误后仍可合法重试原游标
    @MainActor
    func testStagnantCursorStopsAutoPaginationWithoutBlockingTransientErrorRetry() async {
        // 2A: 游标停滞（请求 cursor=1，响应仍返回 nextCursor=1）-> 合并一次后停止自动翻页
        let stagnantGate = ControlledPageGate<ShellPageResult<String, Int>>()
        let stagnantQuery = ShellPagedQuery<String, String, Int> { keyword, cursor in
            try await stagnantGate.enqueueNumbered(prefix: "stagnant-\(cursor ?? 0)", query: keyword, cursor: cursor)
        }

        let initTask = stagnantQuery.replace(query: "feed")
        await stagnantGate.waitUntilArrived(key: "stagnant-0-1")
        await stagnantGate.resolve(key: "stagnant-0-1", with: .success(ShellPageResult(items: ["0"], nextCursor: 1)))
        await initTask.value

        let page2Task = stagnantQuery.loadMore()
        await stagnantGate.waitUntilArrived(key: "stagnant-1-1")
        await stagnantGate.resolve(key: "stagnant-1-1", with: .success(ShellPageResult(items: ["1"], nextCursor: 1)))
        await page2Task?.value

        XCTAssertEqual(stagnantQuery.snapshot.items, ["0", "1"])
        XCTAssertFalse(stagnantQuery.snapshot.hasMore)
        XCTAssertNil(stagnantQuery.loadMore())

        let stagnantRequests = await stagnantGate.recordedRequests()
        XCTAssertEqual(stagnantRequests.map(\.cursor), [nil, 1])

        // 2B: 短暂网络错误后重试原游标（请求 cursor=1 失败 -> 重试 cursor=1 成功返回 nextCursor=2）
        let retryGate = ControlledPageGate<ShellPageResult<String, Int>>()
        let retryQuery = ShellPagedQuery<String, String, Int> { keyword, cursor in
            try await retryGate.enqueueNumbered(prefix: "retry-\(cursor ?? 0)", query: keyword, cursor: cursor)
        }

        let rInit = retryQuery.replace(query: "feed")
        await retryGate.waitUntilArrived(key: "retry-0-1")
        await retryGate.resolve(key: "retry-0-1", with: .success(ShellPageResult(items: ["0"], nextCursor: 1)))
        await rInit.value

        let rFail = retryQuery.loadMore()
        await retryGate.waitUntilArrived(key: "retry-1-1")
        await retryGate.resolve(key: "retry-1-1", with: .failure(TestPageError(message: "临时超时")))
        await rFail?.value
        XCTAssertEqual(retryQuery.snapshot.nextCursor, 1)

        let rRetry = retryQuery.retryLastFailure()
        XCTAssertNotNil(rRetry)
        await retryGate.waitUntilArrived(key: "retry-1-2")
        await retryGate.resolve(key: "retry-1-2", with: .success(ShellPageResult(items: ["1"], nextCursor: 2)))
        await rRetry?.value

        XCTAssertEqual(retryQuery.snapshot.items, ["0", "1"])
        XCTAssertTrue(retryQuery.snapshot.hasMore)
        XCTAssertEqual(retryQuery.snapshot.nextCursor, 2)
    }

    /// 补丁 3（P2）：列表从查询 A 改绑到 B 后，顺序“绑定 A → 绑定 B → B 返回 → A 返回”下，列表、页脚和重试均属于 B
    @MainActor
    func testRebindingCollectionListFromQueryAToBPreventsStaleQueryAFromOverwritingB() async {
        let gateA = ControlledPageGate<ShellPageResult<String, Int>>()
        let gateB = ControlledPageGate<ShellPageResult<String, Int>>()

        let queryA = ShellPagedQuery<String, String, Int> { keyword, cursor in
            try await gateA.enqueueNumbered(prefix: "A-\(cursor ?? 0)", query: keyword, cursor: cursor)
        }
        let queryB = ShellPagedQuery<String, String, Int> { keyword, cursor in
            try await gateB.enqueueNumbered(prefix: "B-\(cursor ?? 0)", query: keyword, cursor: cursor)
        }

        let list = ShellCollectionList<String, StubRowView> { row, item, _ in
            row.text = item
        }

        // 1) 绑定 A 并发起请求 A（保持挂起）
        list.bind(query: queryA)
        let taskA = queryA.replace(query: "queryA")
        await gateA.waitUntilArrived(key: "A-0-1")

        // 2) 改绑到 B 并发起请求 B（注意：A 和 B 的 generation 均为 1，验证不依赖代际巧合）
        list.bind(query: queryB)
        let taskB1 = queryB.replace(query: "queryB")
        await gateB.waitUntilArrived(key: "B-0-1")

        // 3) B 返回第 1 页，再触发 B 的第 2 页失败（使页脚处于 B 的失败状态）
        await gateB.resolve(key: "B-0-1", with: .success(ShellPageResult(items: ["B-1"], nextCursor: 1)))
        await taskB1.value

        let taskB2Fail = queryB.loadMore()
        await gateB.waitUntilArrived(key: "B-1-1")
        await gateB.resolve(key: "B-1-1", with: .failure(TestPageError(message: "B第2页失败")))
        await taskB2Fail?.value

        XCTAssertEqual(list.currentItems, ["B-1"])
        XCTAssertEqual(list.footerState, .failed(message: "B第2页失败"))

        // 4) 此时 A 晚到返回，绝不能覆盖 B 的条目或页脚
        await gateA.resolve(key: "A-0-1", with: .success(ShellPageResult(items: ["A-1", "A-2"], nextCursor: nil)))
        await taskA.value

        XCTAssertEqual(list.currentItems, ["B-1"])
        XCTAssertEqual(list.footerState, .failed(message: "B第2页失败"))
        XCTAssertTrue(list.hasMore)

        // 5) 点击底部重试按钮，应仅触发 B 的第 2 页重试，不触发 A
        list.triggerRetryLoadMore()
        await gateB.waitUntilArrived(key: "B-1-2")
        await gateB.resolve(key: "B-1-2", with: .success(ShellPageResult(items: ["B-2"], nextCursor: nil)))
        for _ in 0..<20 where list.currentItems.count < 2 {
            await Task.yield()
        }

        XCTAssertEqual(list.currentItems, ["B-1", "B-2"])
        XCTAssertEqual(list.footerState, .hidden)
        XCTAssertFalse(list.hasMore)

        let requestsA = await gateA.recordedRequests()
        let requestsB = await gateB.recordedRequests()
        XCTAssertEqual(requestsA.count, 1)
        XCTAssertEqual(requestsB.map(\.cursor), [nil, 1, 1])
    }
}
