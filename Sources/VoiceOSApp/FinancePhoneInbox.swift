import Foundation
import VoiceOSCore

struct FinancePhoneItem: Identifiable, Equatable {
    let url: URL
    let date: Date
    let text: String?
    var id: String { url.lastPathComponent + "-" + String(Int(date.timeIntervalSince1970)) }
}

extension ControlCenter {
    func startFinanceInbox(root: URL) {
        // 独立库与测试库只看自己的目录，不能消费日常 iCloud 收件箱。
        let folder = root == LibraryLayout.defaultRoot
            ? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Mobile Documents/iCloud~is~workflow~my~workflows/Documents")
            : root.appendingPathComponent("FinanceInbox")
        financeInboxTask?.cancel()
        financeInboxTask = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.store != nil else { return }
                await self?.scanFinanceInbox(folder)
                try? await Task.sleep(for: .seconds(12))
            }
        }
    }

    private func scanFinanceInbox(_ folder: URL) async {
        do {
            let incoming = try await Task.detached(priority: .utility) {
                let fm = FileManager.default
                guard fm.fileExists(atPath: folder.path) else { return [FinancePhoneItem]() }
                let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey,
                    .contentModificationDateKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey]
                let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
                var items = [FinancePhoneItem]()
                for url in files where url.lastPathComponent.range(
                    of: #"^VoiceOS-[0-9]{9}\.(txt|png)$"#, options: .regularExpression) != nil {
                    let info = try url.resourceValues(forKeys: keys)
                    guard info.isSymbolicLink != true, info.isRegularFile == true,
                          let date = info.contentModificationDate, date <= Date() else { continue }
                    if info.ubiquitousItemDownloadingStatus == .notDownloaded {
                        try fm.startDownloadingUbiquitousItem(at: url)
                        continue
                    }
                    guard let size = info.fileSize, size > 0 else { continue }
                    var text: String?
                    if url.pathExtension == "txt" {
                        text = size < 8192 ? try? String(contentsOf: url, encoding: .utf8) : nil
                        if text == nil { text = "无法读取，请重新听写" }
                    }
                    items.append(FinancePhoneItem(url: url, date: date, text: text))
                }
                return items.sorted { $0.date < $1.date }
            }.value
            guard !Task.isCancelled else { return }
            var pending = [FinancePhoneItem]()
            for item in incoming {
                guard let text = item.text, !phonePending.contains(item) else {
                    pending.append(item)
                    continue
                }
                do {
                    try await recordExpense(text, at: item.date, id: item.id)
                    try archivePhoneItem(item)
                } catch { pending.append(item) }
            }
            if phonePending != pending { phonePending = pending }
            if !phoneIssue.isEmpty { phoneIssue = "" }
        } catch {
            phoneIssue = "手机记账同步失败，请检查 iCloud 快捷指令文件夹。"
        }
    }

    func archivePhoneItem(_ item: FinancePhoneItem) throws {
        let folder = item.url.deletingLastPathComponent().appendingPathComponent("VoiceOS 已处理")
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var destination = folder.appendingPathComponent(item.url.lastPathComponent)
        if fm.fileExists(atPath: destination.path) {
            destination = folder.appendingPathComponent(UUID().uuidString + "-" + item.url.lastPathComponent)
        }
        try fm.moveItem(at: item.url, to: destination)
        phonePending.removeAll { $0.id == item.id }
    }
}
