// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 BetterFocusIDE

import Foundation

/// `releases/latest` 的结论。404 和「不比本地新」都是已是最新，调用方不再区分。
enum UpdateCheckResult: Equatable {
    case offer(UpdateOffer)
    case upToDate
    case notInstallable
    case failed
}

/// 只读 GitHub 最新正式版。不带 token。
enum UpdateFeed {
    static let latestURL = URL(string: "https://api.github.com/repos/bit-tiger-RX/better-focus-ide/releases/latest")!

    static func check(local: UpdateVersion) async -> UpdateCheckResult {
        // User-Agent 必须写在 session 配置上。只写在 URLRequest 里时，
        // CFNetwork 会换成自己的标识，GitHub 对这种请求回 403。
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 20
        config.httpAdditionalHeaders = [
            "Accept": "application/vnd.github+json",
            "User-Agent": "BetterFocusIDE/\(local.description)",
        ]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: latestURL, timeoutInterval: 20)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            let result = classify(status: status, body: data, local: local)
            if case .failed = result {
                Log.error("检查更新失败 status=\(status) \(apiMessage(data))", topic: "update")
            }
            return result
        } catch {
            let ns = error as NSError
            Log.error("检查更新失败 \(ns.domain) \(ns.code)", topic: "update")
            return .failed
        }
    }

    private static func apiMessage(_ data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["message"] as? String else { return "" }
        return String(message.prefix(120))
    }

    /// 把一次 HTTP 结果收成四种结论。网络层和界面都走这里，测试不必访问 GitHub。
    static func classify(status: Int, body: Data, local: UpdateVersion) -> UpdateCheckResult {
        if status == 404 { return .upToDate }
        guard status == 200 else { return .failed }
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return .failed
        }
        if (json["draft"] as? Bool) == true || (json["prerelease"] as? Bool) == true {
            return .upToDate
        }
        guard let tag = json["tag_name"] as? String else { return .failed }
        guard let remote = UpdateVersion.parse(tag) else { return .notInstallable }
        guard remote > local else { return .upToDate }
        let assets = (json["assets"] as? [[String: Any]]) ?? []
        let pairs: [(name: String, url: URL)] = assets.compactMap { asset in
            guard let name = asset["name"] as? String,
                  let raw = asset["browser_download_url"] as? String,
                  let url = URL(string: raw) else { return nil }
            return (name, url)
        }
        guard let downloadURL = UpdateAssets.select(pairs, version: remote) else {
            return .notInstallable
        }
        let notes = UpdateOffer.displayNotes(json["body"] as? String ?? "")
        return .offer(UpdateOffer(version: remote, notes: notes, downloadURL: downloadURL))
    }
}
