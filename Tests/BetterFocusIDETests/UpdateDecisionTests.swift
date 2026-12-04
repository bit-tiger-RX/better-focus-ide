// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 BetterFocusIDE

import XCTest
@testable import BetterFocusIDE

final class UpdateDecisionTests: XCTestCase {
    func testParsesStableTagsOnly() {
        XCTAssertEqual(UpdateVersion.parse("v1.2.3"), UpdateVersion(major: 1, minor: 2, patch: 3))
        XCTAssertEqual(UpdateVersion.parse("1.2.3")?.description, "1.2.3")
        XCTAssertNil(UpdateVersion.parse("alpha-0.3"))
        XCTAssertNil(UpdateVersion.parse("v1.2.3-rc.1"))
        XCTAssertNil(UpdateVersion.parse("1.2"))
        XCTAssertNil(UpdateVersion.parse(""))
    }

    func testComparesNumerically() {
        let older = UpdateVersion.parse("0.9.0")!
        let newerPatch = UpdateVersion.parse("0.10.0")!
        XCTAssertLessThan(older, newerPatch)
        XCTAssertLessThan(UpdateVersion.parse("0.3.0")!, UpdateVersion.parse("1.0.0")!)
        let same = UpdateVersion.parse("1.2.3")!
        XCTAssertFalse(same > same)
        XCTAssertFalse(UpdatePromptPolicy.shouldPresent(remote: same, local: same, skipped: nil, manual: true))
    }

    func testPreferredDiskImageWins() {
        let version = UpdateVersion(major: 1, minor: 2, patch: 0)
        let other = URL(string: "https://example.com/other.dmg")!
        let exact = URL(string: "https://example.com/exact.dmg")!
        let zip = URL(string: "https://example.com/app.zip")!
        let chosen = UpdateAssets.select([
            (name: "Notes.zip", url: zip),
            (name: "Other.dmg", url: other),
            (name: "BetterFocusIDE-1.2.0.dmg", url: exact),
        ], version: version)
        XCTAssertEqual(chosen, exact)
        let fallback = UpdateAssets.select([
            (name: "Notes.zip", url: zip),
            (name: "First.dmg", url: other),
            (name: "Second.DMG", url: exact),
        ], version: version)
        XCTAssertEqual(fallback, other)
        XCTAssertNil(UpdateAssets.select([(name: "app.zip", url: zip)], version: version))
    }

    func testOnlyApplicationsBundleMayInstall() {
        XCTAssertTrue(UpdateInstallGate.allowsInstall(
            bundleURL: URL(fileURLWithPath: "/Applications/BetterFocusIDE.app")))
        XCTAssertTrue(UpdateInstallGate.allowsInstall(
            bundleURL: URL(fileURLWithPath: "/Applications/../Applications/BetterFocusIDE.app")))
        XCTAssertFalse(UpdateInstallGate.allowsInstall(
            bundleURL: URL(fileURLWithPath: "/tmp/BetterFocusIDE.app")))
        XCTAssertFalse(UpdateInstallGate.allowsInstall(
            bundleURL: URL(fileURLWithPath: "/Users/me/Applications/BetterFocusIDE.app")))
    }

    func testSkipSuppressesBackgroundButNotManual() {
        let local = UpdateVersion(major: 1, minor: 1, patch: 0)
        let remote = UpdateVersion(major: 1, minor: 2, patch: 0)
        let newer = UpdateVersion(major: 1, minor: 3, patch: 0)
        XCTAssertFalse(UpdatePromptPolicy.shouldPresent(remote: remote, local: local, skipped: remote, manual: false))
        XCTAssertTrue(UpdatePromptPolicy.shouldPresent(remote: remote, local: local, skipped: remote, manual: true))
        XCTAssertTrue(UpdatePromptPolicy.shouldPresent(remote: newer, local: local, skipped: remote, manual: false))
    }

    func testClassifyReleasePayload() throws {
        let local = UpdateVersion(major: 0, minor: 3, patch: 0)
        let offer = """
        {"tag_name":"v1.2.0","body":"说明","assets":[
          {"name":"Other.dmg","browser_download_url":"https://example.com/other.dmg"},
          {"name":"BetterFocusIDE-1.2.0.dmg","browser_download_url":"https://example.com/exact.dmg"}
        ]}
        """
        let result = UpdateFeed.classify(status: 200, body: Data(offer.utf8), local: local)
        guard case .offer(let update) = result else {
            return XCTFail("应给出更新")
        }
        XCTAssertEqual(update.version.description, "1.2.0")
        XCTAssertEqual(update.notes, "说明")
        XCTAssertEqual(update.downloadURL.absoluteString, "https://example.com/exact.dmg")

        XCTAssertEqual(UpdateFeed.classify(status: 404, body: Data("{}".utf8), local: local), .upToDate)
        XCTAssertEqual(UpdateFeed.classify(status: 500, body: Data(), local: local), .failed)
        XCTAssertEqual(UpdateFeed.classify(status: 200, body: Data("nope".utf8), local: local), .failed)
        let older = #"{"tag_name":"v0.2.0","body":"","assets":[]}"#
        XCTAssertEqual(UpdateFeed.classify(status: 200, body: Data(older.utf8), local: local), .upToDate)
        let alpha = #"{"tag_name":"alpha-0.4","body":"x","assets":[{"name":"a.dmg","browser_download_url":"https://example.com/a.dmg"}]}"#
        XCTAssertEqual(UpdateFeed.classify(status: 200, body: Data(alpha.utf8), local: local), .notInstallable)
        let naked = #"{"tag_name":"v9.0.0","body":"","assets":[{"name":"app.zip","browser_download_url":"https://example.com/a.zip"}]}"#
        XCTAssertEqual(UpdateFeed.classify(status: 200, body: Data(naked.utf8), local: local), .notInstallable)
        let preview = #"{"tag_name":"v9.0.0","prerelease":true,"assets":[{"name":"BetterFocusIDE-9.0.0.dmg","browser_download_url":"https://example.com/a.dmg"}]}"#
        XCTAssertEqual(UpdateFeed.classify(status: 200, body: Data(preview.utf8), local: local), .upToDate)
    }

    func testNotesTruncate() {
        let body = String(repeating: "字", count: 8001)
        let shown = UpdateOffer.displayNotes(body)
        XCTAssertEqual(shown.count, 8002)
        XCTAssertTrue(shown.hasSuffix("……"))
    }

    func testSkipFileRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("betterfocus-update-test-\(UUID().uuidString)", isDirectory: true)
        let store = UpdateStateStore(fileURL: directory.appendingPathComponent("update-state.json"))
        XCTAssertNil(store.loadSkipped())
        store.skip(UpdateVersion(major: 1, minor: 2, patch: 0))
        XCTAssertEqual(store.loadSkipped(), UpdateVersion(major: 1, minor: 2, patch: 0))
        try? FileManager.default.removeItem(at: directory)
    }

    func testUpdateKeys() {
        var context = Keymap.Context(kind: .update, visible: true)
        XCTAssertEqual(Keymap.resolve(key: "return", modifiers: [], context: context), .confirmUpdate)
        XCTAssertEqual(Keymap.resolve(key: "escape", modifiers: [], context: context), .deferUpdate)
        context.updateDownloading = true
        XCTAssertEqual(Keymap.resolve(key: "escape", modifiers: [], context: context), .cancelUpdate)
        XCTAssertNil(Keymap.resolve(key: "return", modifiers: [], context: context))
        context.updateDownloading = false
        context.guarded = true
        XCTAssertNil(Keymap.resolve(key: "return", modifiers: [], context: context))
        context.updateDownloading = true
        XCTAssertEqual(Keymap.resolve(key: "escape", modifiers: [], context: context), .cancelUpdate)
        context.visible = false
        context.guarded = false
        context.updateDownloading = false
        XCTAssertNil(Keymap.resolve(key: "escape", modifiers: [], context: context))
    }

    func testUpdateWaitsForBlockingCards() {
        XCTAssertTrue(NotchService.updateWaits(for: .question))
        XCTAssertTrue(NotchService.updateWaits(for: .permission))
        XCTAssertTrue(NotchService.updateWaits(for: .notice))
        XCTAssertTrue(NotchService.updateWaits(for: .todo))
        XCTAssertFalse(NotchService.updateWaits(for: .history))
        XCTAssertFalse(NotchService.updateWaits(for: .none))
        XCTAssertFalse(NotchService.todoYieldsCard(to: .update))
    }
}
