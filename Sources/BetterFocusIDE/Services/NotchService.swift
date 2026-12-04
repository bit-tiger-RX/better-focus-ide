// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 BetterFocusIDE

import AppKit
import SwiftUI
import Combine

/// 灵动岛中央编排服务（单例、`ObservableObject`）。
///
/// 汇聚四类卡片控制器（提问 / 权限 / 通知 / 历史）、socket 事件路由、悬停状态机、
/// 键盘应答、窗口呈现与设置实时生效。视图通过订阅其 `@Published` 属性驱动刷新。
final class NotchService: ObservableObject {
    static let shared = NotchService()
    
    // MARK: - 对外发布状态
    @Published private(set) var geometry: NotchGeometry
    @Published private(set) var expanded = false
    @Published private(set) var surfaceSize: CGSize
    @Published private(set) var surfaceShift: CGFloat = 0

    // MARK: - 阶段 2：卡片
    let questionController = QuestionController()
    let permissionController = PermissionController()
    // MARK: - 阶段 3：通知
    let noticeController = NoticeController()
    // MARK: - 阶段 4：历史
    let historyController = HistoryController()
    // MARK: - 阶段 5：任务进度（各宿主 todowrite）
    let todoController = TodoController()
    /// 当前活动卡片（提问优先）。
    @Published private(set) var activeCard: ActiveCard = .none
    /// 所有控制器的待处理总数（驱动收起态圆点）。
    @Published private(set) var pendingTotal: Int = 0
    /// 收起态待处理圆点的提供方主题色。
    @Published private(set) var pendingTint: (r: Double, g: Double, b: Double) = NotchLayout.accentColor
    /// 铃铛摆动动画应开始的时刻（通知到达时）。
    @Published var bellSwingStart: Date?
    /// 呼吸灯覆盖层的主题色（nil 时不显示，非 nil 时按提供方主题色呼吸）。
    @Published private(set) var breathingTint: Color?
    /// 是否有未处理的通知卡片（自动收起后为 true，用于驱动呼吸灯提醒）。
    @Published private(set) var hasUnprocessedNotice: Bool = false
    /// 未处理通知的提供方主题色（用于呼吸灯颜色）。
    @Published private(set) var unprocessedNoticeTint: Color?
    /// 上一次的呼吸灯亮/灭状态，仅用于「状态翻转时才打日志」。
    private var lastGlowLit: Bool?
    /// 正在撤下的卡片（收起动画期间可见，随后清空）。
    @Published private(set) var closingCard: ActiveCard?
    /// 收起弹簧已经落在气泡上，但 SwiftUI 还显示着卡片。这段时间画布把内容藏住，
    /// 视图换成收起布局后由 `collapsedContentDidLayout()` 再亮起来。
    private var pendingCollapsedReveal = false

    enum ActiveCard {
        case none, question, permission, notice, history, todo, update
    }

    /// 正式版更新卡片的状态。调度器只负责检查，展开与让位由这里决定。
    let updateController = UpdateController()
    /// 正在进行的下载和暂存。取消时把它和 URLSession 任务一起停掉。
    private var updateTask: Task<Void, Never>?
    
    // MARK: - 私有依赖
    private var windowHost: NotchWindowHost?
    private var cancellables = Set<AnyCancellable>()
    private var screenObserver: NSObjectProtocol?
    private let socketServer = AgentEventSocketServer.shared

    // MARK: - 键盘 / 钉住状态
    /// 岛上次展开的时刻——驱动防误触窗口。
    private var expandedAt = Date.distantPast
    /// 卡片正在淡出时为 true；按键被忽略，应答不会中途被改。
    private var isClosing = false
    /// 钉住的卡片保持展开而非自动收起（"固定 ⇄ 按需"）。
    /// 全部卡片共用这一份，并与设置里的「卡片固定展示」保持一致。
    /// 初值必须读设置：否则启动后、第一张卡片上屏前，图钉图标会和设置短暂不同步。
    @Published private(set) var pinned = Settings.shared.pinByDefault
    /// 上次看到的固定开关。用来分辨这次设置变更是不是这个开关自己变了。
    private var lastPinByDefault = Settings.shared.pinByDefault
    private var keyMonitor: Any?
    /// 由 AppDelegate 接线，使 ⌘, 打开设置窗口。
    var onOpenSettings: (() -> Void)?
    /// 气泡右键菜单。与菜单栏图标共用 AppDelegate 的那一份菜单。
    var makeContextMenu: (() -> NSMenu)?

    /// 卡片出现后的防误触窗口（秒），对齐 Python `CARD_CLICK_GUARD`。手正搭在
    /// "允许"将落下的位置时无法误批。实时取自 Settings（click_guard）；0 关闭守卫。
    static var cardClickGuard: TimeInterval { Settings.shared.clickGuard }
    
    /// 防误触守卫是否处于激活期（卡片刚出现）。
    var isClickGuarded: Bool {
        Date().timeIntervalSince(expandedAt) < Self.cardClickGuard
    }
    
    // MARK: - 悬停状态机（Python HOVER_EXPAND_DELAY / HOVER_COLLAPSE_DELAY）
    
    /// 悬停多久后展开岛（秒，实时取自 Settings）。
    static var hoverExpandDelay: TimeInterval { Settings.shared.hoverExpandDelay }
    /// 鼠标移出后多久自动收起（秒，实时取自 Settings）。
    static var hoverCollapseDelay: TimeInterval { Settings.shared.hoverCollapseDelay }
    /// 固定模式下手动收起后的让位时长（秒，实时取自 Settings）。
    static var manualCollapseHold: TimeInterval { Settings.shared.manualCollapseHold }
    /// 历史面板自动关闭时长（秒，实时取自 Settings）。
    static var historyDuration: TimeInterval { Settings.shared.historyDuration }
    
    private var hovering = false
    private var hoverSince: Date?
    private var hoverExpanded = false
    /// 按需模式：鼠标移出后安排的收起时刻。
    private var collapseAt: Date?
    /// 瞬态内容（通知/历史）的自动收起截止时间。
    private var autoCollapseAt: Date?
    /// 悬停暂停自动收起时保存的截止时间。
    private var autoCollapseHeld: Date?
    /// 固定模式：手动收起的让位期（在此之前不再自动展开）。
    private var manualCollapseUntil: Date?
    /// 手动收起时鼠标是否还停在岛上：为真时必须先移出再移入，悬停才允许重开。
    /// 否则「点气泡收起 → 鼠标没动 → 延迟一到又自己弹开」。
    private var manualCollapseNeedsMouseExit = false
    private var hoverTimer: Timer?
    /// 周期性陈旧卡片清扫（Python CARD_SWEEP_INTERVAL / CARD_SWEEP_GRACE）。
    private var sweepTimer: Timer?
    private var lastSweepInterval = 0

    private init() {
        // 钉在刘海屏，而非当前有焦点的那块屏。
        let screen = Self.preferredScreen() ?? NSScreen.screens.first!
        let safeAreaTop = screen.safeAreaInsets.top
        let cameraWidth = Self.detectCameraWidth(screen: screen)
        
        let initialGeometry = NotchGeometry(
            screen: screen.frame,
            safeAreaTop: safeAreaTop,
            cameraWidth: cameraWidth
        )
        
        self.geometry = initialGeometry
        
        // 以收起尺寸启动
        self.surfaceSize = initialGeometry.restingSize(showsContent: false)

        // 观察屏幕变化
        observeScreenChanges()

        // 接线各控制器
        setupControllers()

        // 实时配置：任一设置变更都重排岛，使改动即时生效（Python settings.on_change），
        // 并按配置的周期让陈旧卡片清扫持续运行。
        Settings.shared.changes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.handleSettingsChanged() }
            .store(in: &cancellables)
        startSweepTimer()
        restartTodoIdleTimer()
    }
    
    // MARK: - 公开方法

    /// 首次显示岛：惰性创建窗口宿主后无动画呈现。
    func show() {
        if windowHost == nil {
            createWindowHost()
        }
        windowHost?.present(
            size: surfaceSize,
            geometry: geometry,
            animated: false,
            showsContent: expanded
        )
    }
    
    /// 带动画隐藏岛。
    func hide() {
        windowHost?.hide(animated: true)
    }
    
    /// 点击表面：已展开则收起；提问/权限优先展开；未读通知先于进度卡；
    /// 进行中的进度卡收起后仍占着 `activeCard`，点气泡展开它；否则回顾历史。
    func toggle() {
        if expanded {
            collapse()
        } else if activeCard == .question || activeCard == .permission {
            // 提问与权限仍在等用户，优先于未读通知。
            expand()
        } else if hasUnprocessedNotice, let restored = noticeController.restoreLastDismissed() {
            // 有自动收起的未读通知：恢复展示（而非打开历史或进度卡）。
            hasUnprocessedNotice = false
            unprocessedNoticeTint = nil
            updateBreathingTint()
            noticeController.show(restored)
        } else if noticeController.hasQueuedNotices {
            // 有未读通知排队：弹出下一条，而非打开历史。
            hasUnprocessedNotice = false
            unprocessedNoticeTint = nil
            updateBreathingTint()
            noticeController.promoteNextFromQueue()
            if noticeController.hasActiveNotice {
                activeCard = .notice
                showNoticeBanner()
            }
        } else if activeCard != .none {
            // 进行中的进度卡收起后仍是当前卡：点气泡展开它。
            expand()
        } else {
            // 空闲岛：点击回顾最近通知。
            showHistory()
        }
    }
    
    /// 展开到当前卡片的目标尺寸。`gentle` = 悬停重展开，用更弱回弹避免明显超调。
    func expand(gentle: Bool = false) {
        guard !expanded else { return }
        expanded = true
        expandedAt = Date()
        isClosing = false
        closingCard = nil
        let newSize = targetSizeForCurrentCard()
        animateTo(size: newSize, gentle: gentle)
        syncKeyFocus()
    }
    
    /// 收起岛。
    ///
    /// 一律记录让位期，避免自动展开立刻重开。历史与通知是瞬态的，收起即消失；
    /// 提问与权限持续存在（卡片仍在等用户）。进行中的进度同样留下，气泡下沿继续画线；
    /// 全部完成的进度是收尾态，收起即清空。
    func collapse() {
        guard expanded else { return }
        if activeCard != .none { closingCard = activeCard }
        expanded = false
        isClosing = true
        // 手动收起后一律记录让位期。原先只有固定模式记录，导致按需模式下
        // 「用户点气泡收起 → 鼠标还在岛上 → tickHoverTimer 立刻重新展开」，
        // 表现为卡片反复闪烁、根本收不起来。
        manualCollapseUntil = Date().addingTimeInterval(Self.manualCollapseHold)
        manualCollapseNeedsMouseExit = hovering
        cancelAutoCollapse()
        collapseAt = nil
        // 历史与通知是瞬态的：收起即消失。提问与权限持续（卡片仍等用户）。
        // 进行中的进度也留下：点气泡能再展开，下一次 todo 事件仍由 presentTodoCard 上屏。
        if activeCard == .history {
            activeCard = .none
        } else if activeCard == .todo {
            if Self.clearsTodoOnCollapse(hasTodo: todoController.hasTodo,
                                         isFinished: todoController.progress.isFinished) {
                todoController.reset()
                activeCard = .none
            }
        } else if activeCard == .notice {
            // 手动收起通知前，先保存通知数据供气泡点击恢复
            let savedTint = noticeController.notice.flatMap {
                AgentProvider(rawValue: $0.provider)?.tint
            }
            let saved = noticeController.saveForRestore()
            noticeController.dismiss()
            // 如果队列中有下一条通知，promoteNext 已在 onDismiss→handleCardDismissal 中触发，
            // 此时 hasActiveNotice 为 true，不应收起——让 showNoticeBanner 接管。
            if noticeController.hasActiveNotice {
                closingCard = nil
                return
            }
            // 保存成功且队列空：标记未处理以驱动呼吸灯
            if saved {
                hasUnprocessedNotice = true
                unprocessedNoticeTint = savedTint
                updateBreathingTint()
            }
            activeCard = .none
        }
        // 进行中的进度线要露在刘海下方。气泡与刘海齐高，不加高的话线贴在底边，
        // 整段被摄像头壳体挡住。
        let newSize = Self.collapsedSize(
            base: geometry.restingSize(showsContent: false),
            inProgress: todoController.hasTodo && !todoController.progress.isFinished)
        animateTo(size: newSize)
        syncKeyFocus()
        updatePendingTotal()
        // 淡出落定后清掉 closing 标志，使下次按键恢复。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, !self.expanded else { return }
            self.isClosing = false
        }
    }

    /// 面板只在有卡片上屏时才接管键盘焦点，这样点击能使其成为 key、快捷键随之生效——
    /// 而绝不主动从用户的编辑器/终端抢走焦点。
    private func syncKeyFocus() {
        let cardShowing = expanded && (activeCard == .question || activeCard == .permission)
        windowHost?.panel.acceptsKeyFocus = cardShowing
        if !cardShowing, let panel = windowHost?.panel, panel.reallyIsKeyWindow() {
            panel.resignKey()
        }
    }

    // MARK: - Socket

    func startSocket() -> AgentEventSocketServer.StartOutcome {
        socketServer.onMessage = { [weak self] message in
            self?.routeSocketMessage(message)
        }
        return socketServer.start()
    }

    func stopSocket() {
        socketServer.stop()
    }
    
    // MARK: - Private Methods
    
    private func createWindowHost() {
        let contentView = AnyView(NotchView(service: self))
        windowHost = NotchWindowHost(
            content: contentView,
            geometry: geometry,
            size: surfaceSize
        )
        windowHost?.setMouseCallbacks(
            enter: { [weak self] in self?.mouseEntered() },
            exit: { [weak self] in self?.mouseExited() },
            move: { [weak self] point in self?.mouseMoved(point) },
            rightClick: { [weak self] point in self?.showContextMenu(at: point) }
        )
        // 应用当前呼吸辉光状态（辉光层挂在 AppKit 画布上，需在窗口创建后刷新）。
        updateBreathingTint()
        startHoverTimer()
    }
    
    private func animateTo(size: CGSize, gentle: Bool = false) {
        // 收起时先别把 SwiftUI 收成气泡尺寸。玻璃还是整张卡片，内容先缩进气泡
        // 会在卡片中间闪出一块，气泡越大越明显，调到最小就看不见。
        let toBubble = !expanded && (size.width < surfaceSize.width - 0.5 || size.height < surfaceSize.height - 0.5)
        if !toBubble {
            pendingCollapsedReveal = false
            windowHost?.releaseHostHidden()
            surfaceSize = size
        }
        Log.debug("NotchService.animateTo: surfaceSize=\(size), expanded=\(expanded), activeCard=\(activeCard)", topic: "layout")
        windowHost?.present(
            size: size,
            geometry: geometry,
            animated: true,
            showsContent: expanded,
            gentle: gentle,
            preserveContentFrame: toBubble,
            onSettled: toBubble ? { [weak self] in
                guard let self, !self.expanded else { return }
                // 先挂上标记再改尺寸：视图这次刷新会走到收起布局，
                // 刷新完才把藏住的内容亮起来。亮得早，卡片顶栏会在气泡里闪一帧。
                self.pendingCollapsedReveal = true
                self.surfaceSize = size
                self.closingCard = nil
                self.isClosing = false
            } : nil
        )
    }

    /// 收起布局已经画进 SwiftUI。再等一轮，让宿主视图把新内容提交到图层上，然后才亮。
    /// 同一轮就亮的话，图层里可能还是卡片顶栏。
    func collapsedContentDidLayout() {
        guard pendingCollapsedReveal, !expanded else { return }
        pendingCollapsedReveal = false
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.expanded else { return }
            self.windowHost?.revealHostContent()
            Log.debug("collapsed content revealed", topic: "layout")
        }
    }
    
    private func observeScreenChanges() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateGeometry()
        }
    }
    
    private func updateGeometry() {
        guard let screen = Self.preferredScreen() else { return }
        let safeAreaTop = screen.safeAreaInsets.top
        let cameraWidth = Self.detectCameraWidth(screen: screen)
        
        geometry = NotchGeometry(
            screen: screen.frame,
            safeAreaTop: safeAreaTop,
            cameraWidth: cameraWidth
        )
        
        if !expanded {
            surfaceSize = geometry.restingSize(showsContent: true)  // 收起态使用 bubbleWidth/bubbleHeight
        }
        
        windowHost?.present(
            size: surfaceSize,
            geometry: geometry,
            animated: false,
            showsContent: expanded
        )
    }
    
    /// The display to pin the island to. Prefers the built-in notch screen
    /// (`safeAreaInsets.top > 0`); falls back to the main screen only when no
    /// notch display exists. Resolved from the full screen list rather than
    /// `NSScreen.main`, so the island stays put instead of hopping to whichever
    /// display currently has keyboard focus.
    private static func preferredScreen() -> NSScreen? {
        if let notch = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) {
            return notch
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private static func detectCameraWidth(screen: NSScreen) -> CGFloat {
        // 真实刘海宽与卡片宽度同源（NotchLayout.physicalNotchWidth），避免两处逻辑漂移。
        if let width = NotchLayout.physicalNotchWidth(of: screen) { return width }
        // 兜底：刘海屏但辅助区不可用时估 180；无刘海屏用模拟宽 150。
        return screen.safeAreaInsets.top > 0 ? 180 : 150
    }

    // MARK: - Controller wiring

    private func setupControllers() {
        questionController.onPresent = { [weak self] in
            self?.showCard(.question)
            if let prompt = self?.questionController.prompt {
                self?.historyController.remember(
                    HistoryController.question(prompt: prompt, state: "待回答"))
            }
        }
        questionController.onDismiss = { [weak self] in
            self?.handleCardDismissal()
        }
        questionController.onPageChange = { [weak self] in
            self?.relayoutActiveCard()
        }
        permissionController.onPresent = { [weak self] in
            self?.showCard(.permission)
            if let req = self?.permissionController.request {
                self?.historyController.remember(
                    HistoryController.permission(request: req, state: "待审批"))
            }
        }
        permissionController.onDismiss = { [weak self] in
            self?.handleCardDismissal()
        }
        noticeController.onPresent = { [weak self] in
            self?.showNoticeBanner()
        }
        noticeController.onRemember = { [weak self] notice in
            self?.historyController.remember(
                HistoryController.turn(notice: notice, state: "回复完成"))
        }
        noticeController.onDismiss = { [weak self] in
            self?.handleCardDismissal()
        }
        noticeController.onQueueChanged = { [weak self] in
            self?.updatePendingTotal()
        }
        // 收起后待点开的那条被同一会话的更新顶掉：灯灭，避免还提示一条已经作废的通知。
        noticeController.onSupersededResting = { [weak self] in
            guard let self else { return }
            self.hasUnprocessedNotice = false
            self.unprocessedNoticeTint = nil
            self.updateBreathingTint()
        }
        // Suppress the notice banner while an interactive card awaits the user.
        noticeController.hasPendingCard = { [weak self] in
            guard let self else { return false }
            return self.questionController.hasActiveCard
                || self.permissionController.hasActiveCard
        }
        // A pinned banner holds open instead of retracting on its own.
        noticeController.isPinned = { [weak self] in self?.pinned ?? false }
    }

    // MARK: - Phase 4: Install / history

    /// 只安装勾选的宿主。汇总给菜单弹窗。
    @discardableResult
    func installHooks(_ ids: [String]) -> String {
        HookInstallCatalog.install(ids)
    }

    func uninstallAll() {
        QoderHookInstaller.uninstall()
        OpenCodePluginInstaller.uninstall()
        CursorHookInstaller.uninstall()
        WorkBuddyHookInstaller.uninstall()
        ClaudeCodeHookInstaller.uninstall()
        CodexHookInstaller.uninstall()
        TraeHookInstaller.uninstall(.cn)
        TraeHookInstaller.uninstall(.international)
        KimiHookInstaller.uninstall()
        QoderCnHookInstaller.uninstall()
        CopilotHookInstaller.uninstall()
        AcpBridgeInstaller.uninstall()
    }

    /// 启动时校验**已装**的集成，内容与本构建不一致就重写回去。
    ///
    /// 为什么需要：这些脚本/插件一旦内容不合法，宿主会整份拒绝加载，
    /// 而应用侧只看到「已安装」——OpenCode 插件里残留一行半截表达式，
    /// 就会让提问、权限、完成通知同时静默消失，排查成本极高。
    /// `install()` 本身是幂等的（内容相同不写），所以这里只负责触发；
    /// 只对已存在的文件动手，不给没装宿主的人凭空建配置。
    func repairInstalledIntegrations() {
        var repaired: [String] = []
        func repair(_ label: String, _ installed: Bool, _ work: () throws -> Void) {
            guard installed else { return }
            do {
                try work()
                repaired.append(label)
            } catch {
                Log.error("\(label) 自愈失败：\(error.localizedDescription)", topic: "install")
            }
        }
        repair("OpenCode Plugin", OpenCodePluginInstaller.isInstalled,
               OpenCodePluginInstaller.install)
        repair("Qoder Hook", QoderHookInstaller.isInstalled,
               QoderHookInstaller.install)
        repair("Cursor Hook", CursorHookInstaller.isInstalled,
               CursorHookInstaller.install)
        repair("WorkBuddy Hook", WorkBuddyHookInstaller.isInstalled,
               WorkBuddyHookInstaller.install)
        // Qoder CN 只在装了才碰：它的配置里若残留指向英文版脚本的注册，
        // 通知会丢掉 BETTERFOCUS_VARIANT=cn，国内版被记成国际版。
        if QoderCnHookInstaller.isPresent {
            repair("Qoder CN Hook", QoderCnHookInstaller.isInstalled,
                   QoderCnHookInstaller.install)
        }
        // 升级后的脚本多了「让位」分支：老副本读到 answer_index = -4 会当成未知
        // 下标，等于把工具晾在那儿。GUI 宿主（Trae）拿到的正是这条信号，
        // 所以凡是装过的都要跟着本构建刷新，不能只挑几个。
        repair("Claude Code Hook", ClaudeCodeHookInstaller.isInstalled,
               ClaudeCodeHookInstaller.install)
        for flavor in [TraeHookInstaller.Flavor.international, .cn] {
            guard flavor.isPresent else { continue }
            repair("Trae Hook (\(flavor.dir))",
                   TraeHookInstaller.isInstalled(flavor)) {
                try TraeHookInstaller.install(flavor)
            }
        }
        if KimiHookInstaller.isPresent {
            repair("Kimi Hook", KimiHookInstaller.isInstalled, KimiHookInstaller.install)
        }
        if CodexHookInstaller.isPresent {
            repair("ChatGPT Hook", CodexHookInstaller.isInstalled, CodexHookInstaller.install)
        }
        if CopilotHookInstaller.isPresent {
            repair("Copilot Hook", CopilotHookInstaller.isInstalled, CopilotHookInstaller.install)
        }
        // IDE 更新代理时会把 installed.json 里的命令盖回去。脚本还在就再套一次。
        repair("JetBrains ACP", AcpBridgeInstaller.isInstalled) { try AcpBridgeInstaller.install() }
        if !repaired.isEmpty {
            Log.info("已校验安装态集成：" + repaired.joined(separator: "、"), topic: "install")
        }
    }

    /// 显示最近通知历史面板（从空闲状态的灵动岛触发）
    ///
    /// ## 布局公式
    /// ```
    /// contentHeight = 垂直内边距×2 + 标题栏高度 + 标题栏下间距
    ///               + 行数×行高 + (行数-1)×行间距
    ///             = 12×2 + 20 + 4 + rows×40 + (rows-1)×4
    /// ```
    ///
    /// ## 前置条件
    /// - 不抢占交互式卡片（问题/权限请求优先）
    /// - 自动折叠计时器：8 秒后自动收起（Python HISTORY_DURATION）
    func showHistory() {
        // 不抢占交互式卡片
        if activeCard == .question || activeCard == .permission { return }
        // 用户点击气泡查看历史，清除未处理通知标记（呼吸灯随之关闭）
        hasUnprocessedNotice = false
        unprocessedNoticeTint = nil
        updateBreathingTint()
        activeCard = .history
        refreshPinned()
        Log.info("showHistory: pinned=\(pinned)", topic: "history")

        let rows = max(1, historyController.entries.count)

        // 内容高度计算（对齐 Python 参考实现 config.HISTORY_*）
        // - 12pt 垂直内边距 × 2（上下）
        // - 20pt 标题栏高度
        // - 4pt 标题栏与首行间距
        // - 40pt 单行高度 × 行数
        // - 4pt 行间距 × (行数-1)
        let content = 12.0 * 2 + 20.0 + 4.0
            + Double(rows) * 40.0 + Double(max(0, rows - 1)) * 4.0

        // 加上刘海安全区域高度（窗口贴屏幕顶部时需要避开摄像头）
        let height = geometry.safeContentTop + content

        if !expanded {
            expanded = true
            expandedAt = Date()
            isClosing = false
            closingCard = nil
        }

        animateTo(size: CGSize(width: NotchLayout.historyWidth, height: height))
        syncKeyFocus()

        // 8 秒后自动收起（Python HISTORY_DURATION = 8s）
        scheduleAutoCollapse(after: Self.historyDuration)
    }

    /// 卡片还摊开时，按当前内容重算窗口。翻页走这里。
    private func relayoutActiveCard() {
        guard expanded, windowHost != nil, activeCard != .none else { return }
        let size = targetSizeForCurrentCard()
        guard size != surfaceSize else { return }
        animateTo(size: size)
    }

    /// 通知横幅上屏。高度随正文行数变化，默认仍是一行。
    private func showNoticeBanner() {
        activeCard = .notice
        // 新通知上屏：清除旧的未处理标记（呼吸灯随之关闭）
        hasUnprocessedNotice = false
        unprocessedNoticeTint = nil
        refreshPinned()
        bellSwingStart = Date()  // Trigger bell swing animation.
        let bannerSize = CGSize(width: NotchLayout.expandedWidth,
                                height: noticeCardHeight())
        if !expanded {
            expanded = true
            expandedAt = Date()
            isClosing = false
            closingCard = nil
        }
        animateTo(size: bannerSize)
        syncKeyFocus()
        updatePendingTotal()
        // Auto-collapse after the configured duration (unless pinned).
        scheduleAutoCollapse(after: Settings.shared.notifyBannerDuration)
    }

    /// 交互式卡片（提问 / 权限）上屏。
    ///
    /// 这两类请求是**阻塞式**的：hook 正同步等用户回答，超时就回落到 IDE 自己的弹窗。
    /// 因此无论「固定」还是「按需」模式都必须主动展开一次——pinned 只决定展开后
    /// 是否保持（鼠标移出是否自动收起），不能把卡片吞进队列里只留一个圆点。
    /// 瞬态的通知 / 历史仍走 showNoticeBanner / showHistory 的按需逻辑。
    private func showCard(_ card: ActiveCard) {
        activeCard = card
        refreshPinned()
        // 先记日志再形变：首帧布局可能耗时数百毫秒到数秒，日志放在 animateTo
        // 之后会让「卡片已弹出」的记录晚于真实时刻，干扰问题定位。
        Log.info("showCard: \(card) 主动弹出, pinned=\(pinned)", topic: "card")

        // 新请求到达即清掉上一次手动收起的让位期，避免悬停状态机把它压住。
        manualCollapseUntil = nil
        manualCollapseNeedsMouseExit = false
        collapseAt = nil
        if !expanded {
            expanded = true
            expandedAt = Date()
            isClosing = false
            closingCard = nil
        }
        animateTo(size: targetSizeForCurrentCard())
        syncKeyFocus()
        updatePendingTotal()
        // 提示音 / 触感必须排在形变之后：`NSSound(named:)` 第一次会拉起整个
        // 音频栈，实测把「卡片上屏」整体拖后 60~600ms。宿主的提问面板早在
        // 模型吐出 tool_use 时就画好了，这几百毫秒正好决定谁先被看见。
        FeedbackService.onArrive()
    }

    /// 提问、权限、完成通知占着卡片主体时，进行中的待办不换卡，只留底边进度线。
    /// 历史是用户打开的只读面板，进度卡可以替换。
    static func todoYieldsCard(to card: ActiveCard) -> Bool {
        switch card {
        case .question, .permission, .notice: return true
        case .none, .history, .todo, .update: return false
        }
    }

    /// 更新卡片不能抢走正在处理的提问、权限、通知或进度。历史和空闲可以换掉。
    static func updateWaits(for card: ActiveCard) -> Bool {
        switch card {
        case .question, .permission, .notice, .todo: return true
        case .none, .history, .update: return false
        }
    }

    /// 收起时是否清掉待办。进行中的留下；没有待办或已经全部完成则清掉。
    static func clearsTodoOnCollapse(hasTodo: Bool, isFinished: Bool) -> Bool {
        !hasTodo || isFinished
    }

    /// 收起后的岛尺寸。进行中的待办把高度加上 `progressLineChin`，
    /// 进度线才落在刘海壳体下面。
    static func collapsedSize(base: CGSize, inProgress: Bool) -> CGSize {
        guard inProgress else { return base }
        return CGSize(width: base.width, height: base.height + NotchLayout.progressLineChin)
    }

    /// 进行中的进度线画在哪。
    ///
    /// 提问 / 权限 / 通知占着主体时贴卡片底边；收起态，以及进度卡自己在屏时，贴气泡下沿。
    /// 两处不会同时画，避免展开态顶部气泡和卡片底边各一条。
    enum ProgressLineSlot: Equatable {
        case hidden, bubble, cardEdge
    }

    static func progressLineSlot(expanded: Bool, closing: Bool,
                                 card: ActiveCard, inProgress: Bool) -> ProgressLineSlot {
        guard inProgress else { return .hidden }
        if (expanded || closing), todoYieldsCard(to: card) { return .cardEdge }
        return .bubble
    }

    /// 待办进度卡片上屏。
    ///
    /// 与 `showCard` 的差别有三处，都是刻意的：
    /// - **不受功能开关门控**：它不拦截任何请求，用户没有需要回应的东西。
    /// - **不进入 `pendingTotal`**：待处理圆点表示「等你处理」，任务进度不是。
    /// - **让位提问 / 权限 / 通知**：这三张卡在屏时不换 `activeCard`，数据照常更新，
    ///   底边进度线跟着刷。等它们撤下后由 `handleCardDismissal` 把完整进度卡接回来。
    private func presentTodoCard() {
        guard todoController.hasTodo else { return }
        if Self.todoYieldsCard(to: activeCard) { return }
        revealTodoCard()
    }

    /// 用户在进度卡上点了关闭：整表丢掉，不再等 30 分钟闲置。
    ///
    /// 和回合结束的封存不同。这里是明确不要这张卡，下一次增量回写
    /// 不该把刚关掉的列表再展开。
    func dismissTodo() {
        guard todoController.hasTodo else { return }
        Log.info("手动结束进度 session=\(todoController.sessionID)", topic: "todo")
        todoController.reset()
        finishTodoPresentation()
    }

    /// 进度数据已经清掉或封存之后，把岛上的卡片和刘海下沿收回去。
    /// 通知 / 提问 / 权限还在时只撤进度线，不把那张卡一起收掉。
    private func finishTodoPresentation() {
        if activeCard == .todo {
            handleCardDismissal()
            return
        }
        guard !expanded else { return }
        let resting = Self.collapsedSize(
            base: geometry.restingSize(showsContent: false), inProgress: false)
        if surfaceSize != resting { animateTo(size: resting) }
    }

    /// 把完整进度卡展开到前台。新的 todo 事件与「前台卡撤下后接回」共用这一段：
    /// 清掉手动收起的让位期，避免数据还在时被悬停状态机压住；全部完成则 2.5s 后收起。
    private func revealTodoCard() {
        activeCard = .todo
        refreshPinned()
        manualCollapseUntil = nil
        manualCollapseNeedsMouseExit = false
        collapseAt = nil
        if !expanded {
            expanded = true
            expandedAt = Date()
            isClosing = false
            closingCard = nil
        }
        // 高度没变时不必再推进画布，否则同一尺寸反复 animateTo 会让岛面出现细微抖动。
        let size = targetSizeForCurrentCard()
        if size != surfaceSize { animateTo(size: size) }
        syncKeyFocus()
        // 全部完成：留 2.5s 给人看清「全部完成」，再自动收起（钉住时不收）。
        if todoController.progress.isFinished {
            scheduleAutoCollapse(after: 2.5)
        } else {
            cancelAutoCollapse()
        }
    }

    /// 有正式版可提示时展开。提问、权限、通知、进度占着岛时只排队。
    func presentUpdate() {
        guard updateController.wantsCard else { return }
        if Self.updateWaits(for: activeCard) {
            Log.info("更新卡片排队，当前是 \(activeCard)", topic: "update")
            return
        }
        revealUpdateCard()
    }

    private func revealUpdateCard() {
        activeCard = .update
        manualCollapseUntil = nil
        manualCollapseNeedsMouseExit = false
        collapseAt = nil
        cancelAutoCollapse()
        if !expanded {
            expanded = true
            isClosing = false
            closingCard = nil
        }
        expandedAt = Date()
        animateTo(size: targetSizeForCurrentCard())
        syncKeyFocus()
        Log.info("展示更新 \(updateController.offer?.version.description ?? "")", topic: "update")
    }

    /// 点「更新」或回车。防误触窗口内忽略。调试包不下载。
    func confirmUpdate() {
        guard activeCard == .update, !isClickGuarded, !isClosing else { return }
        guard updateController.phase == .asking, updateController.canInstall,
              let offer = updateController.offer else { return }
        updateController.beginDownload()
        updateTask = Task { [weak self] in
            guard let self else { return }
            do {
                let controller = self.updateController
                let stage = try await UpdateInstaller.shared.stage(offer: offer) { received, expected in
                    DispatchQueue.main.async {
                        controller.noteProgress(received: received, expected: expected)
                    }
                }
                await MainActor.run {
                    self.finishStaging(stage)
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard self.updateController.phase == .downloading else { return }
                    self.updateController.cancelFinished()
                }
            } catch let error as UpdateInstallError {
                await MainActor.run {
                    self.updateController.fail(error.subtitle)
                    if self.activeCard != .update, self.updateController.wantsCard {
                        self.presentUpdate()
                    }
                }
            } catch {
                await MainActor.run {
                    self.updateController.fail(UpdateInstallError.download.subtitle)
                }
            }
        }
    }

    private func finishStaging(_ stage: UpdateStage) {
        guard updateController.phase == .downloading else { return }
        updateController.beginInstalling()
        do {
            try UpdateInstaller.shared.spawnReplacer(stage: stage)
            NSApp.terminate(nil)
        } catch {
            updateController.fail(UpdateInstallError.prepare.subtitle)
        }
    }

    /// 点「稍后」或 Esc。记住这一版，启动和定时检查不再为它展开。
    func deferUpdate() {
        guard activeCard == .update, !isClickGuarded, !isClosing else { return }
        guard updateController.phase == .asking else { return }
        if let version = updateController.skip() {
            UpdateStateStore.shared.skip(version)
            Log.info("因稍后跳过 \(version.description)", topic: "update")
        }
        handleCardDismissal()
    }

    /// 下载过程中取消。已经开始替换后不再取消。
    func cancelUpdateDownload() {
        guard updateController.phase == .downloading else { return }
        UpdateInstaller.shared.cancel()
        updateTask?.cancel()
    }

    private func handleCardDismissal() {
        // Check if any controller still has an active card
        if questionController.hasActiveCard {
            activeCard = .question
            animateTo(size: targetSizeForCurrentCard())
        } else if permissionController.hasActiveCard {
            activeCard = .permission
            animateTo(size: targetSizeForCurrentCard())
        } else if noticeController.hasActiveNotice {
            // 提问 / 权限占着岛时，这条通知还留在当前槽里，没有推进队列。
            // 只把 activeCard 改回通知的话，窗口会停在上一张大卡片的尺寸上。
            showNoticeBanner()
        } else if todoController.hasTodo {
            // 提问 / 权限 / 通知撤下后，把仍在的任务进度接回来（不必等下一次 todo 事件）。
            // 进行中的展开后保持；全部完成走 2.5s 收尾。
            // 收起过程中（例如手动收起通知时 dismiss 会进到这里）不要把岛重新弹开。
            if !isClosing {
                revealTodoCard()
            }
        } else if noticeController.count > 0 {
            // 通知队列有待展示项（之前因交互卡片在屏而被排队）：弹出下一条。
            hasUnprocessedNotice = false
            unprocessedNoticeTint = nil
            updateBreathingTint()
            noticeController.promoteNextFromQueue()
            if noticeController.hasActiveNotice {
                activeCard = .notice
                showNoticeBanner()
            } else {
                // 队列实际已空（不应到达）：收起。
                closingCard = activeCard
                activeCard = .none
                if expanded {
                    expanded = false
                    isClosing = true
                    cancelAutoCollapse()
                    collapseAt = nil
                    let newSize = geometry.restingSize(showsContent: false)
                    animateTo(size: newSize)
                }
            }
        } else if updateController.wantsCard, !isClosing {
            revealUpdateCard()
        } else if isClosing {
            // collapse() 已经在收。这里再 animateTo 会在几十毫秒内把弹簧重启一次，
            // 并把 closingCard 提前清掉，卡片布局缩进气泡里闪一下。
            activeCard = .none
        } else {
            // No more content: play withdrawal animation then collapse.
            closingCard = activeCard
            activeCard = .none
            if expanded {
                expanded = false
                isClosing = true
                cancelAutoCollapse()
                collapseAt = nil
                let newSize = geometry.restingSize(showsContent: false)
                animateTo(size: newSize)
                syncKeyFocus()
                // closingCard 留到弹簧落定。0.45s 提前清掉的话，玻璃还没收完，
                // 视图就换成气泡布局，大气泡会在卡片中间闪出一块。
            } else {
                closingCard = nil
                // 收起态上的进度下沿加高要收回去，否则待办清空后岛还比刘海高一截。
                let resting = Self.collapsedSize(
                    base: geometry.restingSize(showsContent: false), inProgress: false)
                if surfaceSize != resting { animateTo(size: resting) }
            }
        }
        syncKeyFocus()
        updatePendingTotal()
    }
    
    // MARK: - Card size computation
    
    /// 计算当前活动卡片的目标尺寸（对齐 Python 实现）
    ///
    /// 根据卡片类型返回对应的宽高：
    /// - 问题卡片：固定宽度 + 动态高度（基于文本行数）
    /// - 权限卡片：固定宽度 + 动态高度（基于文本行数）
    /// - 通知横幅：固定宽高
    /// - 历史面板：固定宽度 + 动态高度（基于条目数）
    /// - 无卡片：返回最小尺寸（空闲状态）
    private func targetSizeForCurrentCard() -> CGSize {
        switch activeCard {
        case .question:
            return CGSize(width: NotchLayout.questionCardWidth,
                          height: questionCardHeight())
        case .permission:
            return CGSize(width: NotchLayout.questionCardWidth,
                          height: permissionCardHeight())
        case .notice:
            return CGSize(width: NotchLayout.expandedWidth,
                          height: noticeCardHeight())
        case .history:
            // 历史面板高度计算（与 showHistory() 保持一致）
            let rows = max(1, historyController.entries.count)
            let content = 12.0 * 2 + 20.0 + 4.0
                + Double(rows) * 40.0 + Double(max(0, rows - 1)) * 4.0
            let height = geometry.safeContentTop + content
            return CGSize(width: NotchLayout.historyWidth, height: height)
        case .todo:
            // 高度随「有没有下一步」在 96 / 120 之间切换；全部完成时回到无下一步形态。
            let progress = todoController.progress
            let showsNext = progress.next != nil && !progress.isFinished
            return CGSize(width: NotchLayout.questionCardWidth,
                          height: geometry.safeContentTop
                            + TodoCardLayout.contentHeight(showsNext: showsNext))
        case .update:
            return CGSize(width: NotchLayout.questionCardWidth,
                          height: geometry.safeContentTop + 220)
        case .none:
            // 空闲状态：不应展开，返回最小尺寸
            return CGSize(width: NotchLayout.expandedWidth,
                          height: NotchLayout.expandedHeight)
        }
    }
    
    /// 提问卡片的目标高度（含刘海安全区）。
    ///
    /// 内容高度由 `QuestionCardLayout` 这个纯函数算出（与视图结构逐段对齐、可单测），
    /// 这里只负责注入运行时的度量值并补上 `safeContentTop`。
    private func questionCardHeight() -> CGFloat {
        let q = questionController.prompt
        let metrics = QuestionCardLayout.Metrics(
            cardWidth: NotchLayout.questionCardWidth,
            cardInset: NotchLayout.cardInset,
            badgeSize: IDEIconProvider.badgeSize,
            bodyFont: NotchLayout.questionBodyFont,
            optionFont: NotchLayout.optionFont,
            descFont: NotchLayout.descFont,
            optionRowMin: NotchLayout.questionOptionRowMin,
            sendHeight: NotchLayout.questionSendHeight,
            minHeight: CGFloat(Settings.shared.cardMinHeight))
        let hasProject = !(q?.host?.cwd ?? "").isEmpty
        return QuestionCardLayout.contentHeight(question: q?.question,
                                                hasProject: hasProject,
                                                metrics: metrics,
                                                detail: .question(expanded: true))
            + geometry.safeContentTop
    }

    /// 通知横幅高度。正文直接铺开，按行数向下加高，最多 12 行。
    private func noticeCardHeight() -> CGFloat {
        let base = NotchLayout.expandedHeight
        guard let body = noticeController.notice?.body, !body.isEmpty else { return base }
        let width = max(40, NotchLayout.expandedWidth - NotchLayout.cardInset * 2 - 36 - 10)
        let full = QuestionCardLayout.textHeight(body, width: width, font: 12)
        let measured = DetailText.measure(fullHeight: full, font: 12,
                                          collapsedLines: 1, expanded: true)
        let extraLines = CGFloat(max(0, measured.shownLines - 1))
        return base + extraLines * 12 * 1.3
    }
    
    /// Permission card height (mirrors Python PermissionCard.total_height).
    private func permissionCardHeight() -> CGFloat {
        let p = permissionController.request
        let textWidth = NotchLayout.questionCardWidth - NotchLayout.cardInset * 2
        // Outer .padding(.vertical, 10) = 20; header badge tightly fits 18pt.
        var height: CGFloat = 20 + 18

        // Prompt line: "Agent(xxx) 请求执行「title」，是否允许？" — single 11pt text,
        // wrapped with fixedSize so it can take multiple lines.
        let agent = p?.agent.isEmpty ?? true ? "" : "（\(p!.agent)）"
        let promptText = "Agent\(agent) 请求执行「\(p?.toolName ?? "Permission")」，是否允许？"
        let promptLines = ceil(bodyHeight(promptText, width: textWidth, font: 11) / (11 * 1.3))
        // VStack(spacing: 8) between header and body text.
        height += 8 + promptLines * 11 * 1.3

        let detail = p?.detail ?? ""
        if !detail.isEmpty {
            // 详情块：等宽 10pt，左右各 8pt 内边距，上下各 8pt。直接铺开，最多 12 行。
            let full = QuestionCardLayout.textHeight(detail, width: textWidth - 16, font: 10)
            let measured = DetailText.measure(fullHeight: full, font: 10,
                                              collapsedLines: 4, expanded: true)
            height += 8 + 16 + measured.textHeight + 16
        }

        // VStack(spacing: 8) before buttons, button height 28 (permissionButtonHeight=32 → use actual 28).
        height += 8 + 28

        // Floor the content height at card_min_height (0 = fit content exactly).
        height = max(height, CGFloat(Settings.shared.cardMinHeight))
        return height + geometry.safeContentTop
    }
    
    /// 近似文本高度：给定宽度与字号（单行高 = fontSize × 1.3）。
    private func bodyHeight(_ text: String, width: CGFloat, font: CGFloat) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return font * 1.3 }
        let lineHeight = font * 1.3
        // 中英混排的粗略字符宽估计。
        let avgCharWidth = font * 0.6
        let charsPerLine = max(1, Int(width / avgCharWidth))
        let lines = max(1, CGFloat(text.count) / CGFloat(charsPerLine))
        return ceil(lines) * lineHeight
    }
    
    // MARK: - 待处理总数
    
    /// 重算待处理总数（驱动收起态圆点外观），并按最高优先级提供方取色。
    private func updatePendingTotal() {
        let total = questionController.count + permissionController.count + noticeController.count
        pendingTotal = total
        // 主题色取优先级最高的待处理项：提问 > 权限 > 通知。
        if questionController.count > 0 {
            pendingTint = questionController.pendingTint ?? NotchLayout.accentColor
        } else if permissionController.count > 0 {
            pendingTint = permissionController.pendingTint ?? NotchLayout.accentColor
        } else if noticeController.count > 0 {
            pendingTint = noticeController.pendingTint ?? NotchLayout.accentColor
        } else {
            pendingTint = NotchLayout.accentColor
        }
        // 同步更新呼吸灯颜色
        updateBreathingTint()
    }
    
    /// 呼吸灯该亮什么颜色；`nil` 表示熄灭。
    ///
    /// 规则只有一条：**通知卡片未被查看就自动收起**（`hasUnprocessedNotice`）时才亮，
    /// 颜色取那条通知的提供方主题色。其余任何时刻（空闲、展开中、已读）都必须熄灭——
    /// 呼吸灯是「你错过了一条通知」的提示，常亮会把它降级成装饰，反而失去提醒作用。
    ///
    /// 颜色缺失时退回强调色而不是「保持上一次的颜色」：否则会出现读取了通知、
    /// 状态已清，灯却还亮着的错觉。
    static func glowColor(hasUnprocessedNotice: Bool, noticeTint: Color?) -> Color? {
        guard hasUnprocessedNotice else { return nil }
        if let noticeTint { return noticeTint }
        let accent = NotchLayout.accentColor
        return Color(red: accent.r, green: accent.g, blue: accent.b)
    }

    /// 按当前状态更新气泡外缘呼吸辉光。
    ///
    /// 辉光由 AppKit 画布层（NotchCanvas.glowLayer：单层位图 = 轮廓填充 + 高斯模糊 + 描边芯）
    /// 绘制，而非 SwiftUI 层——因为黑色岛面轮廓由 AppKit 遮罩裁剪，SwiftUI 内容无法越出气泡外缘。
    private func updateBreathingTint() {
        let color = Self.glowColor(hasUnprocessedNotice: hasUnprocessedNotice,
                                   noticeTint: unprocessedNoticeTint)
        breathingTint = color
        // 只在亮/灭翻转时记一行：这条路径由 updatePendingTotal 频繁触发，
        // 每次都打会把日志刷满，反而看不清状态到底什么时候变的。
        if lastGlowLit != (color != nil) {
            lastGlowLit = color != nil
            Log.info("呼吸灯：\(color == nil ? "熄灭" : "点亮")（未读通知=\(hasUnprocessedNotice)）",
                     topic: "glow")
        }
        guard let color else {
            windowHost?.setGlow(color: nil, breathing: false)
            return
        }
        windowHost?.setGlow(color: NSColor(color),
                            breathing: !Settings.shared.reduceMotionResolved)
    }
    
    // MARK: - 悬停状态机

    /// 鼠标进入：置悬停态、暂停自动收起（保存截止时间待鼠标移出后恢复），并确保计时器运行。
    private func mouseEntered() {
        hovering = true
        hoverSince = Date()
        // 悬停期间暂停自动收起。
        if let deadline = autoCollapseAt {
            autoCollapseHeld = deadline
            autoCollapseAt = nil
        }
        // 按需模式：收起态且有待处理内容时，安排延迟展开。
        if !pinned && !expanded && activeCard != .none {
            // hoverExpandDelay 在 tickHoverTimer 中检查
        }
        ensureHoverTimer()
    }
    
    /// 鼠标移出：清悬停态、恢复自动收起截止、按需模式下安排延迟收起。
    private func mouseExited() {
        hovering = false
        hoverSince = nil
        hoverExpanded = false
        // 鼠标已移出，解除「手动收起后需先移出再移入」的限制。
        manualCollapseNeedsMouseExit = false
        // 恢复自动收起截止时刻。
        if let held = autoCollapseHeld {
            autoCollapseAt = held
            autoCollapseHeld = nil
        }
        // 按需模式：鼠标移开后安排延迟收起，交互式卡片也遵循——否则「固定 / 按需」
        // 对提问卡片毫无区别，图钉看起来就是个不起作用的装饰。收起后气泡仍保留
        // 待处理圆点，点击即可恢复，不会丢掉等待回答的请求。
        Log.debug("mouseExited: pinned=\(pinned), expanded=\(expanded), activeCard=\(activeCard)", topic: "hover")
        if !pinned && expanded && activeCard != .none && activeCard != .update {
            collapseAt = Date().addingTimeInterval(Self.hoverCollapseDelay)
            Log.debug("mouseExited: setting collapseAt", topic: "hover")
        }
        ensureHoverTimer()
    }
    
    private func mouseMoved(_ point: NSPoint) {
        // 预留给未来：光标邻近效果、命中测试等。
    }
    
    // MARK: - 悬停计时器
    
    private func startHoverTimer() {
        ensureHoverTimer()
    }
    
    /// 惰性创建 60Hz 悬停计时器（加入 .common runloop 模式，滚动时不阻塞主线程）。
    private func ensureHoverTimer() {
        guard hoverTimer == nil else { return }
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.tickHoverTimer()
        }
        // 滚动时不阻塞主线程。
        if let timer = hoverTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }
    
    /// 每 tick 推进四类判定：悬停展开、悬停收起、自动收起、空闲停表。
    private func tickHoverTimer() {
        let now = Date()
        var needsTimer = false
        
        // 1. 悬停展开：按需模式，鼠标在岛上，收起态且有内容。
        if hovering && !pinned && !expanded && activeCard != .none,
           let since = hoverSince,
           now.timeIntervalSince(since) >= Self.hoverExpandDelay {
            // 尊重手动收起让位期。
            if let holdUntil = manualCollapseUntil, now < holdUntil {
                // 仍在让位期内：跳过。
            } else if !hoverExpanded && !manualCollapseNeedsMouseExit {
                hoverExpanded = true
                expand(gentle: true)
            }
        }
        if hovering { needsTimer = true }
        
        // 2. 悬停收起：按需模式，鼠标已移开，处于展开。
        if let deadline = collapseAt, now >= deadline {
            collapseAt = nil
            // 用户正在文本框输入时不收起。
            let editing = windowHost?.panel.firstResponder is NSTextView
            if editing != true {
                collapse()
            }
        }
        if collapseAt != nil { needsTimer = true }
        
        // 3. 自动收起：通知/历史到时消失。
        if let deadline = autoCollapseAt, now >= deadline {
            autoCollapseAt = nil
            if activeCard == .notice || activeCard == .history {
                if activeCard == .notice {
                    // 通知自动到时：先尝试弹出队列中下一条，队列空才标记未处理+收起。
                    let savedTint = noticeController.notice.flatMap {
                        AgentProvider(rawValue: $0.provider)?.tint
                    }
                    noticeController.saveForRestore()   // 保存当前通知供气泡点击恢复
                    noticeController.dismiss()        // 清当前 + onDismiss；有进行中的进度时接回进度卡
                    if !noticeController.hasActiveNotice {
                        // 队列已空：记下未读，点气泡时先恢复这条通知。
                        hasUnprocessedNotice = true
                        unprocessedNoticeTint = savedTint
                        // 进度卡已经接回来就留在屏上。立刻 collapse 会把它折掉，
                        // 用户看不到「通知撤下后回到进度」。
                        if activeCard != .todo {
                            collapse()
                        }
                        // dismiss 期间岛可能已经收起，collapse() 会提前返回，灯要显式刷新。
                        updateBreathingTint()
                    }
                    // promoteNext 成功时 showNoticeBanner 已重设 autoCollapse，无需额外处理。
                } else {
                    collapse()
                }
            }
        }
        if autoCollapseAt != nil { needsTimer = true }
        
        // 4. 空闲时停表（无悬停、无待处理截止）。
        if !needsTimer {
            hoverTimer?.invalidate()
            hoverTimer = nil
        }
    }
    
    // MARK: - 自动收起调度

    /// 为瞬态内容（通知、历史）安排自动收起。
    ///
    /// 钉住时不调度；正在悬停则保存截止（待鼠标移出后生效），否则立即设截止。
    func scheduleAutoCollapse(after duration: TimeInterval) {
        guard !pinned else { return }
        if hovering {
            // 暂停：留待鼠标移出时用。
            autoCollapseHeld = Date().addingTimeInterval(duration)
        } else {
            autoCollapseAt = Date().addingTimeInterval(duration)
        }
        ensureHoverTimer()
    }
    
    /// 取消所有待执行的自动收起。
    func cancelAutoCollapse() {
        autoCollapseAt = nil
        autoCollapseHeld = nil
    }
    
    // MARK: - 上下文菜单（右键）

    /// 在给定画布局标点弹出右键菜单。条目与菜单栏图标是同一份。
    private func showContextMenu(at point: NSPoint) {
        guard let menu = makeContextMenu?(), let view = windowHost?.panel.contentView else { return }
        menu.popUp(positioning: nil, at: point, in: view)
    }

    /// 从 cwd 取项目名（末级目录）：卡片副标题用，缺省为空串。
    private static func projectName(from cwd: String?) -> String {
        guard let cwd, !cwd.isEmpty else { return "" }
        return (cwd as NSString).lastPathComponent
    }

    /// 把一条 socket 消息路由到对应控制器。
    ///
    /// 提问/权限请求受各自开关门控：关掉即忽略，请求回落到 IDE 自己的弹窗。
    private func routeSocketMessage(_ message: AgentSocketMessage) {
        guard let event = SocketEvent(rawValue: message.event) else { return }
        switch event {
        case .questionRequested:
            // 门控：question_enabled 关 → 忽略，请求回落到 IDE。
            guard Settings.shared.questionEnabled || debugBypassGates else { return }
            questionController.handleEvent(event, message: message)
        case .questionNotice:
            guard Settings.shared.questionEnabled || debugBypassGates else { return }
            noticeController.handleQuestionNotice(message: message)
        case .questionAnswered, .questionTimeout:
            questionController.handleEvent(event, message: message)
        case .permissionRequested:
            // 门控：permission_enabled 关 → 忽略，请求回落到 IDE。
            guard Settings.shared.permissionEnabled || debugBypassGates else { return }
            permissionController.handleEvent(event, message: message)
        case .permissionResolved, .permissionTimeout:
            permissionController.handleEvent(event, message: message)
        case .permissionNotice:
            // 权限通知（只提醒，不拦截）：以横幅形式展示，让 Qoder 原生窗做决策。
            Log.debug("routeSocketMessage: permission_notice received, permissionEnabled=\(Settings.shared.permissionEnabled)", topic: "permission")
            guard Settings.shared.permissionEnabled || debugBypassGates else { return }
            noticeController.handlePermissionNotice(message: message)
        case .sessionEnded:
            questionController.handleEvent(.sessionEnded, message: message)
            permissionController.handleEvent(.sessionEnded, message: message)
            // 待办归属会话：会话结束后残留的进度会一直挂在岛上，必须一并清掉。
            todoController.handleSessionEnded(message.sessionID)
            if activeCard == .todo, !todoController.hasTodo { handleCardDismissal() }
        case .turnFinished:
            noticeController.handleTurnFinished(message: message)
            // 回合结束同样意味着：阻塞式提问卡（AskUserQuestion）不再有宿主在等答案。
            // 手动停止模型生成时宿主也发 Stop → turn_finished，此时应把挂在岛上的
            // 提问卡一并收掉，否则它会一直等一个永远不会来的作答。
            questionController.handleEvent(.sessionEnded, message: message)
            // 点「结束」的宿主往往只有 Stop，没有 SessionEnd。进行中的进度
            // 不收的话会一直转圈，收起也只剩刘海下那条线。封存整表后撤下；
            // 同一会话若继续回写，列表还能合并回来。全部完成的收尾仍走 2.5s。
            if todoController.handleTurnEnded(message.sessionID) {
                Log.info("回合结束，收起进行中的进度 session=\(message.sessionID)", topic: "todo")
                finishTodoPresentation()
            }
        case .failureNotice:
            noticeController.handleStatusNotice(message: message, kind: .failure)
        case .subagentFinished:
            noticeController.handleStatusNotice(message: message, kind: .subagent)
        case .reviewNotice:
            noticeController.handleStatusNotice(message: message, kind: .review)
        case .compactNotice:
            noticeController.handleStatusNotice(message: message, kind: .compact)
        case .todoUpdated, .todoItemUpdated:
            // 待办不拦截任何请求，也不参与待处理计数：它只是过程可视化。
            let provider = message.resolvedProvider
            let name = AgentProvider.label(provider: provider,
                                           hostName: message.host?["name"]?.stringValue,
                                           bundleID: message.host?["bundle"]?.stringValue)
            todoController.ingest(payload: message.payload,
                                  sessionID: message.sessionID,
                                  provider: provider,
                                  providerName: name,
                                  project: Self.projectName(from: message.cwd),
                                  hostBundle: message.host?["bundle"]?.stringValue ?? "")
            presentTodoCard()
        case .todoCleared:
            todoController.reset()
            if activeCard == .todo { handleCardDismissal() }
        case .activity:
            showHistory()  // 临时：供脚本触发打开历史，便于调试
        }
    }

    // MARK: - 调试注入

    /// 调试注入时跳过「提醒 / 提问 / 权限」三个开关。
    ///
    /// 调试面板要能在用户把提醒全关掉的情况下预览卡片——否则一按没反应，
    /// 分不清是「门控关了」还是「卡片坏了」。正常 socket 分发恒为 false。
    private var debugBypassGates = false

    /// 注入一条与 hook 完全同构的消息，走同一套分发（仅绕过功能开关）。
    func injectDebugMessage(_ message: AgentSocketMessage) {
        debugBypassGates = true
        noticeController.bypassGates = true
        defer {
            debugBypassGates = false
            noticeController.bypassGates = false
        }
        routeSocketMessage(message)
    }

    /// 清掉所有待处理的卡片与横幅：**不写应答文件、不触发跳转**。
    ///
    /// 用 `flushAll(notify: false)` 而不是正常收起：注入下一条场景时，应该直接
    /// 换内容，而不是先播一遍收起动画再播展开动画。
    func flushDebugChannels() {
        questionController.flushAll(notify: false)
        permissionController.flushAll(notify: false)
        noticeController.flushAll()
        todoController.reset()
    }

    /// 清空卡片并把灵动岛收回去（带正常收起动画）。
    func clearDebugCards() {
        flushDebugChannels()
        handleCardDismissal()
        Log.info("调试：已清空所有卡片", topic: "debug")
    }

    /// 清空历史记录与未处理标记。
    func clearDebugHistory() {
        historyController.clear()
        hasUnprocessedNotice = false
        unprocessedNoticeTint = nil
        updateBreathingTint()
        updatePendingTotal()
        Log.info("调试：已清空历史记录", topic: "debug")
    }

    /// 释放：移除屏幕观察与键盘监听、停掉悬停与清扫计时器。
    deinit {
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
        hoverTimer?.invalidate()
        sweepTimer?.invalidate()
    }

    // MARK: - 键盘应答

    /// 安装本地按键监听器。它只在我们某个窗口为 key 时（用户点击岛之后）触发，
    /// 因此快捷键绝不会从别的应用抢走打字。未认领的按键原样交还系统。
    func startKeyboard() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
    }

    /// 岛认领了该按键时返回 true。
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let panel = windowHost?.panel, panel.isKeyWindow else { return false }
        let action = Keymap.resolve(key: Keymap.key(from: event),
                                    modifiers: Keymap.modifiers(from: event.modifierFlags),
                                    context: keyContext(editing: panel.firstResponder is NSTextView))
        guard let action else { return false }
        dispatch(action)
        return true
    }

    /// 依据当前活动卡片组装 Keymap 上下文快照（可见性、守卫、是否已应答等）。
    private func keyContext(editing: Bool) -> Keymap.Context {
        let visible = expanded
        let guarded = Date().timeIntervalSince(expandedAt) < Self.cardClickGuard
        switch activeCard {
        case .question:
            let p = questionController.prompt
            return Keymap.Context(
                kind: .question, visible: visible, editing: editing,
                guarded: guarded, closing: isClosing,
                answered: questionController.choice != nil,
                optionCount: p?.question.options.count ?? 0,
                index: p?.index ?? 0,
                questionCount: p?.questions.count ?? 1)
        case .permission:
            return Keymap.Context(
                kind: .permission, visible: visible, editing: editing,
                guarded: guarded, closing: isClosing,
                answered: permissionController.choice != nil)
        case .update:
            return Keymap.Context(
                kind: .update, visible: visible, editing: editing,
                guarded: guarded, closing: isClosing,
                updateDownloading: updateController.phase == .downloading,
                updateInstalling: updateController.phase == .installing)
        default:
            return Keymap.Context(kind: .none, visible: visible, editing: editing)
        }
    }

    /// 把 Keymap 解析出的动作分发到对应控制器。
    private func dispatch(_ action: Keymap.Action) {
        switch action {
        case .option(let index):
            guard let p = questionController.prompt else { return }
            questionController.pick(.option(index), for: p.question.id)
        case .nav(let index):
            questionController.navigate(to: index)
        case .moveOption(let delta):
            questionController.moveSelection(by: delta)
        case .other:
            guard let p = questionController.prompt else { return }
            questionController.requestFocusOther(for: p.question.id)
        case .send:
            questionController.confirmOrSubmit()
        case .decide(let decision):
            permissionController.decide(decision)
        case .collapse:
            collapse()
        case .confirmUpdate:
            confirmUpdate()
        case .deferUpdate:
            deferUpdate()
        case .cancelUpdate:
            cancelUpdateDownload()
        case .settings:
            onOpenSettings?()
        case .togglePin:
            togglePin()
        }
    }

    /// 翻转固定模式：钉住的卡片保持展开而非自动收起。
    /// 这一份状态全局共用，并写回「卡片固定展示」，换卡和重启都不另起一份。
    func togglePin() {
        let next = !pinned
        Log.info("togglePin called: before pinned=\(pinned), activeCard=\(activeCard)", topic: "pin")
        Settings.shared.pinByDefault = next
        Settings.shared.markChanged()
        Settings.shared.scheduleSave()
        applyPinned(next)
        // 切换必须立刻可见。原先只改了一个布尔值，而提问 / 权限卡片从来不会
        // 自动收起，于是点图钉除了图标换色之外什么都没发生。
        if next {
            // 固定模式：正在等待回答却被收起的卡片立即展开。
            if activeCard != .none, !expanded {
                manualCollapseUntil = nil
                manualCollapseNeedsMouseExit = false
                expand()
            }
        } else if expanded, !hovering, activeCard != .none {
            // 按需模式：鼠标已离开，按悬停延迟收起（气泡保留圆点可恢复）。
            collapseAt = Date().addingTimeInterval(Self.hoverCollapseDelay)
            ensureHoverTimer()
        }
        Log.info("图钉切换 pinned=\(pinned), expanded=\(expanded)", topic: "pin")
    }

    /// 按已保存的全局固定状态刷新。换卡片时不另起一份。
    private func refreshPinned() {
        applyPinned(Settings.shared.pinByDefault)
    }

    /// 固定状态的唯一落点：写 published 值并同步自动收起调度。
    /// 提问、权限、通知、待办、历史共用这一份状态。
    private func applyPinned(_ newValue: Bool) {
        guard pinned != newValue else { return }
        pinned = newValue
        if newValue {
            // 钉住：取消任何待执行的自动收起，并作废手动收起的让位期。
            cancelAutoCollapse()
            collapseAt = nil
            manualCollapseUntil = nil
            manualCollapseNeedsMouseExit = false
        } else {
            // 取消钉住：为瞬态内容重新装载自动收起。
            if activeCard == .notice {
                scheduleAutoCollapse(after: Settings.shared.notifyBannerDuration)
            } else if activeCard == .history {
                scheduleAutoCollapse(after: Self.historyDuration)
            }
        }
        noticeController.applyPinChange()
    }

    // MARK: - 实时设置

    /// 某设置已变更：按重算尺寸重新呈现岛，使改动（卡片宽度、字号、颜色、时长）
    /// 无需重启即刻生效。
    private func handleSettingsChanged() {
        updatePendingTotal()
        restartSweepTimerIfNeeded()
        restartTodoIdleTimer()
        // 设置面板和卡片图钉写的是同一份「卡片固定展示」。
        // 这里只读设置，不能再写回去，否则会和图钉形成回路。
        let defaultPinned = Settings.shared.pinByDefault
        var switchedToFixed = false
        if defaultPinned != lastPinByDefault {
            lastPinByDefault = defaultPinned
            applyPinned(defaultPinned)
            switchedToFixed = defaultPinned
        }
        guard windowHost != nil else { return }
        let resting = geometry.restingSize(showsContent: true)  // 收起态也使用 bubbleWidth/bubbleHeight
        let size = expanded
            ? targetSizeForCurrentCard()
            : Self.collapsedSize(
                base: resting,
                inProgress: todoController.hasTodo && !todoController.progress.isFinished)
        // 给 surfaceSize 赋值（哪怕是相同值）会重新发布，使 SwiftUI 内容重渲染、
        // 采纳新的字号 / 颜色。
        surfaceSize = size
        windowHost?.present(size: size, geometry: geometry, animated: false, showsContent: expanded)
        // 切回「固定」时若正有卡片等待回答却处于收起态，立即展开，保持"改动即刻生效"。
        if switchedToFixed, activeCard != .none, !expanded {
            manualCollapseUntil = nil
            manualCollapseNeedsMouseExit = false
            expand()
        }
    }

    /// 岛表面被点击。权限提醒可先按需跳回 IDE（permission_notice_jump），再走常规 toggle。
    func handleSurfaceTap() {
        if activeCard == .permission, Settings.shared.permissionNoticeJump,
           let req = permissionController.request {
            IDELauncher.activateAsync(provider: req.provider.rawValue, host: req.host, sessionID: req.sessionID)
        }
        toggle()
    }

    // MARK: - 陈旧卡片清扫

    private func startSweepTimer() {
        sweepTimer?.invalidate()
        lastSweepInterval = Settings.shared.sweepInterval
        let interval = TimeInterval(max(5, lastSweepInterval))
        sweepTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.sweepStaleCards()
        }
        if let timer = sweepTimer { RunLoop.main.add(timer, forMode: .common) }
    }

    private func restartSweepTimerIfNeeded() {
        if Settings.shared.sweepInterval != lastSweepInterval { startSweepTimer() }
    }

    /// Drop cards whose hook has already timed out — the wait limit plus the
    /// +60s hook margin plus the grace — so a forgotten request can't pin the
    /// island open forever (Python card sweep).
    private func sweepStaleCards() {
        let deadline = TimeInterval(
            Settings.shared.agentWaitLimit + 60 + max(0, Settings.shared.sweepGrace))
        questionController.sweepStale(olderThan: deadline)
        permissionController.sweepStale(olderThan: deadline)
    }

    // MARK: - 任务进度无事件兜底

    /// 任务进度卡片的「无新事件」清扫定时器。
    ///
    /// 手动停止 Qoder/Claude 等宿主的 session 时，它们不触发任何 hook 事件
    /// （无 Stop / SessionEnd / PostToolUseFailure），岛侧收不到清空信号，
    /// 进度会一直挂在岛上。唯一可靠的兜底是「长时间没新事件就自动收起」。
    ///
    /// 巡检最多 30 秒一轮。阈值本身可以是 30 分钟，不能把轮询间隔也拉到一半那么长。
    private var todoIdleTimer: Timer?

    private func restartTodoIdleTimer() {
        todoIdleTimer?.invalidate()
        let timeout = max(3, Settings.shared.todoIdleTimeout)
        let interval = TimeInterval(min(30, max(1, timeout / 2)))
        todoIdleTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.sweepIdleTodo()
        }
        if let timer = todoIdleTimer { RunLoop.main.add(timer, forMode: .common) }
    }

    /// 长时间没有新的待办事件时收起进度。
    ///
    /// 进行中的列表至少留 30 分钟，并且收起时封存整表而不是 `reset()`。
    /// 一条任务经常要几分钟才回写状态；60 秒就清空的话，下一次
    /// `todo_item_updated` 只带「刚完成」和「下一条」，总数从 11 塌成 2。
    /// 提问 / 权限还占着岛时刷新活动时钟，这段等待不算闲置。
    /// 进度可能只是别的卡片底边的一条线（`activeCard` 不是 `.todo`），
    /// 这种时候只动待办数据，不把正在看的通知 / 提问 / 权限一起收掉。
    private func sweepIdleTodo() {
        guard todoController.hasTodo else { return }
        if questionController.hasActiveCard || permissionController.hasActiveCard {
            todoController.noteActivity()
            return
        }
        let timeout = TodoController.idleClearInterval(
            configured: TimeInterval(Settings.shared.todoIdleTimeout),
            inProgress: !todoController.progress.isFinished)
        guard todoController.shouldDismissIdle(after: timeout) else { return }
        let total = todoController.progress.total
        let showingTodo = activeCard == .todo
        if todoController.progress.isFinished {
            Log.info("待办 \(Int(timeout))s 无新事件，清空已完成的 \(total) 项", topic: "todo")
            todoController.reset()
        } else {
            Log.info("待办 \(Int(timeout))s 无新事件，收起并保留 \(total) 项", topic: "todo")
            todoController.suspendForIdle()
        }
        if showingTodo { handleCardDismissal() }
    }
}
