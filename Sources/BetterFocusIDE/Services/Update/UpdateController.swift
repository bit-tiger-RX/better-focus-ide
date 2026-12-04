// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 BetterFocusIDE

import Combine
import Foundation

/// 更新卡片的界面状态。不请求网络，也不解包。
/// 进度回调从下载线程跳回主队列，类本身不做跨线程可变状态。
final class UpdateController: ObservableObject, @unchecked Sendable {
    enum Phase: Equatable {
        case idle, asking, downloading, installing
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var offer: UpdateOffer?
    @Published private(set) var localDescription = ""
    @Published private(set) var canInstall = false
    @Published private(set) var failure: String?
    @Published private(set) var received: Int64 = 0
    @Published private(set) var expected: Int64?

    /// 用户还没选「稍后」，卡片仍应在队列里。
    var wantsCard: Bool { offer != nil && phase != .idle }

    var title: String {
        guard let offer else { return "" }
        switch phase {
        case .downloading: return "正在下载 \(offer.version.description)"
        case .installing: return "正在安装 \(offer.version.description)"
        case .idle, .asking: return "发现新版本 \(offer.version.description)"
        }
    }

    var subtitle: String {
        if phase == .installing { return "应用将重新打开" }
        if phase == .downloading { return UpdateByteText.progress(received: received, expected: expected) }
        if let failure { return failure }
        return "当前 \(localDescription)"
    }

    func show(_ offer: UpdateOffer, local: UpdateVersion, canInstall: Bool) {
        self.offer = offer
        localDescription = local.description
        self.canInstall = canInstall
        failure = nil
        received = 0
        expected = nil
        phase = .asking
    }

    /// 点「稍后」。调用方负责把版本写入状态文件。
    func skip() -> UpdateVersion? {
        let version = offer?.version
        offer = nil
        failure = nil
        phase = .idle
        return version
    }

    func beginDownload() {
        failure = nil
        received = 0
        expected = nil
        phase = .downloading
    }

    func noteProgress(received: Int64, expected: Int64?) {
        guard phase == .downloading else { return }
        self.received = received
        self.expected = expected
    }

    func beginInstalling() {
        phase = .installing
    }

    func fail(_ message: String) {
        failure = message
        phase = .asking
    }

    func cancelFinished() {
        failure = nil
        received = 0
        expected = nil
        phase = .asking
    }
}
