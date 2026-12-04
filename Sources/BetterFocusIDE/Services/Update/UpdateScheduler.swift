// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 BetterFocusIDE

import Foundation

/// 启动后 8 秒查一次，之后每 24 小时再查。菜单可以立刻查。同时只跑一次检查。
/// 网络在后台，结果回到主队列再改状态。
final class UpdateScheduler: @unchecked Sendable {
    static let launchDelay: TimeInterval = 8
    static let interval: TimeInterval = 24 * 60 * 60

    private var launchWork: DispatchWorkItem?
    private var timer: Timer?
    private var checking = false
    private weak var service: NotchService?
    private var alert: ((String, String) -> Void)?
    private let store: UpdateStateStore

    init(store: UpdateStateStore = .shared) {
        self.store = store
    }

    func bind(service: NotchService, alert: @escaping (String, String) -> Void) {
        self.service = service
        self.alert = alert
    }

    func armLaunchCheck() {
        launchWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.check(manual: false)
        }
        launchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.launchDelay, execute: work)
    }

    /// 菜单「检查更新」。会取消尚未开始的启动检查，并在结束后重计 24 小时。
    func checkFromMenu() {
        launchWork?.cancel()
        launchWork = nil
        let busy = checking
            || service?.updateController.phase == .downloading
            || service?.updateController.phase == .installing
        if busy { return }
        timer?.invalidate()
        timer = nil
        check(manual: true)
    }

    func cancel() {
        launchWork?.cancel()
        launchWork = nil
        timer?.invalidate()
        timer = nil
    }

    private func check(manual: Bool) {
        guard let service else { return }
        if checking || service.updateController.phase == .downloading
            || service.updateController.phase == .installing {
            return
        }
        guard let local = UpdateVersion.current() else {
            Log.error("读不到本地短版本", topic: "update")
            if manual {
                alert?("检查更新失败", "暂时无法连接 GitHub。")
            }
            scheduleNext()
            return
        }
        checking = true
        Task {
            let result = await UpdateFeed.check(local: local)
            DispatchQueue.main.async {
                self.checking = false
                self.handle(result, local: local, manual: manual)
                self.scheduleNext()
            }
        }
    }

    private func handle(_ result: UpdateCheckResult, local: UpdateVersion, manual: Bool) {
        guard let service else { return }
        switch result {
        case .offer(let offer):
            Log.info("远程 \(offer.version.description) 本地 \(local.description)", topic: "update")
            let skipped = store.loadSkipped()
            if UpdatePromptPolicy.shouldPresent(remote: offer.version, local: local,
                                                skipped: skipped, manual: manual) {
                let canInstall = UpdateInstallGate.allowsInstall(bundleURL: Bundle.main.bundleURL)
                service.updateController.show(offer, local: local, canInstall: canInstall)
                service.presentUpdate()
            } else {
                Log.info("因稍后跳过 \(offer.version.description)", topic: "update")
            }
        case .upToDate:
            Log.info("已是最新正式版", topic: "update")
            if manual { alert?("已是最新正式版", "当前没有更新的正式版。") }
        case .notInstallable:
            Log.info("没有可安装的正式版", topic: "update")
            if manual { alert?("没有可安装的正式版", "最新正式版没有可用的安装包。") }
        case .failed:
            Log.error("检查更新失败", topic: "update")
            if manual { alert?("检查更新失败", "暂时无法连接 GitHub。") }
        }
    }

    private func scheduleNext() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: false) { [weak self] _ in
            self?.check(manual: false)
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
    }
}
