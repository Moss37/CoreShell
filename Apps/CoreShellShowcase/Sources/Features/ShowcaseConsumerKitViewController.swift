import CoreShell
import CoreShellConsumerKit
import UIKit

/// C 端用户应用通用组件与业务逻辑全家桶交互演示页（覆盖 8 大场景域全部新增能力）
@MainActor
public final class ShowcaseConsumerKitViewController: UIViewController {
    public let scroll = ShellScrollStack(spacing: ShellMetrics.md)

    public let growthStatusLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let posterPreview = UIImageView()
    public let socialStatusLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let commerceStatusLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let mediaStatusLabel = ShellLabel(style: .caption, color: .textSecondary)
    public let radStatusLabel = ShellLabel(style: .caption, color: .textSecondary)

    private let demoKV: UserDefaultsKVStorage
    private let popupCoordinator: ShellPopupCoordinator
    private let interactionStore = ShellInteractionStateStore()
    private let likeButton = ShellLikeButton()
    private let miniAudioBar = ShellMiniAudioBar()
    private let checkInView = ShellCheckInCalendarView()
    private let marqueeView = ShellMarqueeView()
    private let skeletonView = ShellSkeletonView()
    private var isShimmering = false

    public init(suiteName: String = "com.enterprise.coreshell.showcase.consumer_kit") {
        let kv = UserDefaultsKVStorage(suiteName: suiteName)
        self.demoKV = kv
        self.popupCoordinator = ShellPopupCoordinator(storage: kv)
        super.init(nibName: nil, bundle: nil)
        title = "C 端组件全家桶"
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        view.addSubview(scroll)
        scroll.shell.pinEdges(to: view.safeAreaLayoutGuide)

        setupNoticeAndMarqueeHeader()
        setupGrowthCard()
        setupFeedAndSocialCard()
        setupCommerceAndFormsCard()
        setupOnboardingAndCheckInCard()
        setupMediaAndSearchCard()
        setupRADAndMicroInteractionsCard()
    }

    // MARK: - 顶部跑马灯与轻通知条

    private func setupNoticeAndMarqueeHeader() {
        marqueeView.setMessages([
            "欢迎体验 CoreShell C 端组件全家桶：36 项通用组件开箱即用",
            "恭喜用户尾号 8821 获得年度 VIP 会员体验卡",
            "零第三方依赖 · Swift 6 严格并发安全 · 纯 UIKit"
        ])
        scroll.add(marqueeView)
    }

    // MARK: - 1. 增长变现与弹窗治理

    private func setupGrowthCard() {
        let card = makeCard(
            title: "1. 增长变现与弹窗频控",
            statusLabel: growthStatusLabel,
            initial: "演示优先级弹窗排队、开屏广告、好评引导阈值与社交裂变海报生成。"
        )

        posterPreview.contentMode = .scaleAspectFit
        posterPreview.backgroundColor = ShellColor.bgCanvas.uiColor
        posterPreview.layer.cornerRadius = ShellMetrics.radiusSm
        posterPreview.clipsToBounds = true
        posterPreview.translatesAutoresizingMaskIntoConstraints = false
        posterPreview.heightAnchor.constraint(equalToConstant: 140).isActive = true

        let popupBtn = ShellButton("触发 2 个优先级弹窗排队演示", variant: .primary)
        popupBtn.onTap { [weak self] in self?.runPopupQueueDemo() }

        let splashBtn = ShellButton("预览开屏广告（3 秒倒计时跳过）", variant: .secondary)
        splashBtn.onTap { [weak self] in self?.presentSplashAdDemo() }

        let posterBtn = ShellButton("生成高清裂变分享海报（含二维码）", variant: .secondary)
        posterBtn.onTap { [weak self] in self?.runPosterDemo() }

        let reviewBtn = ShellButton("模拟正向行为触发智能好评引导", variant: .secondary)
        reviewBtn.onTap { [weak self] in self?.runReviewPrompterDemo() }

        let iapBtn = ShellButton("刷新 StoreKit 2 会员权益快照", variant: .secondary)
        iapBtn.onTap { [weak self] in self?.runIAPEntitlementsDemo() }

        card.contentStack.add([posterPreview, popupBtn, splashBtn, posterBtn, reviewBtn, iapBtn])
        scroll.add(card)
    }

    public func runPopupQueueDemo() {
        popupCoordinator.resetFrequency(for: "promo_low")
        popupCoordinator.resetFrequency(for: "vip_high")
        var order: [String] = []

        popupCoordinator.enqueue(ShellPopupRequest(id: "promo_low", priority: 10, frequency: .oncePerSession) { [weak self] done in
            order.append("promo_low")
            let alert = UIAlertController(title: "低优先级活动弹窗 (P=10)", message: "高优先级关闭后自动顺次弹出。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "知道了", style: .default) { _ in done() })
            self?.present(alert, animated: true)
        })
        popupCoordinator.enqueue(ShellPopupRequest(id: "vip_high", priority: 100, frequency: .oncePerSession) { [weak self] done in
            order.append("vip_high")
            let alert = UIAlertController(title: "高优先级弹窗 (P=100)", message: "关闭后队列自动弹出下一个。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "下一步", style: .default) { _ in done() })
            self?.present(alert, animated: true)
        })
        growthStatusLabel.text = "已入队 2 个弹窗，当前活跃：\(popupCoordinator.activePopupID ?? "-")，剩余排队：\(popupCoordinator.pendingIDs().count)"
    }

    public func presentSplashAdDemo() {
        let item = ShellSplashAdItem(
            id: "splash_demo",
            title: "CoreShell 超级会员节",
            subtitle: "全场组件 0 依赖极速启动 · 点击体验路由跳转",
            durationSeconds: 3,
            targetURL: URL(string: "coreshell:///showcase/detail/999")
        )
        let vc = ShellSplashAdViewController(item: item) { [weak self] tappedURL in
            if let tappedURL {
                _ = Shell.router.open(url: tappedURL, style: .push)
            }
            self?.growthStatusLabel.text = tappedURL != nil ? "开屏已点击并跳转路由" : "开屏已跳过或倒计时结束"
        }
        present(vc, animated: true)
    }

    public func runPosterDemo() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let spec = ShellSharePosterSpec(
                title: "CoreShell C 端极速开发套件",
                subtitle: "内置瀑布流、大图浏览、SKU 选择器、评论抽屉与 SWR 秒开缓存。",
                authorName: "CoreShell 产品团队",
                inviteCode: "CS2026VIP",
                qrPayload: "https://coreshell.dev/invite/CS2026VIP"
            )
            let img = await ShellSharePosterGenerator.render(spec: spec)
            self.posterPreview.image = img
            self.growthStatusLabel.text = "海报已生成：\(Int(img.size.width))x\(Int(img.size.height))pt"
        }
    }

    // MARK: - 2. 内容信息流与社交互动

    private func setupFeedAndSocialCard() {
        let card = makeCard(
            title: "2. 内容信息流与社交互动",
            statusLabel: socialStatusLabel,
            initial: "包含富文本折叠/@/#话题#高亮、跨页点赞乐观同步、大图浏览器与半屏评论抽屉。"
        )

        let expandable = ShellExpandableTextView()
        expandable.collapsedLineCount = 2
        expandable.fullText = "今天使用 #CoreShell# 搭建了全新的 C 端社区首页，@研发同学 实测瀑布流与大图跟手下滑关闭非常丝滑，欢迎访问 https://coreshell.dev 了解更多架构细节与组件演示！"

        interactionStore.seed(itemID: "post_101", state: ShellInteractionState(isLiked: false, likeCount: 98))
        likeButton.setLiked(false, count: 98, animated: false)
        likeButton.onToggle = { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.interactionStore.toggleLike(itemID: "post_101")
            }
        }
        _ = interactionStore.observe { [weak self] itemID, state in
            guard itemID == "post_101" else { return }
            self?.likeButton.setLiked(state.isLiked, count: state.likeCount, animated: false)
            self?.socialStatusLabel.text = "跨页互动状态同步：post_101 点赞=\(state.isLiked)，计数=\(state.likeCount)"
        }

        let photoBtn = ShellButton("打开沉浸式大图浏览器（支持缩放与下拉关闭）", variant: .primary)
        photoBtn.onTap { [weak self] in self?.presentPhotoBrowserDemo() }

        let commentBtn = ShellButton("打开半屏多级评论抽屉", variant: .secondary)
        commentBtn.onTap { [weak self] in self?.presentCommentSheetDemo() }

        let waterfallBtn = ShellButton("打开双列瀑布流演示（ShellWaterfallLayout）", variant: .secondary)
        waterfallBtn.onTap { [weak self] in
            self?.navigationController?.pushViewController(ShowcaseWaterfallDemoViewController(), animated: true)
        }

        let segmentedBtn = ShellButton("打开分段多页联动演示（ShellSegmentedPagerView）", variant: .secondary)
        segmentedBtn.onTap { [weak self] in
            self?.navigationController?.pushViewController(ShowcaseSegmentedDemoViewController(), animated: true)
        }

        card.contentStack.add([expandable, likeButton, photoBtn, commentBtn, waterfallBtn, segmentedBtn])
        scroll.add(card)
    }

    public func presentPhotoBrowserDemo() {
        let colors: [UIColor] = [.systemIndigo, .systemTeal, .systemOrange]
        let sampleImages = colors.enumerated().map { idx, color in
            UIGraphicsImageRenderer(size: CGSize(width: 400, height: 520)).image { ctx in
                color.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 520))
                NSString(string: "示例图片 #\(idx + 1)").draw(
                    at: CGPoint(x: 110, y: 230),
                    withAttributes: [.font: UIFont.boldSystemFont(ofSize: 32), .foregroundColor: UIColor.white]
                )
            }
        }
        present(ShellPhotoBrowserViewController(images: sampleImages, initialIndex: 0), animated: true)
    }

    public func presentCommentSheetDemo() {
        let vc = ShellCommentSheetViewController(comments: [
            ShellCommentItem(author: "林小北", content: "这套纯 UIKit 底座太香了！", likeCount: 42, replies: [
                ShellCommentItem(author: "作者", content: "感谢支持，零三方依赖很稳！", likeCount: 8)
            ]),
            ShellCommentItem(author: "陈同学", content: "半屏评论抽屉和键盘联动体验很棒。", likeCount: 19)
        ])
        let sheet = ShellBottomSheetController(contentViewController: UINavigationController(rootViewController: vc))
        present(sheet, animated: true)
    }

    // MARK: - 3. 电商交易与高频交互表单

    private func setupCommerceAndFormsCard() {
        let card = makeCard(
            title: "3. 电商交易与高频交互控件",
            statusLabel: commerceStatusLabel,
            initial: "内置 SKU 库存联动选择、6 位验证码框、精准倒计时、星级评分、流式标签与骨架屏。"
        )

        let otpInput = ShellOTPCodeInputView(length: 6)
        otpInput.onComplete = { [weak self] code in
            self?.commerceStatusLabel.text = "验证码输入完成：\(code)"
            Shell.hud.toast("已输入验证码：\(code)", style: .success)
        }

        let countdownBtn = ShellCountdownButton(idleTitle: "获取短信验证码（60s）")
        countdownBtn.addAction(UIAction { _ in
            countdownBtn.start(seconds: 60)
        }, for: .touchUpInside)

        let ratingView = ShellRatingStarView()
        ratingView.onRatingChange = { [weak self] score in
            self?.commerceStatusLabel.text = "当前评分：\(score) 星"
        }

        let tagFlow = ShellTagFlowView()
        tagFlow.allowsMultipleSelection = true
        tagFlow.setTags(["包邮", "次日达", "官方自营", "支持7天无理由"], selected: ["官方自营"])
        tagFlow.onSelectionChange = { [weak self] tags in
            self?.commerceStatusLabel.text = "已选标签：\(tags.joined(separator: "、"))"
        }

        skeletonView.translatesAutoresizingMaskIntoConstraints = false
        skeletonView.heightAnchor.constraint(equalToConstant: 24).isActive = true

        let shimmerBtn = ShellButton("切换骨架屏流光动效", variant: .secondary)
        shimmerBtn.onTap { [weak self] in
            guard let self else { return }
            self.isShimmering.toggle()
            if self.isShimmering {
                self.skeletonView.startShimmering()
            } else {
                self.skeletonView.stopShimmering()
            }
        }

        let skuBtn = ShellButton("打开多规格 SKU 库存联动选择器", variant: .primary)
        skuBtn.onTap { [weak self] in self?.presentSKUPickerDemo() }

        card.contentStack.add([otpInput, countdownBtn, ratingView, tagFlow, skeletonView, shimmerBtn, skuBtn])
        scroll.add(card)
    }

    public func presentSKUPickerDemo() {
        let engine = ShellSKUMatrixEngine(
            dimensions: ["颜色", "容量"],
            variants: [
                ShellSKUVariant(skuID: "SKU-BLK-256", attributes: ["颜色": "曜石黑", "容量": "256GB"], priceYuan: 5999, stock: 12),
                ShellSKUVariant(skuID: "SKU-BLK-512", attributes: ["颜色": "曜石黑", "容量": "512GB"], priceYuan: 6999, stock: 0),
                ShellSKUVariant(skuID: "SKU-SLV-256", attributes: ["颜色": "钛银", "容量": "256GB"], priceYuan: 6199, stock: 5)
            ]
        )
        let picker = ShellSKUPickerViewController(engine: engine)
        picker.onConfirm = { [weak self] variant in
            self?.commerceStatusLabel.text = "已选 SKU：\(variant.skuID) · ¥\(variant.priceYuan)"
        }
        let sheet = ShellBottomSheetController(contentViewController: UINavigationController(rootViewController: picker))
        present(sheet, animated: true)
    }

    // MARK: - 4. 登录模板、引导与签到留存

    private func setupOnboardingAndCheckInCard() {
        scroll.add(checkInView)
        checkInView.onCheckIn = { streak in
            Shell.hud.toast("签到成功！已连续签到 \(streak) 天", style: .success)
        }

        let card = ShellCard(spacing: ShellMetrics.sm)
        let title = ShellLabel(style: .title2, color: .textPrimary)
        title.text = "4. 登录模板与新手引导"

        let loginBtn = ShellButton("打开 C 端通用登录页（含协议抖动）", variant: .primary)
        loginBtn.onTap { [weak self] in
            let loginVC = ShellLoginFlowViewController()
            self?.present(UINavigationController(rootViewController: loginVC), animated: true)
        }

        let coachBtn = ShellButton("演示新手抠洞高亮气泡引导", variant: .secondary)
        coachBtn.onTap { [weak self] in
            guard let self, let container = self.view.window ?? self.view else { return }
            _ = ShellCoachMarkOverlay.showIfNeeded(
                key: "demo_checkin",
                targetView: self.checkInView,
                message: "每日点击此处即可完成签到领取积分奖励！",
                in: container,
                storage: self.demoKV,
                force: true
            )
        }

        let privacyBtn = ShellButton("演示多版本隐私协议重签弹窗", variant: .secondary)
        privacyBtn.onTap { [weak self] in self?.runPrivacyConsentDemo() }

        card.contentStack.add([title, loginBtn, coachBtn, privacyBtn])
        scroll.add(card)
    }

    // MARK: - 5 & 6. 音视频、扫码、搜索、城市选择与反馈

    private func setupMediaAndSearchCard() {
        let card = makeCard(
            title: "5. 音视频 · 扫码 · 搜索 · LBS · 反馈",
            statusLabel: mediaStatusLabel,
            initial: "集成全局迷你音频条、原生扫码、搜索框架、城市选择器与意见反馈页。"
        )

        ShellAudioPlayerService.shared.setQueue([
            ShellAudioTrack(id: "t1", title: "CoreShell 架构电台 Ep.1", artist: "技术播客", url: URL(string: "https://example.com/ep1.mp3")!, durationSeconds: 320),
            ShellAudioTrack(id: "t2", title: "Swift 6 并发实战 Ep.2", artist: "技术播客", url: URL(string: "https://example.com/ep2.mp3")!, durationSeconds: 410)
        ])
        miniAudioBar.render(track: ShellAudioPlayerService.shared.currentTrack, isPlaying: false)
        ShellAudioPlayerService.shared.onStateChange = { [weak self] track, playing in
            self?.miniAudioBar.render(track: track, isPlaying: playing)
        }

        let scanBtn = ShellButton("打开原生扫一扫（含模拟器模拟）", variant: .primary)
        scanBtn.onTap { [weak self] in
            let scanner = ShellCameraScannerViewController { [weak self] code in
                self?.mediaStatusLabel.text = "扫码结果：\(code)"
            }
            self?.present(UINavigationController(rootViewController: scanner), animated: true)
        }

        let searchBtn = ShellButton("打开 C 端通用搜索页（历史/热搜）", variant: .secondary)
        searchBtn.onTap { [weak self] in
            guard let self else { return }
            let searchVC = ShellSearchContainerViewController(storage: self.demoKV)
            self.navigationController?.pushViewController(searchVC, animated: true)
        }

        let cityBtn = ShellButton("打开城市选择 + 计算 LBS 距离", variant: .secondary)
        cityBtn.onTap { [weak self] in
            let picker = ShellCityPickerViewController()
            picker.onSelectCity = { [weak self] city in
                let dist = ShellLocationFormatter.distanceMeters(from: (31.2304, 121.4737), to: (31.2397, 121.4998))
                self?.mediaStatusLabel.text = "已选城市：\(city) · 示例距离：\(ShellLocationFormatter.formatDistance(meters: dist))"
            }
            self?.present(UINavigationController(rootViewController: picker), animated: true)
        }

        let feedbackBtn = ShellButton("打开意见反馈工单页", variant: .secondary)
        feedbackBtn.onTap { [weak self] in
            let fb = ShellFeedbackViewController()
            fb.onSubmit = { [weak self] sub in
                self?.mediaStatusLabel.text = "已提交反馈（\(sub.category)）：\(sub.content)"
            }
            self?.present(UINavigationController(rootViewController: fb), animated: true)
        }

        let cropBtn = ShellButton("打开圆形头像裁剪器（ShellImageCropper）", variant: .secondary)
        cropBtn.onTap { [weak self] in self?.presentImageCropperDemo() }

        let videoBtn = ShellButton("预览原生视频播放器控件（静音/倍速）", variant: .secondary)
        videoBtn.onTap { [weak self] in self?.presentVideoPlayerDemo() }

        card.contentStack.add([miniAudioBar, scanBtn, cropBtn, videoBtn, searchBtn, cityBtn, feedbackBtn])
        scroll.add(card)
    }

    // MARK: - 7 & 8. 顶部轻横幅、口令识别、SWR 秒开与 Mock Server

    private func setupRADAndMicroInteractionsCard() {
        let card = makeCard(
            title: "6. 轻通知条 · 口令识别 · SWR 秒开 · Mock",
            statusLabel: radStatusLabel,
            initial: "演示仿微信顶部消息横幅、分享口令识别去重与 SWR 缓存秒开流。"
        )

        let noticeBtn = ShellButton("弹出仿微信顶部轻通知条", variant: .primary)
        noticeBtn.onTap { [weak self] in
            ShellFloatingNoticeBar.show(
                title: "收到一条新私信",
                subtitle: "产品经理：C 端组件全家桶已经全部就绪，点击查看！",
                in: self?.view.window
            ) {
                Shell.hud.toast("已点击顶部轻通知条", style: .info)
            }
        }

        let swrBtn = ShellButton("执行 SWR 首屏秒开 + 口令识别演示", variant: .secondary)
        swrBtn.onTap { [weak self] in self?.runSWRAndTokenDemo() }

        card.contentStack.add([noticeBtn, swrBtn])
        scroll.add(card)
    }

    public func runSWRAndTokenDemo() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let parser = ShellClipboardSmartParser(storage: self.demoKV)
            let token = parser.parseIfUnconsumed("【CoreShell口令#INVITE_\(Int.random(in: 1000...9999))】复制打开")

            let repo = ShellSWRRepository<String>(storage: self.demoKV)
            var emissions: [String] = []
            do {
                for try await emission in repo.load(key: "home_feed_banner", fetcher: {
                    return "远端最新精选榜单 v\(Int.random(in: 2...9))"
                }) {
                    emissions.append("\(emission.source.rawValue):\(emission.value)")
                }
            } catch {}

            self.radStatusLabel.text = """
            口令识别：\(token?.value ?? "已消费/无新口令")
            SWR 发射序列：\(emissions.joined(separator: " -> "))
            """
        }
    }


    public func runReviewPrompterDemo() {
        let prompter = ShellAppReviewPrompter(
            config: ShellReviewPromptConfig(minPositiveEvents: 2, cooldownDays: 30),
            storage: demoKV
        )
        let triggered = prompter.recordPositiveEvent(autoPrompt: false)
        growthStatusLabel.text = triggered
            ? "已达好评引导阈值（可拉起 SKStoreReviewController / AppStore.requestReview）"
            : "已记录 1 次正向事件，再次点击将达到好评触发阈值"
    }

    public func runIAPEntitlementsDemo() {
        Task { @MainActor [weak self] in
            let entitlements = await ShellIAPStoreManager.shared.refreshCurrentEntitlements()
            self?.growthStatusLabel.text = "StoreKit 2 当前已激活权益数：\(entitlements.count)"
        }
    }

    public func runPrivacyConsentDemo() {
        let mgr = ShellPrivacyConsentManager(storage: demoKV)
        let policy = ShellPrivacyPolicyVersion(
            version: "2.0.\(Int.random(in: 1...99))",
            title: "隐私政策更新提示",
            summary: "我们更新了数据安全与权限说明条款，同意后将自动激活三方合规服务总线。"
        )
        mgr.presentIfNeeded(policy: policy, from: self) {
            Shell.hud.toast("已同意新版隐私协议", style: .success)
        }
    }

    public func presentImageCropperDemo() {
        let sample = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            NSString(string: "Avatar").draw(
                at: CGPoint(x: 130, y: 120),
                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 42), .foregroundColor: UIColor.white]
            )
        }
        let cropper = ShellImageCropperViewController(image: sample, mode: .circle) { [weak self] cropped in
            self?.posterPreview.image = cropped
            self?.mediaStatusLabel.text = "圆形裁剪完成：\(Int(cropped.size.width))x\(Int(cropped.size.height))pt"
        }
        present(UINavigationController(rootViewController: cropper), animated: true)
    }

    public func presentVideoPlayerDemo() {
        let vc = UIViewController()
        vc.title = "原生视频播放器演示"
        vc.view.backgroundColor = ShellColor.bgCanvas.uiColor
        let playerView = ShellVideoPlayerView()
        playerView.translatesAutoresizingMaskIntoConstraints = false
        playerView.setRate(1.5)
        vc.view.addSubview(playerView)
        let info = ShellLabel(style: .caption, color: .textSecondary)
        info.text = "ShellVideoPlayerView 已就绪（静音=\(playerView.isMuted)，倍速=\(playerView.playbackRate)x）"
        info.textAlignment = .center
        info.translatesAutoresizingMaskIntoConstraints = false
        vc.view.addSubview(info)
        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.topAnchor, constant: ShellMetrics.lg),
            playerView.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor, constant: ShellMetrics.lg),
            playerView.trailingAnchor.constraint(equalTo: vc.view.trailingAnchor, constant: -ShellMetrics.lg),
            playerView.heightAnchor.constraint(equalToConstant: 220),
            info.topAnchor.constraint(equalTo: playerView.bottomAnchor, constant: ShellMetrics.md),
            info.centerXAnchor.constraint(equalTo: vc.view.centerXAnchor)
        ])
        navigationController?.pushViewController(vc, animated: true)
    }

    // MARK: - Helper

    private func makeCard(title: String, statusLabel: ShellLabel, initial: String) -> ShellCard {
        let card = ShellCard(spacing: ShellMetrics.sm)
        let header = ShellLabel(style: .title2, color: .textPrimary)
        header.text = title
        header.numberOfLines = 0
        statusLabel.numberOfLines = 0
        statusLabel.text = initial
        card.contentStack.add([header, statusLabel])
        return card
    }
}


/// 双列瀑布流演示页（演示 ShellWaterfallLayout）
@MainActor
public final class ShowcaseWaterfallDemoViewController: UIViewController, UICollectionViewDataSource, ShellWaterfallLayoutDelegate {
    private let heights: [CGFloat] = [140, 210, 175, 130, 230, 160, 190, 145, 220, 155, 185, 170]
    private let palette: [UIColor] = [.systemIndigo, .systemTeal, .systemOrange, .systemPink, .systemPurple, .systemBlue]
    public let layout = ShellWaterfallLayout()
    public private(set) var collectionView: UICollectionView!

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "双列瀑布流演示"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        layout.delegate = self
        layout.columnCount = 2

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.dataSource = self
        collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "WFCell")
        view.addSubview(collectionView)
        collectionView.shell.pinEdges(to: view.safeAreaLayoutGuide)
    }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        heights.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "WFCell", for: indexPath)
        cell.contentView.backgroundColor = palette[indexPath.item % palette.count].withAlphaComponent(0.85)
        cell.contentView.layer.cornerRadius = ShellMetrics.radiusMd
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        let label = ShellLabel(style: .body, color: .textOnBrand)
        label.text = "卡片 #\(indexPath.item + 1)\n高度 \(Int(heights[indexPath.item]))pt"
        label.numberOfLines = 0
        label.textAlignment = .center
        cell.contentView.addSubview(label)
        label.shell.centerInSuperview()
        return cell
    }

    public func waterfallLayout(_ layout: ShellWaterfallLayout, heightForItemAt indexPath: IndexPath, columnWidth: CGFloat) -> CGFloat {
        heights[indexPath.item]
    }
}

/// 分段多页联动演示页（演示 ShellSegmentedPagerView）
@MainActor
public final class ShowcaseSegmentedDemoViewController: UIViewController {
    public let pagerView = ShellSegmentedPagerView()

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "分段多页联动演示"
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        view.addSubview(pagerView)
        pagerView.shell.pinEdges(to: view.safeAreaLayoutGuide)

        let titles = ["推荐", "热门", "关注"]
        let colors: [UIColor] = [.systemIndigo, .systemTeal, .systemOrange]
        let pages = titles.enumerated().map { idx, name -> UIView in
            let page = UIView()
            page.backgroundColor = colors[idx].withAlphaComponent(0.12)
            let label = ShellLabel(style: .title1, color: .textPrimary)
            label.text = "「\(name)」频道内容页"
            page.addSubview(label)
            label.shell.centerInSuperview()
            return page
        }
        pagerView.configure(titles: titles, pages: pages)
    }
}
