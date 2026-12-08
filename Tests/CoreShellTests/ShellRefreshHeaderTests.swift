@testable import CoreShell
import UIKit
import XCTest

final class ShellRefreshHeaderTests: XCTestCase {

    @MainActor
    func testRefreshHeaderLifecycleInsetBalanceLastUpdatedTimeAndReplacement() {
        let key = "test.refresh.time.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }

        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        var refreshCount = 0
        let header = ShellRefreshHeader(height: 54, lastUpdatedTimeKey: key) {
            refreshCount += 1
        }
        header.setTitle("继续下拉刷新", for: .idle)
        header.setTitle("松手立刻更新", for: .pulling)
        header.setTitle("加载最新内容...", for: .refreshing)

        scrollView.shellRefreshHeader = header
        XCTAssertTrue(scrollView.alwaysBounceVertical)
        XCTAssertEqual(header.frame.origin.y, -54)
        XCTAssertEqual(header.state, .idle)
        XCTAssertEqual(header.stateLabel.text, "继续下拉刷新")
        XCTAssertEqual(header.lastUpdatedLabel.text, "最后更新：无记录")

        // 1) 主动触发刷新：contentInset.top 精确增加 54pt，箭头隐藏、菊花启动，回调触发一次
        header.beginRefreshing(animated: false)
        XCTAssertEqual(header.state, .refreshing)
        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(scrollView.contentInset.top, 54, accuracy: 0.5)
        XCTAssertTrue(header.arrowImageView.isHidden)
        XCTAssertTrue(header.activityIndicator.isAnimating)
        XCTAssertEqual(header.stateLabel.text, "加载最新内容...")

        // 2) 结束刷新：contentInset.top 精确归零，更新时间写入“今天 HH:mm”
        header.endRefreshing(animated: false)
        XCTAssertEqual(header.state, .idle)
        XCTAssertEqual(scrollView.contentInset.top, 0, accuracy: 0.5)
        XCTAssertFalse(header.arrowImageView.isHidden)
        XCTAssertFalse(header.activityIndicator.isAnimating)
        XCTAssertTrue((header.lastUpdatedLabel.text ?? "").hasPrefix("最后更新：今天 "))

        // 3) 刷新中替换新的 refreshHeader：旧头自动移除且不残留 contentInset 漂移
        header.beginRefreshing(animated: false)
        XCTAssertEqual(scrollView.contentInset.top, 54, accuracy: 0.5)
        let replacement = ShellRefreshHeader(height: 60)
        scrollView.shellRefreshHeader = replacement
        XCTAssertNil(header.superview)
        XCTAssertEqual(scrollView.contentInset.top, 0, accuracy: 0.5)
        XCTAssertTrue(replacement.superview === scrollView)
    }

    @MainActor
    func testShellCollectionListMountsShellRefreshHeader() {
        final class StubCell: UIView {}
        var refreshed = 0
        let list = ShellCollectionList<String, StubCell> { _, _, _ in }
            .enablePullToRefresh {
                refreshed += 1
            }

        guard let header = list.refreshHeader else {
            return XCTFail("Expected ShellCollectionList to mount ShellRefreshHeader")
        }
        header.minimumRefreshingDuration = 0
        XCTAssertTrue(list.collectionView.shellRefreshHeader === header)

        header.beginRefreshing(animated: false)
        XCTAssertEqual(refreshed, 1)
        XCTAssertTrue(header.isRefreshing)

        list.reload(items: ["A", "B"], hasMore: false)
        XCTAssertFalse(header.isRefreshing)
    }

    @MainActor
    func testMinimumRefreshingDurationPreservesIntermediateRefreshingState() async {
        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        let header = ShellRefreshHeader(height: 54)
        header.minimumRefreshingDuration = 0.2
        scrollView.shellRefreshHeader = header

        header.beginRefreshing(animated: true)
        XCTAssertEqual(header.state, .refreshing)
        XCTAssertEqual(scrollView.contentInset.top, 54, accuracy: 0.5)

        // 模拟极快返回的接口：立即调用 endRefreshing(animated: true) 时，应先保持悬停刷新过程
        header.endRefreshing(animated: true)
        XCTAssertEqual(header.state, .refreshing)
        XCTAssertTrue(header.activityIndicator.isAnimating)
        XCTAssertEqual(scrollView.contentInset.top, 54, accuracy: 0.5)

        // 等待超过最小悬停时长 + 收起动画后，自动平滑回到 idle 且 contentInset 归零
        let deadline = Date().addingTimeInterval(1.2)
        while header.state != .idle && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(header.state, .idle)
        XCTAssertEqual(scrollView.contentInset.top, 0, accuracy: 0.5)
    }

    @MainActor
    func testSimulatedDragTransitionsIdlePullingAndRefreshing() {
        final class DraggingScrollView: UIScrollView {
            var simulatedDragging = false
            override var isDragging: Bool { simulatedDragging }
        }

        let scrollView = DraggingScrollView(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        var refreshCount = 0
        let header = ShellRefreshHeader(height: 54) {
            refreshCount += 1
        }
        header.enablesHapticFeedback = false
        scrollView.shellRefreshHeader = header

        // 1) 下拉未过阈值：仍为 idle，pullingPercent 按比例变化
        scrollView.simulatedDragging = true
        scrollView.contentOffset = CGPoint(x: 0, y: -27)
        XCTAssertEqual(header.state, .idle)
        XCTAssertEqual(header.pullingPercent, 0.5, accuracy: 0.05)

        // 2) 继续下拉超过 54pt：同步切入 pulling（松开立即刷新）
        scrollView.contentOffset = CGPoint(x: 0, y: -64)
        XCTAssertEqual(header.state, .pulling)
        XCTAssertEqual(header.stateLabel.text, "松开立即刷新")

        // 3) 未松手直接推回阈值以内：取消刷新，回到 idle
        scrollView.contentOffset = CGPoint(x: 0, y: -20)
        XCTAssertEqual(header.state, .idle)
        XCTAssertEqual(header.stateLabel.text, "下拉可以刷新")
        XCTAssertEqual(refreshCount, 0)

        // 4) 再次拉过阈值后松手：进入 refreshing 并触发回调与悬停 inset
        scrollView.contentOffset = CGPoint(x: 0, y: -64)
        XCTAssertEqual(header.state, .pulling)
        scrollView.simulatedDragging = false
        scrollView.contentOffset = CGPoint(x: 0, y: -62)
        XCTAssertEqual(header.state, .refreshing)
        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(scrollView.contentInset.top, 54, accuracy: 0.5)
    }

    @MainActor
    func testRefreshFooterFollowsContentSizeAndBalancesBottomInset() {
        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        var loadMoreCount = 0
        let footer = ShellRefreshFooter(height: 44) {
            loadMoreCount += 1
        }
        footer.minimumRefreshingDuration = 0
        scrollView.shellRefreshFooter = footer

        // 空内容时自动隐藏且不增加 contentInset.bottom
        XCTAssertTrue(footer.isHidden)
        XCTAssertEqual(scrollView.contentInset.bottom, 0, accuracy: 0.5)

        // 内容更新为 420pt：footer 紧贴 y == 420，自动显示并精确增加 44pt 底部 inset
        scrollView.contentSize = CGSize(width: 375, height: 420)
        XCTAssertFalse(footer.isHidden)
        XCTAssertEqual(footer.frame.origin.y, 420, accuracy: 0.5)
        XCTAssertEqual(scrollView.contentInset.bottom, 44, accuracy: 0.5)

        // 加载 → 失败 → 重试 → 全部加载完毕 → 重置
        footer.beginRefreshing()
        XCTAssertEqual(loadMoreCount, 1)
        XCTAssertEqual(footer.state, .refreshing)
        XCTAssertTrue(footer.activityIndicator.isAnimating)

        footer.endRefreshingWithError("网络超时", animated: false)
        XCTAssertEqual(footer.state, .failed(message: "网络超时"))
        XCTAssertFalse(footer.retryButton.isHidden)

        footer.endRefreshingWithNoMoreData(animated: false)
        XCTAssertEqual(footer.state, .noMoreData)
        XCTAssertEqual(footer.stateLabel.text, "已经全部加载完毕")

        footer.resetNoMoreData()
        XCTAssertEqual(footer.state, .idle)

        // 移除或替换时精确还原 contentInset.bottom
        scrollView.shellRefreshFooter = nil
        XCTAssertEqual(scrollView.contentInset.bottom, 0, accuracy: 0.5)
    }

    @MainActor
    func testCustomSubclassesAndGifImagesCustomization() {
        final class CustomHeader: ShellRefreshHeader {
            var prepared = false
            var lastPercent: CGFloat = -1
            var transitions: [(ShellRefreshState, ShellRefreshState)] = []

            override func prepare() {
                prepared = true
            }

            override func pullingPercentDidChange(_ percent: CGFloat) {
                super.pullingPercentDidChange(percent)
                lastPercent = percent
            }

            override func stateDidChange(from oldState: ShellRefreshState, to newState: ShellRefreshState, animated: Bool) {
                super.stateDidChange(from: oldState, to: newState, animated: animated)
                transitions.append((oldState, newState))
            }
        }

        final class CustomFooter: ShellRefreshFooter {
            var prepared = false
            var recordedStates: [ShellRefreshFooterState] = []

            override func prepare() {
                prepared = true
            }

            override func stateDidChange(from oldState: ShellRefreshFooterState, to newState: ShellRefreshFooterState) {
                super.stateDidChange(from: oldState, to: newState)
                recordedStates.append(newState)
            }
        }

        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        let customHeader = CustomHeader(height: 60)
        customHeader.minimumRefreshingDuration = 0
        scrollView.shellRefreshHeader = customHeader

        XCTAssertTrue(customHeader.prepared)
        customHeader.beginRefreshing(animated: false)
        XCTAssertEqual(customHeader.lastPercent, 1.0, accuracy: 0.01)
        XCTAssertTrue(customHeader.transitions.contains(where: { $0.1 == .refreshing }))
        customHeader.endRefreshing(animated: false)
        XCTAssertEqual(customHeader.state, .idle)

        let customFooter = CustomFooter(height: 50)
        customFooter.minimumRefreshingDuration = 0
        scrollView.shellRefreshFooter = customFooter
        XCTAssertTrue(customFooter.prepared)
        customFooter.beginRefreshing()
        customFooter.endRefreshingWithNoMoreData(animated: false)
        XCTAssertTrue(customFooter.recordedStates.contains(.refreshing))
        XCTAssertTrue(customFooter.recordedStates.contains(.noMoreData))

        // 序列帧模式（MJRefreshGifHeader / MJRefreshAutoGifFooter 风格）
        let gifHeader = ShellRefreshHeader()
        let img = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { _ in }
        gifHeader.setImages([img, img], duration: 0.4, for: .refreshing)
        gifHeader.beginRefreshing(animated: false)
        XCTAssertFalse(gifHeader.gifImageView.isHidden)
        XCTAssertTrue(gifHeader.gifImageView.isAnimating)
    }
}
