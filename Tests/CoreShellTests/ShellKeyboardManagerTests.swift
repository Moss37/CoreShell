@testable import CoreShell
import UIKit
import XCTest

final class ShellKeyboardManagerTests: XCTestCase {

    @MainActor
    func testOverlapHeightAccountsForTabBarAndBindConstraintUpdatesCleanly() {
        let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
        let window = UIWindow(frame: screen)
        // 模拟底部存在 83pt TabBar + HomeIndicator 的容器（底边位于 y = 761）
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 761))
        let target = UIView()
        target.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(target)
        window.addSubview(container)
        window.makeKeyAndVisible()

        let bottomConstraint = target.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        NSLayoutConstraint.activate([
            target.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            target.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            target.heightAnchor.constraint(equalToConstant: 50),
            bottomConstraint
        ])
        window.layoutIfNeeded()

        let manager = ShellKeyboardManager(notificationCenter: NotificationCenter())
        var recordedOverlap: CGFloat = -1
        let token = manager.bind(bottomConstraint: bottomConstraint, in: container, animated: false) { _, overlap in
            recordedOverlap = overlap
        }
        defer { token.invalidate() }

        // 模拟键盘弹出：高度 336pt（屏幕底部 y = 508...844），容器内真实遮挡 = 761 - 508 = 253pt
        manager.handleKeyboardEvent(
            frameEnd: CGRect(x: 0, y: 508, width: 390, height: 336),
            duration: 0,
            curveRawValue: UIView.AnimationCurve.easeInOut.rawValue,
            isHiding: false,
            screenBounds: screen
        )
        XCTAssertTrue(manager.currentState.isVisible)
        XCTAssertEqual(recordedOverlap, 253, accuracy: 0.5)
        XCTAssertEqual(bottomConstraint.constant, -253, accuracy: 0.5)

        // 模拟键盘收起
        manager.handleKeyboardEvent(
            frameEnd: CGRect(x: 0, y: 844, width: 390, height: 336),
            duration: 0,
            curveRawValue: UIView.AnimationCurve.easeInOut.rawValue,
            isHiding: true,
            screenBounds: screen
        )
        XCTAssertFalse(manager.currentState.isVisible)
        XCTAssertEqual(recordedOverlap, 0, accuracy: 0.5)
        XCTAssertEqual(bottomConstraint.constant, 0, accuracy: 0.5)
    }

    @MainActor
    func testChatComposerAutomaticallyAvoidsKeyboardAndCoordinatesWithPanels() {
        let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
        let window = UIWindow(frame: screen)
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 761))
        window.addSubview(container)
        window.makeKeyAndVisible()

        let manager = ShellKeyboardManager(notificationCenter: NotificationCenter())
        let composer = ShellChatComposer(keyboardManager: manager)
        container.addSubview(composer)
        NSLayoutConstraint.activate([
            composer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            composer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            composer.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        window.layoutIfNeeded()

        // 聚焦输入框并弹出键盘（336pt -> 容器内真实避让 253pt）
        XCTAssertTrue(composer.textView.becomeFirstResponder())
        manager.handleKeyboardEvent(
            frameEnd: CGRect(x: 0, y: 508, width: 390, height: 336),
            duration: 0,
            curveRawValue: 7,
            isHiding: false,
            screenBounds: screen
        )
        XCTAssertEqual(composer.currentKeyboardOverlapHeight, 253, accuracy: 0.5)

        // 切换到表情面板：键盘 spacer 立即归零，由表情面板无缝顶替
        composer.controller.setMode(.emoji)
        XCTAssertEqual(composer.currentKeyboardOverlapHeight, 0, accuracy: 0.5)
        XCTAssertTrue(composer.isEmojiPanelVisible)

        // dismissInput 统一收起面板与键盘
        composer.dismissInput()
        XCTAssertFalse(composer.isEmojiPanelVisible)
        XCTAssertEqual(composer.currentKeyboardOverlapHeight, 0, accuracy: 0.5)
    }
}
