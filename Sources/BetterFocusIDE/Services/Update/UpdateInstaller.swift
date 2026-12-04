// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 BetterFocusIDE

import Foundation

/// 安装在退出之前失败的原因。文案直接给卡片副标题。
enum UpdateInstallError: Error {
    case download
    case package
    case signature
    case version
    case prepare

    var subtitle: String {
        switch self {
        case .download: return "下载没有完成"
        case .package: return "安装包里没有唯一的 BetterFocusIDE.app"
        case .signature: return "安装包签名校验失败"
        case .version: return "安装包版本与发布不一致"
        case .prepare: return "无法准备替换"
        }
    }
}

/// 下载 dmg、挂载校验、暂存，然后把替换交给一个脱离当前进程的脚本。
final class UpdateInstaller {
    static let shared = UpdateInstaller()

    private var session: URLSession?
    private var download: UpdateDownload?

    /// 下载并暂存。返回暂存 app、dmg 和暂存根目录，供替换脚本在成功后删掉。
    func stage(offer: UpdateOffer, onProgress: @escaping (Int64, Int64?) -> Void) async throws -> UpdateStage {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BetterFocusIDE-update", isDirectory: true)
        let dmg = root.appendingPathComponent("\(offer.version.description).dmg")
        let mount = root.appendingPathComponent("mount-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        let staged = root.appendingPathComponent("staged/BetterFocusIDE.app", isDirectory: true)
        try? FileManager.default.removeItem(at: mount)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        do {
            _ = try await downloadFile(from: offer.downloadURL, to: dmg, onProgress: onProgress)
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: dmg)
            throw CancellationError()
        } catch {
            try? FileManager.default.removeItem(at: dmg)
            throw UpdateInstallError.download
        }
        Log.info("已下载 \(dmg.path)", topic: "update")
        var mounted = false
        defer {
            if mounted {
                _ = Self.run("/usr/bin/hdiutil", ["detach", mount.path])
            }
            try? FileManager.default.removeItem(at: mount)
        }
        guard Self.run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-mountpoint", mount.path, dmg.path]) == 0 else {
            Log.error("无法挂载安装包", topic: "update")
            throw UpdateInstallError.prepare
        }
        mounted = true
        let apps = (try? FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
        let bundles = apps.filter { url in
            guard url.pathExtension == "app" else { return false }
            let link = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false
            return !link
        }
        guard bundles.count == 1, bundles[0].lastPathComponent == "BetterFocusIDE.app" else {
            Log.error("安装包内 app 数量 \(bundles.count)", topic: "update")
            throw UpdateInstallError.package
        }
        let mountedApp = bundles[0]
        let verified = Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", mountedApp.path])
        Log.info("codesign --verify 退出 \(verified)", topic: "update")
        guard verified == 0 else { throw UpdateInstallError.signature }
        let plist = mountedApp.appendingPathComponent("Contents/Info.plist")
        let short = NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String
        guard UpdateVersion.parse(short ?? "") == offer.version else {
            Log.error("安装包版本 \(short ?? "缺失")", topic: "update")
            throw UpdateInstallError.version
        }
        try? FileManager.default.removeItem(at: staged)
        try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard Self.run("/usr/bin/ditto", [mountedApp.path, staged.path]) == 0 else {
            throw UpdateInstallError.prepare
        }
        mounted = false
        guard Self.run("/usr/bin/hdiutil", ["detach", mount.path]) == 0 else {
            throw UpdateInstallError.prepare
        }
        _ = Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staged.path])
        _ = Self.run("/usr/bin/xattr", ["-dr", "com.apple.provenance", staged.path])
        if Task.isCancelled { throw CancellationError() }
        Log.info("退出前暂存 \(staged.path)", topic: "update")
        return UpdateStage(app: staged, diskImage: dmg, root: root)
    }

    func cancel() {
        download?.task?.cancel()
    }

    /// 新进程已经接上套接字时，删掉同级备份。只在自己就是「应用程序」里的那一只时动手。
    static func removeInstalledBackup() {
        guard UpdateInstallGate.allowsInstall(bundleURL: Bundle.main.bundleURL) else { return }
        let bak = URL(fileURLWithPath: UpdateInstallGate.installedAppPath + ".bak")
        guard FileManager.default.fileExists(atPath: bak.path) else { return }
        do {
            try FileManager.default.removeItem(at: bak)
            Log.info("已删除上一只备份", topic: "update")
        } catch {
            Log.error("删除备份失败", topic: "update")
        }
    }

    /// 用 nohup 拉开替换脚本，避免本进程退出时把它一起带走。
    func spawnReplacer(stage: UpdateStage) throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("betterfocus-update-\(ProcessInfo.processInfo.processIdentifier).sh")
        try Self.helperScript.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        let arguments = [
            scriptURL.path,
            String(ProcessInfo.processInfo.processIdentifier),
            stage.app.path,
            UpdateInstallGate.installedAppPath,
            stage.diskImage.path,
            stage.root.path,
        ]
        let quoted = arguments.map(Self.shellQuote).joined(separator: " ")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["-c", "nohup /bin/bash \(quoted) >/dev/null 2>&1 &"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw UpdateInstallError.prepare }
    }

    private func downloadFile(from url: URL, to destination: URL,
                              onProgress: @escaping (Int64, Int64?) -> Void) async throws -> URL {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        let box = UpdateDownload(destination: destination, onProgress: onProgress)
        let session = URLSession(configuration: config, delegate: box, delegateQueue: nil)
        self.session = session
        self.download = box
        defer {
            session.finishTasksAndInvalidate()
            self.session = nil
            self.download = nil
        }
        do {
            return try await box.start(session: session, url: url)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }

    @discardableResult
    private static func run(_ launch: String, _ args: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launch)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 等旧进程退出后再换包。成功接上套接字才删备份；接不上就在访达里选中新包。
    private static let helperScript = """
    #!/bin/bash
    set -euo pipefail
    PID="$1"
    STAGED="$2"
    TARGET="$3"
    DMG="$4"
    STAGE="$5"
    LOG="${HOME}/Library/Application Support/BetterFocusIDE/logs/update.log"
    SOCK="${HOME}/Library/Application Support/BetterFocusIDE/agent-events.sock"
    mkdir -p "$(dirname "$LOG")"
    log() { printf '%s %s\\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
    log "等待进程 $PID 退出"
    gone=0
    for _ in $(seq 1 30); do
      if ! kill -0 "$PID" 2>/dev/null; then
        gone=1
        break
      fi
      sleep 1
    done
    if [ "$gone" -ne 1 ]; then
      log "旧进程仍在，放弃替换"
      exit 0
    fi
    sleep 1
    BAK="${TARGET}.bak"
    if [ -e "$BAK" ]; then
      dest="$(mktemp -d)/BetterFocusIDE.app.bak"
      mv "$BAK" "$dest"
      log "旧备份挪到 $dest"
    fi
    if ! mv "$TARGET" "$BAK"; then
      log "改名失败，重新打开当前包"
      open "$TARGET" || true
      exit 0
    fi
    if ! ditto "$STAGED" "$TARGET"; then
      log "拷贝失败，恢复旧包"
      rm -rf "$TARGET"
      mv "$BAK" "$TARGET"
      open "$TARGET" || true
      exit 0
    fi
    xattr -dr com.apple.quarantine "$TARGET" || true
    xattr -dr com.apple.provenance "$TARGET" || true
    if ! open "$TARGET"; then
      log "open 失败，恢复旧包"
      rm -rf "$TARGET"
      mv "$BAK" "$TARGET"
      open "$TARGET" || true
      exit 0
    fi
    connected=0
    for _ in $(seq 1 20); do
      if python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.settimeout(1); s.connect(sys.argv[1])' "$SOCK"; then
        connected=1
        break
      fi
      sleep 1
    done
    if [ "$connected" -eq 1 ]; then
      rm -rf "$BAK"
      rm -f "$DMG"
      rm -rf "$STAGE"
      log "新版本已启动"
      exit 0
    fi
    log "新进程没有接上套接字，在访达中选中应用"
    open -R "$TARGET" || true
    exit 0
    """
}

struct UpdateStage {
    let app: URL
    let diskImage: URL
    let root: URL
}

/// 把下载任务的进度和落盘接成一次 async。临时文件必须在回调返回前移走。
private final class UpdateDownload: NSObject, URLSessionDownloadDelegate {
    let destination: URL
    let onProgress: (Int64, Int64?) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var resumed = false
    private let finishLock = NSLock()
    private(set) var task: URLSessionDownloadTask?

    init(destination: URL, onProgress: @escaping (Int64, Int64?) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func start(session: URLSession, url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let task = session.downloadTask(with: url)
            self.task = task
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let expected: Int64? = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        onProgress(totalBytesWritten, expected)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        do {
            let directory = destination.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }

    private func finish(_ result: Result<URL, Error>) {
        finishLock.lock()
        defer { finishLock.unlock() }
        guard !resumed, let continuation else { return }
        resumed = true
        self.continuation = nil
        switch result {
        case .success(let url): continuation.resume(returning: url)
        case .failure(let error): continuation.resume(throwing: error)
        }
    }
}
