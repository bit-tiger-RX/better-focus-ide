// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 BetterFocusIDE

import Foundation

/// 正式版三段版本号。只接受 `1.2.3` 或 `v1.2.3`，不接受预发布后缀。
struct UpdateVersion: Equatable, Comparable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    var description: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: UpdateVersion, rhs: UpdateVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    /// 去掉至多一个前缀 `v` 后，必须是三段非负整数。
    static func parse(_ raw: String) -> UpdateVersion? {
        var text = raw
        if text.hasPrefix("v") { text.removeFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        guard let major = nonNegative(parts[0]),
              let minor = nonNegative(parts[1]),
              let patch = nonNegative(parts[2]) else { return nil }
        return UpdateVersion(major: major, minor: minor, patch: patch)
    }

    /// 当前包的短版本。测试进程或残缺的 Info.plist 可能解析失败。
    static func current() -> UpdateVersion? {
        let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return raw.flatMap(parse)
    }

    private static func nonNegative(_ part: Substring) -> Int? {
        guard !part.isEmpty, part.allSatisfy(\.isNumber), let value = Int(part), value >= 0 else {
            return nil
        }
        return value
    }
}

/// 一只可以提示给用户的正式版。
struct UpdateOffer: Equatable {
    let version: UpdateVersion
    /// 已经按展示上限截断的 Release 正文。
    let notes: String
    let downloadURL: URL

    static let noteLimit = 8000

    static func displayNotes(_ body: String) -> String {
        guard body.count > noteLimit else { return body }
        return String(body.prefix(noteLimit)) + "……"
    }
}

/// 从 Release 资产里挑安装包。同名 dmg 优先，否则用第一个 `.dmg`。
enum UpdateAssets {
    static func preferredName(for version: UpdateVersion) -> String {
        "BetterFocusIDE-\(version.description).dmg"
    }

    static func select(_ assets: [(name: String, url: URL)], version: UpdateVersion) -> URL? {
        let preferred = preferredName(for: version)
        if let exact = assets.first(where: { $0.name == preferred }) {
            return exact.url
        }
        return assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })?.url
    }
}

/// 后台检查要不要把这只正式版摊开。手动检查不受「稍后」影响。
enum UpdatePromptPolicy {
    static func shouldPresent(remote: UpdateVersion,
                              local: UpdateVersion,
                              skipped: UpdateVersion?,
                              manual: Bool) -> Bool {
        guard remote > local else { return false }
        if manual { return true }
        if let skipped, skipped == remote { return false }
        return true
    }
}

/// 只有「应用程序」里的那一只可以被替换。
enum UpdateInstallGate {
    static let installedAppPath = "/Applications/BetterFocusIDE.app"

    static func allowsInstall(bundleURL: URL) -> Bool {
        bundleURL.resolvingSymlinksInPath().standardizedFileURL.path == installedAppPath
    }
}

/// 下载进度副标题。没有总长度时不编造百分比。
enum UpdateByteText {
    static func megabytes(_ bytes: Int64) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }

    static func progress(received: Int64, expected: Int64?) -> String {
        guard let expected, expected > 0 else { return "正在下载…" }
        return "已下载 \(megabytes(received)) / \(megabytes(expected))"
    }
}
