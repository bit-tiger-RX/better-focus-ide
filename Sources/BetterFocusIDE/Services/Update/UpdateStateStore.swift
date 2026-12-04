// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 BetterFocusIDE

import Foundation

/// 「稍后」记住的正式版。放在应用支持目录，替换 app 不会把它清掉。
/// 不是设置项，恢复默认不碰它。
struct UpdateStateStore {
    let fileURL: URL

    static let shared = UpdateStateStore(fileURL: defaultFileURL())

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func loadSkipped() -> UpdateVersion? {
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["skippedVersion"] as? String else { return nil }
        return UpdateVersion.parse(raw)
    }

    func skip(_ version: UpdateVersion) {
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: ["skippedVersion": version.description])
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Log.error("无法记住稍后的版本", topic: "update")
        }
    }

    private static func defaultFileURL() -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return root
            .appendingPathComponent("BetterFocusIDE", isDirectory: true)
            .appendingPathComponent("update-state.json")
    }
}
