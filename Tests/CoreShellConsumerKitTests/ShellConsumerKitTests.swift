import CoreShell
import CoreShellConsumerKit
import Foundation
import UIKit
import XCTest

private struct ConsumerFixedClock: ShellClock {
    let current: Date
    var now: Date { current }
    func sleep(seconds: TimeInterval) async throws {}
}

final class ShellConsumerKitTests: XCTestCase {

    @MainActor
    func testPopupPriorityQueueAndFrequencyControl() {
        let suite = "coreshell.test.popup.\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let clock = ConsumerFixedClock(current: Date(timeIntervalSince1970: 1_700_000_000))
        let coordinator = ShellPopupCoordinator(storage: kv, clock: clock)

        var shownOrder: [String] = []
        var dismissFirst: (@MainActor () -> Void)?

        XCTAssertTrue(coordinator.enqueue(ShellPopupRequest(id: "low", priority: 10, frequency: .onceEver) { done in
            shownOrder.append("low")
            dismissFirst = done
        }))
        XCTAssertTrue(coordinator.enqueue(ShellPopupRequest(id: "high", priority: 100, frequency: .oncePerDay) { done in
            shownOrder.append("high")
            done()
        }))
        XCTAssertEqual(shownOrder, ["low"])
        dismissFirst?()
        XCTAssertEqual(shownOrder, ["low", "high"])
        XCTAssertFalse(coordinator.canShow(id: "low", frequency: .onceEver))
        XCTAssertFalse(coordinator.canShow(id: "high", frequency: .oncePerDay))
    }

    @MainActor
    func testInteractionStateOptimisticUpdateAndRollback() async {
        let store = ShellInteractionStateStore()
        store.seed(itemID: "item_1", state: ShellInteractionState(isLiked: false, likeCount: 10))

        // 成功提交
        await store.toggleLike(itemID: "item_1") { _ in }
        XCTAssertTrue(store.state(for: "item_1").isLiked)
        XCTAssertEqual(store.state(for: "item_1").likeCount, 11)

        // 远端失败自动回滚
        await store.toggleLike(itemID: "item_1") { _ in throw ShellError.timeout }
        XCTAssertTrue(store.state(for: "item_1").isLiked)
        XCTAssertEqual(store.state(for: "item_1").likeCount, 11)
    }

    func testSKUMatrixAvailabilityAndMatching() {
        let engine = ShellSKUMatrixEngine(
            dimensions: ["颜色", "容量"],
            variants: [
                ShellSKUVariant(skuID: "A", attributes: ["颜色": "黑", "容量": "128G"], priceYuan: 1999, stock: 5),
                ShellSKUVariant(skuID: "B", attributes: ["颜色": "黑", "容量": "256G"], priceYuan: 2499, stock: 0),
                ShellSKUVariant(skuID: "C", attributes: ["颜色": "白", "容量": "256G"], priceYuan: 2499, stock: 3)
            ]
        )
        XCTAssertTrue(engine.isOptionAvailable(dimension: "容量", value: "128G", currentSelection: ["颜色": "黑"]))
        XCTAssertFalse(engine.isOptionAvailable(dimension: "容量", value: "256G", currentSelection: ["颜色": "黑"]))
        XCTAssertEqual(engine.matchedVariant(for: ["颜色": "白", "容量": "256G"])?.skuID, "C")
    }

    @MainActor
    func testOTPCountdownRatingExpandableTokensAndPoster() async {
        var completedCode: String?
        let otp = ShellOTPCodeInputView(length: 6)
        otp.onComplete = { completedCode = $0 }
        otp.setCode("12a34b56")
        XCTAssertEqual(completedCode, "123456")

        let btn = ShellCountdownButton(clock: ConsumerFixedClock(current: Date(timeIntervalSince1970: 1000)))
        btn.start(seconds: 60)
        XCTAssertTrue(btn.isCountingDown)
        XCTAssertEqual(btn.remainingSeconds, 60)
        btn.reset()
        XCTAssertFalse(btn.isCountingDown)

        let tokens = ShellExpandableTextView.extractTokens(from: "hello #CoreShell# by @moss37")
        XCTAssertEqual(tokens, ["#CoreShell#", "@moss37"])

        let poster = await ShellSharePosterGenerator.render(
            spec: ShellSharePosterSpec(title: "Test", subtitle: "Sub", authorName: "Dev", qrPayload: "https://coreshell.dev"),
            size: CGSize(width: 300, height: 400)
        )
        XCTAssertEqual(Int(poster.size.width), 300)
    }

    @MainActor
    func testFeedAutoPlayLBSClipboardAndCheckIn() {
        let autoPlay = ShellFeedAutoPlayCoordinator()
        let viewport = CGRect(x: 0, y: 0, width: 390, height: 800)
        let picked = autoPlay.selectBestCandidate(
            visibleFrames: [
                (IndexPath(item: 0, section: 0), CGRect(x: 0, y: 20, width: 390, height: 200)),
                (IndexPath(item: 1, section: 0), CGRect(x: 0, y: 300, width: 390, height: 200))
            ],
            viewport: viewport
        )
        XCTAssertEqual(picked, IndexPath(item: 1, section: 0))

        XCTAssertEqual(ShellLocationFormatter.formatDistance(meters: 350), "350m")
        XCTAssertEqual(ShellLocationFormatter.formatDistance(meters: 2450), "2.5km")

        let suite = "coreshell.test.clip.\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let parser = ShellClipboardSmartParser(storage: kv)
        let first = parser.parseIfUnconsumed("复制打开 #VIP2026 领取奖励")
        XCTAssertEqual(first?.value, "VIP2026")
        // 已消费口令自动去重
        XCTAssertNil(parser.parseIfUnconsumed("复制打开 #VIP2026 领取奖励"))

        let checkIn = ShellCheckInCalendarView()
        checkIn.configure(streakDays: 3, isCheckedToday: false)
        checkIn.performCheckIn()
        XCTAssertEqual(checkIn.checkedDays, 4)
        XCTAssertTrue(checkIn.isCheckedToday)
    }

    @MainActor
    func testStoreSWRRepositoryAndMockServer() async throws {
        struct CounterState: Equatable, Sendable {
            var count: Int = 0
            var tag: String = "a"
        }
        enum CounterAction: Sendable { case inc, setTag(String) }

        let store = ShellStore<CounterState, CounterAction>(initialState: CounterState()) { state, action in
            switch action {
            case .inc: state.count += 1
            case let .setTag(t): state.tag = t
            }
        }
        var countUpdates: [Int] = []
        store.select(\.count) { countUpdates.append($0) }
        store.send(.setTag("b")) // count 未变不应触发
        store.send(.inc)
        XCTAssertEqual(countUpdates, [0, 1])

        let suite = "coreshell.test.swr.\(UUID().uuidString)"
        let kv = UserDefaultsKVStorage(suiteName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let repo = ShellSWRRepository<String>(storage: kv)
        var firstPass: [ShellSWRSource] = []
        for try await item in repo.load(key: "feed", fetcher: { "v1" }) {
            firstPass.append(item.source)
        }
        XCTAssertEqual(firstPass, [.network])

        var secondPass: [(ShellSWRSource, String)] = []
        for try await item in repo.load(key: "feed", fetcher: { "v2" }) {
            secondPass.append((item.source, item.value))
        }
        XCTAssertEqual(secondPass.count, 2)
        XCTAssertEqual(secondPass[0].0, .cache)
        XCTAssertEqual(secondPass[0].1, "v1")
        XCTAssertEqual(secondPass[1].0, .network)
        XCTAssertEqual(secondPass[1].1, "v2")

        let mockServer = ShellMockServer()
        mockServer.register(ShellMockRouteRule(method: "GET", pathContains: "/v1/items", responseBody: Data("{}".utf8)))
        mockServer.setEnabled(true)
        let req = URLRequest(url: URL(string: "https://api.coreshell.dev/v1/items")!)
        XCTAssertNotNil(mockServer.match(request: req))
        mockServer.setEnabled(false)
    }
}
