import SwiftUI
import AppKit
import CryptoKit
import Darwin
import VoiceOSCore
import VoiceOSPlatform

struct RecordingInboxFolder: Codable, Identifiable {
    var id = UUID().uuidString
    var path: String
    var voiceMemos: Bool
    var enabled = true
    var bookmark: Data?
    var baseline: [String: String]
}

struct RecordingInboxInput {
    let url: URL
    let voiceMemos: Bool
    let digest: String
    let inbox: String
}

struct RecordingInboxItem: Codable, Identifiable {
    enum State: String, Codable { case processing, retryScheduled, needsAttention }
    var id: String // Content hash is also the organizer import identity.
    var folderID: String
    var path: String
    var state: State
    var attempts: Int
    var nextAttempt: Date?
    var explanation: String
    var updatedAt: Date
    var fileStamp: String?
}

/// One serial intake while the app is open. Originals are never moved or deleted.
@MainActor
final class RecordingInbox: ObservableObject {
    @Published var folders: [RecordingInboxFolder] = []
    @Published var status = "尚未连接自动入口"
    @Published var folderErrors: [String: String] = [:]
    @Published var activeFolderID: String?
    @Published var voiceMemosNeedsPermission = false
    @Published private(set) var pendingItems: [RecordingInboxItem] = []
    private let key = "voiceos.recordingInbox.v1"
    private let defaults: UserDefaults
    private let retryDelays: [TimeInterval]
    private let now: () -> Date
    private var items: [String: RecordingInboxItem] = [:]
    private var wakeObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var timer: Timer?
    private var started = false
    private var watchers: [String: RecordingInboxDirectoryWatch] = [:]
    private var rescanTask: Task<Void, Never>?
    private var rescanRequested = false
    private var rescanDelay: TimeInterval = 0
    private var scheduledScanDelay: TimeInterval?
    private var observed: [String: String] = [:]
    private var contentDigests: [String: (stamp: String, digest: String)] = [:]
    private var receipts: Set<String> = []
    private var failures: Set<String> = []
    @Published private(set) var scanning = false
    private var scopedURLs: [URL] = []
    private var canProcess: () -> Bool = { false }
    private var resumeSaved: () async -> Void = {}
    private var receive: ([RecordingInboxInput], @escaping ([String:RecordingInboxOutcome]) -> Void) async -> Void = { _, _ in }
    static var defaultInbox: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("01 Projects/个人播客/VoiceOS收件箱") }
    static var voiceMemosFolder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Group Containers/group.com.apple.VoiceMemos.shared") }

    init(defaults: UserDefaults = .standard, retryDelays: [TimeInterval] = [60, 300], now: @escaping () -> Date = Date.init) {
        self.defaults = defaults; self.retryDelays = retryDelays; self.now = now
    }
    convenience init(libraryRoot:URL?) {
        if let libraryRoot {
            let identity=Digest.sha256(Data(libraryRoot.standardizedFileURL.path.utf8))
            self.init(defaults:UserDefaults(suiteName:"voiceos.recordingInbox.library."+identity) ?? .standard)
        } else { self.init() }
    }

    func start(canProcess: @escaping () -> Bool, resumeSaved: @escaping () async -> Void, receive: @escaping ([RecordingInboxInput], @escaping ([String:RecordingInboxOutcome]) -> Void) async -> Void) {
        guard !started else { return }
        started = true
        self.canProcess = canProcess; self.resumeSaved = resumeSaved; self.receive = receive
        if let data = defaults.data(forKey: key), let saved = try? JSONDecoder().decode([RecordingInboxFolder].self, from: data) { folders = saved }
        receipts = Set(defaults.stringArray(forKey: key + ".receipts") ?? [])
        failures = Set(defaults.stringArray(forKey: key + ".failures") ?? [])
        if let data = defaults.data(forKey: key + ".pending"), let saved = try? JSONDecoder().decode([RecordingInboxItem].self, from: data) {
            items = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        }
        for id in Array(items.keys) where items[id]?.state == .processing {
            finish(id, outcome: .deferred("上次整理被中断；将继续同一份素材"))
        }
        // Requeue failures written by the old all-or-nothing batch and system-track checks.
        let obsoleteFailures: Set<String> = [
            "本批录音尚未全部完成转写，连续表达等待自动重试",
            "节目完整转写尚未完成，保留本人转写等待续作"
        ]
        for (id, item) in items where item.state == .needsAttention && obsoleteFailures.contains(item.explanation) {
            var retry = item
            retry.state = .retryScheduled; retry.attempts = 0
            retry.nextAttempt = now(); retry.explanation = "将复用已保存的音轨和转写继续整理"
            items[id] = retry; failures.remove(id)
        }
        for index in folders.indices {
            if let data = folders[index].bookmark {
                var stale = false
                if let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale) {
                    folders[index].path = url.path
                    if stale, let fresh = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil) {
                        folders[index].bookmark = fresh
                    }
                    if url.startAccessingSecurityScopedResource() { scopedURLs.append(url) }
                }
            }
        }
        Task { [weak self] in await self?.reconcileProcessedItems() }
        publishItems()
        save()
        status = folders.isEmpty ? "尚未连接自动入口" : (pendingItems.isEmpty ? "等待新录音 · 有新文件时自动检查" : "已恢复 \(pendingItems.count) 份未完成素材 · 同时接收新录音")
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.scan() }
        }
        activationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.scan() }
        }
        refreshWatchers()
        Task { await scan() }
    }

    func stop() {
        started = false
        timer?.invalidate(); timer = nil
        for watch in watchers.values { watch.cancel() }
        watchers = [:]
        rescanTask?.cancel(); rescanTask = nil; rescanRequested = false; rescanDelay = 0; scheduledScanDelay = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        wakeObserver = nil; activationObserver = nil
        for url in scopedURLs { url.stopAccessingSecurityScopedResource() }
        scopedURLs = []
    }
    private func refreshWatchers() {
        guard started else { return }
        for watch in watchers.values { watch.cancel() }
        watchers = [:]
        var fallbackNeeded = false
        for folder in folders where folder.enabled {
            let directory = Self.watchedDirectory(folder)
            if let watch = RecordingInboxDirectoryWatch(directory: directory, onChange: { [weak self] in self?.requestScan(after: 0.3) }) {
                watchers[folder.id] = watch
            } else {
                fallbackNeeded = true
            }
        }
        if fallbackNeeded { installPollingFallback() } else { removePollingFallback() }
    }
    private static func watchedDirectory(_ folder: RecordingInboxFolder) -> URL {
        let url = URL(fileURLWithPath: folder.path)
        return folder.voiceMemos && url.lastPathComponent != "Recordings" ? url.appendingPathComponent("Recordings") : url
    }
    private func installPollingFallback() {
        guard timer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshWatchers()
                await self.scan()
            }
        }
        timer.tolerance = 2
        self.timer = timer
    }
    private func removePollingFallback() {
        timer?.invalidate(); timer = nil
    }
    private func requestScan(after delay: TimeInterval) {
        rescanRequested = true
        scheduleScan(after: delay)
    }
    private func scheduleScan(after delay: TimeInterval) {
        rescanTask?.cancel()
        scheduledScanDelay = delay
        rescanTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.rescanTask = nil
            self.scheduledScanDelay = nil
            await self.scan()
        }
    }
    private func scheduleFollowUp(unstable: Bool, blocked: Bool) {
        if rescanRequested { scheduleScan(after: 0.5); return }
        let followUp = RecordingInboxScanPacing.FollowUp(
            unstable: unstable,
            blocked: blocked,
            nextAttempt: items.values.compactMap(\.nextAttempt).filter { $0 > now() }.min())
        guard let delay = RecordingInboxScanPacing.delay(for: followUp, after: rescanDelay, now: now()) else {
            rescanDelay = 0
            return
        }
        rescanDelay = unstable ? delay : 0
        scheduleScan(after: delay)
    }
    /// finish() sets nextAttempt long after the batch scan already returned, so a retry needs
    /// its own one-shot wake; otherwise the event-driven inbox would stay idle past the due time.
    private func scheduleRetryWake() {
        guard started else { return }
        let next = items.values.compactMap(\.nextAttempt).filter { $0 > now() }.min()
        guard let delay = RecordingInboxScanPacing.retryWakeDelay(nextAttempt: next, pendingScanDelay: scheduledScanDelay, now: now()) else { return }
        scheduleScan(after: delay)
    }

    func addDefaultInbox() {
        Task {
            do {
                try FileManager.default.createDirectory(at: Self.defaultInbox, withIntermediateDirectories: true)
                try await add(Self.defaultInbox, voiceMemos: false)
            } catch { status = error.localizedDescription }
        }
    }
    func chooseFolder(voiceMemos: Bool) {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.title = voiceMemos ? "连接 Mac 上同步的语音备忘录" : "选择自动接收录音的文件夹"
        panel.prompt = "连接此文件夹"; panel.directoryURL = voiceMemos ? Self.voiceMemosFolder : Self.defaultInbox
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await add(url, voiceMemos: voiceMemos); voiceMemosNeedsPermission = false
                if voiceMemos, let sample = folders.first(where: { $0.path == url.path })?.baseline.keys.sorted().first {
                    do {
                        _ = try await VoiceOSPlatform.FullRecordingOrganizer.inspect(URL(fileURLWithPath: sample))
                        status = "语音备忘录已连接，完整音轨可读取 · 等待今后新增或更新的录音"
                    } catch {
                        status = "目录已连接，但音轨读取未完成：" + error.localizedDescription
                    }
                }
            } catch { voiceMemosNeedsPermission = voiceMemos; status = "无法读取这个文件夹：" + error.localizedDescription }
        }
    }
    private func add(_ url: URL, voiceMemos: Bool) async throws {
        guard !folders.contains(where: { $0.path == url.path }) else { status = "这个入口已经连接"; return }
        status = "正在读取录音入口，可以继续使用其他页面…"
        let baseline = try await Self.readFiles(in: url, voiceMemos: voiceMemos)
        guard !folders.contains(where: { $0.path == url.path }) else { status = "这个入口已经连接"; return }
        let bookmark = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
        folders.append(.init(path: url.path, voiceMemos: voiceMemos, bookmark: bookmark, baseline: baseline))
        if url.startAccessingSecurityScopedResource() { scopedURLs.append(url) }
        save(); refreshWatchers(); status = "已连接 · 只处理今后新增或更新的录音，已有 \(baseline.count) 份素材留在原处"
        // A file landing between the baseline read and watcher installation would otherwise wait
        // for an external event; one scan right after wiring the watcher closes that gap.
        requestScan(after: 0.3)
    }
    func setEnabled(_ folder: RecordingInboxFolder, _ enabled: Bool) {
        guard let index = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        folders[index].enabled = enabled; save(); refreshWatchers()
        status = enabled ? "已恢复接收新录音" : "已暂停这个入口"
        if enabled { requestScan(after: 0.3) }
    }
    func removeFolder(_ folder: RecordingInboxFolder) {
        guard let index = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        let removed = folders.remove(at: index)
        let removedItemIDs = items.filter { $0.value.folderID == removed.id }.map(\.key)
        let removedPath = URL(fileURLWithPath: removed.path).standardizedFileURL.path
        for url in scopedURLs where url.standardizedFileURL.path == removedPath {
            url.stopAccessingSecurityScopedResource()
        }
        scopedURLs.removeAll { $0.standardizedFileURL.path == removedPath }
        items = items.filter { $0.value.folderID != removed.id }
        // 删掉入口也要消掉它留下的失败标记，否则同一内容在新入口会被当成旧失败。
        for id in removedItemIDs { failures.remove(id) }
        folderErrors[removed.id] = nil
        if activeFolderID == removed.id { activeFolderID = nil }
        status = "已移除入口：\(removed.voiceMemos ? "语音备忘录" : URL(fileURLWithPath: removed.path).lastPathComponent) · 原文件保留在原处"
        save(); refreshWatchers()
    }
    func retryFailures() {
        failures = []
        for id in Array(items.keys) where items[id]?.state != .processing {
            items[id]?.state = .retryScheduled; items[id]?.attempts = 0
            items[id]?.nextAttempt = now(); items[id]?.explanation = "已请求手动重试"
        }
        save(); status = "将在下一次检查重试未完成的素材"
        Task { await scan() }
    }
    /// 模型配置刚就绪时让等待中的素材立刻再试一次，而不是等满暂缓间隔。
    /// 只唤醒 attempts 为 0 的暂缓条目：真实瞬时失败至少重试过一次，提前唤醒会烧掉预算。
    func resumeDeferred() {
        guard started else { return }
        var changed = false
        for id in Array(items.keys) where items[id]?.state == .retryScheduled && items[id]?.attempts == 0 {
            items[id]?.nextAttempt = now(); changed = true
        }
        if changed { save(); Task { await scan() } }
    }
    func retry(_ id: String) {
        guard var item = items[id], item.state != .processing else { return }
        failures.remove(id)
        item.state = .retryScheduled; item.attempts = 0
        item.nextAttempt = now(); item.explanation = "已请求重试；复用已保存的音轨和转写进度"
        items[id] = item
        save(); Task { await scan() }
    }
    /// 启动对账：条目上保存的摘要可能早于文件最终内容（文件时间戳没变时扫描会直接跳过），
    /// 但 receipts 说明当前内容已经处理过；这类条目应退役，而不是永远停在列表里。
    private func reconcileProcessedItems() async {
        guard !receipts.isEmpty else { return }
        var changed = false
        for id in Array(items.keys) {
            guard let item = items[id], item.state != .processing, item.fileStamp != nil,
                  FileManager.default.fileExists(atPath: item.path) else { continue }
            let url = URL(fileURLWithPath: item.path)
            let digest = await Task.detached(priority: .utility) { () -> String? in
                do {
                    let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
                    var hash = SHA256()
                    while let data = try file.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
                    return Digest.hex(of: hash.finalize())
                } catch { return nil }
            }.value
            guard let digest, digest != id, receipts.contains(digest),
                  let current = items[id], current.state != .processing, current.folderID == item.folderID,
                  current.path == item.path, current.fileStamp == item.fileStamp,
                  current.updatedAt == item.updatedAt, current.nextAttempt == item.nextAttempt else { continue }
            items[id] = nil; failures.remove(id); changed = true
        }
        if changed { save() }
    }
    private func publishItems() {
        pendingItems = items.values.sorted { $0.updatedAt > $1.updatedAt }
    }
    func acknowledgeCompleted(_ id:String) {
        guard let item = items[id] else { return }
        recordProcessed(item)
        status = "已完成：\(URL(fileURLWithPath: item.path).lastPathComponent)"
        save()
    }
    func ignore(_ id: String) {
        guard let item = items[id], item.state != .processing else { return }
        recordProcessed(item)
        status = "不再处理：\(URL(fileURLWithPath: item.path).lastPathComponent) · 原件保留在原处"
        save()
    }
    private func recordProcessed(_ item: RecordingInboxItem) {
        receipts.insert(item.id); failures.remove(item.id); items[item.id] = nil
        // 同一文件先失败、重试后成功时，旧条目会留在入口里继续显示失败；一并清掉。
        // 同路径的其他在途条目仍由本批处理结果结算。
        for key in items.filter({ $0.value.folderID == item.folderID && $0.value.path == item.path && $0.value.state != .processing }).map(\.key) {
            items[key] = nil; failures.remove(key)
        }
        if let stamp = item.fileStamp, let index = folders.firstIndex(where: { $0.id == item.folderID }) {
            folders[index].baseline[item.path] = stamp
        }
    }
    private func finish(_ id: String, outcome: RecordingInboxOutcome) {
        // 无论条目是否还在，本次整理都已结束；扫描闸门必须释放，否则入口永久停摆。
        defer { activeFolderID = nil; save(); scheduleRetryWake() }
        guard var item = items[id] else { return }
        item.updatedAt = now(); item.nextAttempt = nil
        let name = URL(fileURLWithPath: item.path).lastPathComponent
        switch outcome {
        case .completed:
            recordProcessed(item)
            status = "已完成：\(name) · 等待下一份录音"
        case .retryableFailure(let explanation):
            item.explanation = explanation
            if item.attempts > 0, item.attempts <= retryDelays.count {
                item.state = .retryScheduled
                item.nextAttempt = now().addingTimeInterval(retryDelays[item.attempts - 1])
                status = "整理暂未完成，将有限自动重试；原件保留"
            } else {
                item.state = .needsAttention; failures.insert(id)
                status = "「\(name)」需要处理：\(explanation)"
                LocalNotice.post(title: "有录音需要处理", body: "「\(name)」\(explanation)")
            }
            items[id] = item
        case .deferred(let explanation):
            item.explanation = explanation
            item.attempts = max(0, item.attempts - 1)
            item.state = .retryScheduled
            item.nextAttempt = now().addingTimeInterval(retryDelays.first ?? 60)
            items[id] = item
            status = "「\(name)」暂缓：\(explanation)"
        case .needsAttention(let explanation):
            item.state = .needsAttention; item.explanation = explanation
            failures.insert(id); items[id] = item
            status = "「\(name)」需要处理：\(explanation)"
            LocalNotice.post(title: "有录音需要处理", body: "「\(name)」\(explanation)")
        }
    }
    func open(_ folder: RecordingInboxFolder) { NSWorkspace.shared.open(URL(fileURLWithPath: folder.path)) }
    func openPrivacySettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) }
    private func save() {
        if let data = try? JSONEncoder().encode(folders) { defaults.set(data, forKey: key) }
        defaults.set(Array(receipts), forKey: key + ".receipts")
        defaults.set(Array(failures), forKey: key + ".failures")
        if let data = try? JSONEncoder().encode(Array(items.values)) { defaults.set(data, forKey: key + ".pending") }
        publishItems()
    }
    nonisolated private static func readFiles(in directory: URL, voiceMemos: Bool) async throws -> [String: String] {
        try await Task.detached(priority: .utility) { try files(in: directory, voiceMemos: voiceMemos) }.value
    }
    nonisolated private static func files(in directory: URL, voiceMemos: Bool) throws -> [String: String] {
        let directory = voiceMemos && directory.lastPathComponent != "Recordings" ? directory.appendingPathComponent("Recordings") : directory
        // Explicitly check the protected directory: enumeration must not silently look empty.
        _ = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var result: [String: String] = [:]
        let extensions = voiceMemos ? ["m4a", "wav", "caf", "aac"] : ["m4a", "mp3", "wav", "aiff", "aif", "caf", "aac", "flac", "mp4", "mov", "m4v", "mkv"]
        var failure: Error?
        let iterator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles], errorHandler: { _, error in failure = error; return false })
        while let url = iterator?.nextObject() as? URL {
            // Voice Memos creates composedAsset previews inside subdirectories.
            // Only its original recording files at this level are input material.
            if voiceMemos && url.deletingLastPathComponent().standardizedFileURL != directory.standardizedFileURL { continue }
            guard extensions.contains(url.pathExtension.lowercased()) else { continue }
            result[url.path] = try fileStamp(url)
        }
        if let failure { throw failure }
        return result
    }
    nonisolated private static func fileStamp(_ url: URL) throws -> String? {
        let value = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        guard value.isRegularFile == true, let size = value.fileSize, size > 0, let modified = value.contentModificationDate else { return nil }
        return "\(size):\(modified.timeIntervalSince1970)"
    }
    func scan() async {
        guard !scanning else { rescanRequested = true; return }
        guard activeFolderID == nil else { requestScan(after: 10); return }
        rescanTask?.cancel(); rescanTask = nil
        scheduledScanDelay = nil
        rescanRequested = false
        scanning = true; defer { scanning = false }
        var unstable = false
        var blocked = false
        var waitingForCondition = 0
        if canProcess() { await resumeSaved() }
        var nextObserved: [String: String] = [:]
        var foundByFolder: [String: Set<String>] = [:]
        var batch: [RecordingInboxInput] = []
        for folder in folders where folder.enabled {
            do {
                let found = try await Self.readFiles(in: URL(fileURLWithPath: folder.path), voiceMemos: folder.voiceMemos)
                foundByFolder[folder.id] = Set(found.keys)
                let canProcessNow = canProcess()
                guard folders.contains(where: { $0.id == folder.id && $0.enabled && $0.path == folder.path }) else { continue }
                if folderErrors[folder.id] != nil { folderErrors[folder.id] = nil }
                for path in found.keys.sorted() {
                    let stamp = found[path]!
                    nextObserved[path] = stamp
                    guard folder.baseline[path] != stamp else { continue }
                    guard observed[path] == stamp else { unstable = true; continue }
                    guard canProcessNow else { blocked = true; waitingForCondition += 1; continue }
                    let url = URL(fileURLWithPath: path)
                    let digest: String
                    if let pending = items.values.first(where: { $0.folderID == folder.id && $0.path == path && $0.fileStamp == stamp }), receipts.contains(pending.id) {
                        // 只有已知处理完的条目才复用保存的摘要；其余按当前内容重新计算，
                        // 避免沿用一个文件早期版本留下的摘要。
                        digest = pending.id
                    } else if let cached = contentDigests[path], cached.stamp == stamp { digest = cached.digest }
                    else { digest = try await Task.detached(priority: .utility) {
                        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
                        var hash = SHA256()
                        while let data = try file.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
                        return Digest.hex(of: hash.finalize())
                    }.value
                        contentDigests[path] = (stamp, digest)
                    }
                    let currentStamp = try await Task.detached(priority: .utility) {
                        do { return try Self.fileStamp(url) }
                        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
                    }.value
                    guard currentStamp == stamp else { unstable = true; continue }
                    guard folders.contains(where: { $0.id == folder.id && $0.enabled && $0.path == folder.path }) else { continue }
                    guard canProcess() else { blocked = true; waitingForCondition += 1; continue }
                    if receipts.contains(digest) {
                        // 这个文件版本已经处理完：退役同路径上仍挂着的旧摘要条目，避免它们停在列表里。
                        for key in items.filter({ $0.value.folderID == folder.id && $0.value.path == path && $0.value.state != .processing && $0.key != digest }).map(\.key) {
                            items[key] = nil; failures.remove(key)
                        }
                        if let index = folders.firstIndex(where: { $0.id == folder.id }) {
                            folders[index].baseline[path] = stamp; save()
                        }
                        status = "已跳过处理过的录音：\(url.lastPathComponent)"
                        continue
                    }
                    if failures.contains(digest) {
                        if items[digest] == nil {
                            items[digest] = .init(id: digest, folderID: folder.id, path: path, state: .needsAttention, attempts: 0, explanation: "上次整理未完成，请手动重试", updatedAt: now(), fileStamp: stamp)
                            save()
                        } else if var moved = items[digest], moved.folderID == folder.id, moved.path != path,
                                  !FileManager.default.fileExists(atPath: moved.path) {
                            // 同一入口内文件被改名或移动：继续跟踪新路径，不当作跨入口。
                            moved.path = path; moved.fileStamp = stamp; items[digest] = moved
                            save()
                            status = "文件已移动或改名，继续跟踪：\(URL(fileURLWithPath: path).lastPathComponent)"
                        } else if let known = items[digest], known.folderID != folder.id {
                            status = "同一份录音在另一个入口未完成：\(URL(fileURLWithPath: known.path).lastPathComponent)；请到入口列表重试"
                        }
                        continue
                    }
                    if let pending = items[digest], pending.state != .retryScheduled || (pending.nextAttempt ?? .distantPast) > now() { continue }
                    // 新版本开始处理：同路径上旧摘要的条目已被取代，退役它们。
                    for key in items.filter({ $0.value.folderID == folder.id && $0.value.path == path && $0.value.state != .processing && $0.key != digest }).map(\.key) {
                        items[key] = nil; failures.remove(key)
                    }
                    let attempt = (items[digest]?.attempts ?? 0) + 1
                    items[digest] = .init(id: digest, folderID: folder.id, path: path, state: .processing, attempts: attempt, explanation: "正在整理", updatedAt: now(), fileStamp: stamp)
                    batch.append(.init(url:url,voiceMemos:folder.voiceMemos,digest:digest,inbox:folder.path))
                }
            } catch {
                guard folders.contains(where: { $0.id == folder.id && $0.enabled && $0.path == folder.path }) else { continue }
                // 目录读取失败时启用轮询：目录被系统重建或权限恢复后，无需用户重启应用。
                installPollingFallback()
                let ns = error as NSError
                let missing = ns.domain == NSCocoaErrorDomain && (ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError)
                let denied = (ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError)
                    || (ns.domain == NSPOSIXErrorDomain && ns.code == EACCES)
                let message: String
                if folder.voiceMemos {
                    if missing {
                        message = "找不到语音备忘录目录；它可能被系统重建或移动。请移除入口后重新连接。"
                    } else if denied {
                        message = "语音备忘录目录受 macOS 隐私权限保护，尚未接通。请在系统设置中允许 VoiceOS 读取后重试。"
                    } else {
                        message = "无法读取语音备忘录目录：" + error.localizedDescription
                    }
                } else {
                    message = "无法读取文件夹：" + error.localizedDescription
                }
                if folderErrors[folder.id] != message { folderErrors[folder.id] = message }
            }
        }
        observed = nextObserved
        var missingItemsChanged = false
        // 文件被移走或删除后，条目原本会永远停在「将在…自动重试」；放到「需要处理」里说清楚。
        // 只有路径真的不存在才算消失：写入中、被过滤的 0 字节文件与同步临时名都可能整轮缺席。
        for id in Array(items.keys) {
            guard var item = items[id], item.state != .processing,
                  let paths = foundByFolder[item.folderID], !paths.contains(item.path),
                  !FileManager.default.fileExists(atPath: item.path) else { continue }
            if item.state == .needsAttention, item.explanation.hasPrefix("入口里已找不到这份录音") { continue }
            item.state = .needsAttention; item.nextAttempt = nil
            item.explanation = "入口里已找不到这份录音（可能被移走或删除）；把文件放回后点「重试这份素材」"
            item.updatedAt = now()
            items[id] = item
            failures.insert(id)
            missingItemsChanged = true
            status = "「\(URL(fileURLWithPath: item.path).lastPathComponent)」已不在入口目录；等待放回或不再处理"
        }
        if missingItemsChanged && batch.isEmpty { save() }
        if blocked, waitingForCondition > 0 {
            status = "发现 \(waitingForCondition) 份新录音，等待处理条件：文本模型或本地转写就绪、另一段整理完成"
        }
        guard !batch.isEmpty else { scheduleFollowUp(unstable: unstable, blocked: blocked); return }
        activeFolderID = items[batch[0].digest]?.folderID
        status = "正在转写并判断 \(batch.count) 段录音的连续表达"
        save()
        let selected = batch
        await receive(selected) { [weak self] outcomes in
            guard let self else { return }
            for entry in selected { self.finish(entry.digest,outcome:outcomes[entry.digest] ?? .needsAttention("本段整理没有完成回执，原件保留")) }
            let enabledFolders = Set(self.folders.filter(\.enabled).map(\.id))
            if self.items.values.contains(where: {
                $0.state == .retryScheduled && enabledFolders.contains($0.folderID) &&
                ($0.nextAttempt ?? .distantPast) <= self.now()
            }) {
                self.requestScan(after: 0.5)
            }
        }
        scheduleFollowUp(unstable: unstable, blocked: blocked)
    }
}

@MainActor
private final class RecordingInboxDirectoryWatch {
    private var source: DispatchSourceFileSystemObject?
    private var onChange: (() -> Void)?

    init?(directory: URL, onChange: @escaping () -> Void) {
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        self.onChange = onChange
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete, .extend], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.onChange?() }
        }
        source.setCancelHandler { _ = close(descriptor) }
        self.source = source
        source.resume()
    }

    func cancel() {
        source?.cancel()
        source = nil
        onChange = nil
    }
}

struct RecordingInboxView: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject var inbox: RecordingInbox
    @ObservedObject var model: ControlCenter
    var embedded = false
    let dismiss: () -> Void
    @State private var folderPendingRemoval: RecordingInboxFolder?
    @State private var itemPendingIgnore: RecordingInboxItem?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
                WorkspaceHeading(eyebrow: "工具 · 收件箱", title: "自动接收录音",
                                 subtitle: "将自己的录音放入收件箱，或连接已同步到 Mac 的语音备忘录。")
                WorkspaceSettingsCard(title: "工作方式", subtitle: "接收与处理的规则") {
                    DisclosureGroup("查看接收与处理规则") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("VoiceOS 打开且 Mac 唤醒时，自动完成 Qwen 全长转写，由 AI 识别连续表达并合并理解，再整理观点、任务和提醒事项。").vosFont(WorkspaceText.body)
                            Text("只接收连接后新增或更新的素材；原文件保留。有变化时立即检查，文件连续两次检查不变后自动处理。同批录音先转写再判断分组；稍后到达的补录自动接续。音频在本机处理；连接这个入口后，新录音的文字会自动交给已配置的文本模型（云端）识别连续表达、整理观点与任务，随时可在材料里改为仅本机。")
                                .vosFont(WorkspaceText.body).foregroundStyle(palette.secondaryText)
                            Text(RecordingMediaInfo.personalRecordingLayout).vosFont(WorkspaceText.body).foregroundStyle(palette.secondaryText)
                        }.padding(.top, 8)
                    }
                    .vosFont(WorkspaceText.body)
                    .padding(.horizontal, WorkspaceMetrics.rowInset).padding(.vertical, WorkspaceMetrics.rowPadding)
                }
                WorkspaceSettingsCard(title: "接收位置", subtitle: "VoiceOS 收件箱与语音备忘录") {
                    HStack {
                        Button("启用 VoiceOS收件箱") { inbox.addDefaultInbox() }.buttonStyle(.workspacePrimary)
                        Button("其他文件夹…") { inbox.chooseFolder(voiceMemos: false) }.buttonStyle(.workspaceSecondary)
                        Button("连接语音备忘录…") { inbox.chooseFolder(voiceMemos: true) }.buttonStyle(.workspaceSecondary)
                    }
                    .padding(.horizontal, WorkspaceMetrics.rowInset).padding(.vertical, WorkspaceMetrics.rowPadding)
                    if !inbox.folders.isEmpty && (!model.speechConfigured || !model.modelConfigured) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("已连接；配置模型后开始处理新录音").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                            HStack {
                                if !model.speechConfigured { Button("配置本地 Qwen 转写…") { model.chooseLocalSpeech() }.buttonStyle(.workspaceSecondaryCompact) }
                                if !model.modelConfigured { Button("配置文本模型…") { model.chooseTextModel() }.buttonStyle(.workspaceSecondaryCompact) }
                            }
                        }
                        .padding(.horizontal, WorkspaceMetrics.rowInset).padding(.bottom, 12)
                    }
                    ForEach(inbox.folders) { folder in
                        WorkspaceSettingsRow(title: folder.voiceMemos ? "语音备忘录" : URL(fileURLWithPath: folder.path).lastPathComponent,
                                             subtitle: folder.path) {
                            HStack(spacing: 8) {
                                Toggle(folder.voiceMemos ? "语音备忘录" : URL(fileURLWithPath: folder.path).lastPathComponent,
                                       isOn: Binding(get: { inbox.folders.first(where: { $0.id == folder.id })?.enabled ?? false }, set: { inbox.setEnabled(folder, $0) }))
                                    .toggleStyle(.switch).labelsHidden()
                                    .accessibilityLabel(folder.voiceMemos ? "语音备忘录" : URL(fileURLWithPath: folder.path).lastPathComponent)
                                Button("打开文件夹") { inbox.open(folder) }.buttonStyle(.workspaceQuiet)
                                Button("移除入口", role: .destructive) { folderPendingRemoval = folder }.buttonStyle(.workspaceDestructive)
                            }
                        }
                        .textSelection(.enabled)
                        if let error = inbox.folderErrors[folder.id] {
                            WorkspaceNoticeText(message: error).padding(.horizontal, WorkspaceMetrics.rowInset).padding(.bottom, 8)
                        }
                    }
                    .alert("移除这个自动入口？", isPresented: Binding(get: { folderPendingRemoval != nil }, set: { if !$0 { folderPendingRemoval = nil } }), presenting: folderPendingRemoval) { folder in
                        Button("保留", role: .cancel) { folderPendingRemoval = nil }
                        Button("移除入口", role: .destructive) { inbox.removeFolder(folder); folderPendingRemoval = nil }
                    } message: { _ in
                        Text("移除入口不会删除原文件，只是不再自动接收这个文件夹的新录音。")
                    }
                    Text(inbox.status).vosFont(WorkspaceText.meta).textSelection(.enabled)
                        .padding(.horizontal, WorkspaceMetrics.rowInset).padding(.vertical, WorkspaceMetrics.rowPadding)
                }
                if !inbox.pendingItems.isEmpty {
                    WorkspaceSettingsCard(title: "需要处理", subtitle: "失败或已完成待确认的素材") {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(inbox.pendingItems.enumerated()), id: \.element.id) { index, item in
                                    VStack(alignment: .leading, spacing: 0) {
                                        if index > 0 { WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset) }
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(URL(fileURLWithPath: item.path).lastPathComponent).vosFont(WorkspaceText.rowTitle).lineLimit(1)
                                            if item.state == .processing {
                                                WorkspaceBadge(text: "正在整理 · 第 \(item.attempts) 次尝试", tone: .accent)
                                            } else if let next = item.nextAttempt {
                                                WorkspaceBadge(text: "将在 \(next.formatted(date: .abbreviated, time: .standard)) 自动重试 · 已尝试 \(item.attempts) 次")
                                            } else {
                                                WorkspaceBadge(text: "等待手动重试 · 已尝试 \(item.attempts) 次", tone: .warning)
                                            }
                                            Text(item.explanation).foregroundStyle(palette.secondaryText).textSelection(.enabled)
                                            if item.state != .processing {
                                                HStack(spacing: 8) {
                                                    Button("重试这份素材") { inbox.retry(item.id) }.buttonStyle(.workspaceSecondaryCompact)
                                                    Button("不再处理这份素材", role: .destructive) { itemPendingIgnore = item }.buttonStyle(.workspaceDestructive)
                                                }
                                            }
                                            if inbox.folders.first(where: { $0.id == item.folderID })?.enabled == false {
                                                Text("入口已暂停，恢复前不会自动重试").foregroundStyle(palette.secondaryText)
                                            }
                                        }.vosFont(WorkspaceText.meta)
                                        .padding(.horizontal, WorkspaceMetrics.rowInset).padding(.vertical, WorkspaceMetrics.rowPadding)
                                    }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .alert("不再处理这份素材？", isPresented: Binding(get: { itemPendingIgnore != nil }, set: { if !$0 { itemPendingIgnore = nil } }), presenting: itemPendingIgnore) { item in
                            Button("保留", role: .cancel) { itemPendingIgnore = nil }
                            Button("不再处理", role: .destructive) { inbox.ignore(item.id); itemPendingIgnore = nil }
                        } message: { item in
                            Text("“\(URL(fileURLWithPath: item.path).lastPathComponent)”不会再自动处理；原件保留在原处。")
                        }
                        .frame(height: 180)
                    }
                }
                if model.fullRecordingBusy { ProgressView(model.fullRecordingStatus).vosFont(WorkspaceText.meta) }
                WorkspaceSettingsCard(title: "手动检查", subtitle: "检查新素材，或重试未完成的素材") {
                    HStack {
                        Button("检查新素材") { Task { await inbox.scan() } }.buttonStyle(.workspaceSecondary).disabled(inbox.scanning)
                        Button("重试未完成素材") { inbox.retryFailures() }.buttonStyle(.workspaceSecondary).disabled(inbox.scanning)
                        if inbox.scanning {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("正在检查新素材…").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                            }
                        }
                        if inbox.voiceMemosNeedsPermission || inbox.folderErrors.values.contains(where: { $0.contains("隐私") }) { Button("打开系统隐私设置") { inbox.openPrivacySettings() }.buttonStyle(.workspaceSecondary) }
                        Spacer(); if !embedded { Button("完成", action: dismiss).buttonStyle(.workspaceSecondary).keyboardShortcut(.cancelAction) }
                    }
                    .padding(.horizontal, WorkspaceMetrics.rowInset).padding(.vertical, WorkspaceMetrics.rowPadding)
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(WorkspaceMetrics.contentPadding)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .frame(width: embedded ? nil : 700)
    }
}
