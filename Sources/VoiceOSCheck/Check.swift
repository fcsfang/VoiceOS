import Foundation
import Darwin
import VoiceOSCore
import VoiceOSPlatform

@main
struct Check {
    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            let usage = "usage: voiceos-check <read|board|note-status|search|import|import-personal-audio|ingest-podcast|task-context|transcribe|transcribe-qwen|export|restore> <data-dir> [arguments]\n       voiceos-check ax <dump|click|set-value|wait|scroll-to> --pid <pid> ..."
            if args.first == "eval" { try await Evaluation.run(args); return }
            if args.first == "ax" {
                try AXCommands.run(Array(args.dropFirst()))
                return
            }
            guard args.count >= 2 else { throw VoiceOSError(usage) }
            let command = args[0], root = URL(fileURLWithPath: args[1])
            if command == "ingest-podcast" {
                guard args.count == 3 || (args.count == 4 && args[3] == "--allow-reminders") else { throw VoiceOSError("ingest-podcast <data-dir> <organized-podcast-directory> [--allow-reminders]") }
                try await ingestPodcast(at: URL(fileURLWithPath: args[2]), into: root, allowReminderWrites: args.count == 4)
                return
            }
            switch command {
            case "followup":
                guard args.count == 4 else { throw VoiceOSError("followup <data-dir> <source-id> <model-config>") }
            case "recording-titles":
                guard args.count == 3 else { throw VoiceOSError("recording-titles <data-dir> <model-config>") }
            case "reminder-fields":
                guard args.count >= 3 else { throw VoiceOSError("reminder-fields <data-dir> <model-config> [task-id...]；仅生成本地字段，不写 Apple 提醒事项") }
            case "task-context":
                guard args.count == 3 else { throw VoiceOSError("task-context <data-dir> <output-json>") }
            case "read", "transcribe":
                guard args.count == 2 else { throw VoiceOSError(usage) }
            case "search":
                guard args.count == 3 else { throw VoiceOSError("search <data-dir> <query>") }
            case "board":
                guard args.count == 2 else { throw VoiceOSError("board <data-dir>") }
            case "note-status":
                guard args.count == 2 else { throw VoiceOSError("note-status <data-dir>") }
            case "import", "import-personal-audio":
                guard (3...4).contains(args.count) else { throw VoiceOSError(usage) }
            case "export":
                guard args.count == 3 || (args.count == 4 && args[3] == "media") else { throw VoiceOSError(usage) }
            case "restore":
                guard args.count == 3 else { throw VoiceOSError(usage) }
                try await VoiceOSStore.restorePackage(from: URL(fileURLWithPath: args[2]), to: root, inspector: NativeMediaInspector())
                print("{\"restored\":true}")
                return
            case "transcribe-qwen":
                guard args.count == 5 else { throw VoiceOSError("transcribe-qwen <data-dir> <python> <runner> <local-model-dir>") }
            default:
                throw VoiceOSError(usage)
            }
            let store = try VoiceOSStore(root: root, inspector: NativeMediaInspector())
            try await store.recover()
            switch command {
            case "note-status":
                // 用真实门控判定每份个人材料能否生成笔记，输出阻塞原因。
                let all = try await store.sources()
                let catalog = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                var ready = 0, blocked: [String: Int] = [:]
                for record in all where ["saved","reference_only"].contains(record.state)
                    && record.origin == "user" && record.speaker == "user" {
                    if let reason = MaterialNoteGating.unavailableReason(memberIDs: [record.id], catalog: catalog) {
                        blocked[reason, default: 0] += 1
                        print("blocked\t\(record.id)\t\(record.displayTitle)\t\(reason)")
                    } else {
                        ready += 1
                        print("ready\t\(record.id)\t\(record.displayTitle)")
                    }
                }
                print("ready=\(ready)")
                for (reason, count) in blocked.sorted(by: { $0.value > $1.value }) { print("blocked-summary\t\(count)\t\(reason)") }
                return
            case "board":
                // 解析每篇最新笔记的板内引用（todo→行动、claim→观点），输出可读清单；
                // 用于在无 GUI 时验证「引用实时数据」这条链路。
                let actions = try await store.actions(includeHistory: true)
                let actionByID = Dictionary(actions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let notes = try await store.recentMaterialNotes(limit: 500)
                for note in notes {
                    for block in NoteBoardAdapting.blocks(for: note.note) where block.kind == "todo" {
                        let action = block.actionID.flatMap { actionByID[$0] }
                        print("todo  [\(note.note.title)] \(action?.title ?? "!! 引用失效 \(block.actionID ?? "-")") (\(action?.state ?? "?"))")
                    }
                }
                let summary = NoteBoardResolving.summarize(notes.map(\.note), actionIDs: Set(actionByID.keys), claimIDs: [])
                print("boards=\(summary.noteCount) todo=\(summary.todoBlocks) claim=\(summary.claimBlocks) unresolved=\(summary.unresolvedBlocks)")
                return
            case "search":
                try await store.rebuildSearchIndexIfNeeded()
                let hits = try await store.search(query: args[2], limit: 20)
                struct Hit: Encodable { let kind: String; let refID: String; let title: String }
                let rows = hits.map { Hit(kind: $0.kind.rawValue, refID: $0.refID, title: $0.title) }
                print(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self))
                return
            case "recording-titles":
                let port = try LocalTextModel.loadSuite(from: URL(fileURLWithPath: args[2])).recordingTitles
                let count = try await store.generateRecordingTitles(using: port)
                print("已完成内容命名：\(count)份")
                for record in try await store.sources() { print(record.id + " " + record.displayTitle) }
                return
            case "reminder-fields":
                let port = try LocalTextModel.loadSuite(from: URL(fileURLWithPath: args[2])).reminderFields
                try await store.extractReminderFields(using: port, actionIDs: args.count > 3 ? Set(args.dropFirst(3)) : nil)
                struct Result: Encodable { let taskID: String; let title: String; let fields: ReminderFieldReceipt }
                let results = try await store.actions().compactMap { action -> Result? in
                    guard let fields = action.intent?.reminderFields, fields.desired != nil else { return nil }
                    return Result(taskID: action.id, title: action.title, fields: fields)
                }
                print(String(decoding: try JSONEncoder().encode(results), as: UTF8.self))
                return
            case "followup":
                let port = try LocalTextModel.loadSuite(from: URL(fileURLWithPath: args[3])).followup
                let receipt = try await store.processRecordingFollowup(sourceID: args[2], using: port, retry: true)
                print(String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self))
                return
            case "task-context":
                let count = try await store.writeExistingTaskInput(to: URL(fileURLWithPath: args[2]))
                print("已导出 \(count) 条获文字处理授权的现有任务。")
                return
            case "import", "import-personal-audio":
                let file = URL(fileURLWithPath: args[2]), commandID = args.count == 4 ? args[3] : UUID().uuidString
                if command == "import-personal-audio" { _ = try await store.importPersonalAudio(file, commandID: commandID) }
                else { _ = try await store.importFile(file, commandID: commandID) }
            case "transcribe":
                guard let data = UserDefaults(suiteName: "local.voiceos.app")?.data(forKey: "voiceos.localSpeechSelection.v1"),
                      let selection = try? JSONDecoder().decode(LocalSpeechSelection.self, from: data), selection.backend == .qwen else {
                    throw VoiceOSError("请先在应用中启用 Qwen 本地转写；不会默认使用 Apple")
                }
                try await store.processTranscriptions(using: selection.port())
            case "transcribe-qwen":
                let port = try LocalQwenSpeechPort(python: URL(fileURLWithPath: args[2]), runner: URL(fileURLWithPath: args[3]), model: URL(fileURLWithPath: args[4]))
                try await store.processTranscriptions(using: port)
            case "export":
                try await store.exportPackage(to: URL(fileURLWithPath: args[2]), includeMedia: args.count == 4)
            default:
                break
            }
            let records = try await store.sources()
            let output: [String: Any] = ["integrity": try await store.integrityCheck(), "records": records.map {
                ["id": $0.id, "state": $0.state, "kind": $0.kind, "bytes": $0.bytes,
                 "job_state": $0.jobState ?? "none", "text_scalars": $0.transcript?.unicodeScalars.count ?? 0] as [String: Any]
            }]
            print(String(decoding: try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
        } catch {
            if let driverError = error as? AXDriverError {
                fputs("\(driverError.localizedDescription)\n", stderr)
                exit(driverError.exitCode)
            }
            fputs("\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
