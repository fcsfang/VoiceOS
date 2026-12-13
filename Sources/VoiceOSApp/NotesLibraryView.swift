import SwiftUI
import VoiceOSCore

/// 笔记页：每个表达的最新一篇笔记，按原始素材时间倒序列出。材料页回答「我有
/// 什么材料」，主题页回答「我在关心什么」，笔记页回答「我整理出了什么」。
/// 点开任一篇都落到与首页、材料页相同的正文与阅读位置。
struct NotesLibraryView: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.vosTextScale) private var textScale
    @ObservedObject var model: ControlCenter
    @Binding var readingFilter: SourceReadingState?
    /// 打开纯笔记阅读页（文章本体），不是完整的材料页。
    let openNote: (String, String?) -> Void
    /// 去材料页看全部来源。
    var openMaterials: () -> Void = {}

    @State private var loadedNotes: [NoteLibraryRow]?
    @State private var query = ""
    @State private var previewedNoteID: String?
    @State private var queuedNote: NoteLibraryRow?
    @State private var selectedPending: Set<String> = []
    @State private var organizingSelected = false

    private var notes: [NoteLibraryRow] { loadedNotes ?? model.startupNoteRows ?? [] }

    private var pendingMaterials: [SourceRecord] {
        guard loadedNotes != nil else { return [] }
        let covered = Set(notes.flatMap { $0.expressionKey.split(separator: "|").map(String.init) })
        var seen = Set<String>()
        return model.records.filter { record in
            guard record.origin == "user", record.speaker == "user", !record.isArchived, !record.isTrashed,
                  record.feedbackKind == nil, !record.name.hasPrefix("行动反馈"), !covered.contains(record.id) else { return false }
            let ids = model.materialNoteMemberIDs(sourceID: record.id)
            let key = VoiceOSStore.materialNoteExpressionKey(ids)
            return model.materialNoteRows[key] == nil
                && MaterialNoteGating.unavailableReason(memberIDs: ids, catalog: model.sourcePageIndex.recordsByID) == nil
                && seen.insert(key).inserted
        }.sorted {
            let left = $0.expressedDate ?? ConversationReflectionFocus.date($0.createdAt) ?? .distantPast
            let right = $1.expressedDate ?? ConversationReflectionFocus.date($1.createdAt) ?? .distantPast
            return left > right
        }
    }

    private var filtered: [NoteLibraryRow] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return notes.filter { note in
            (readingFilter == nil || readingFilter == state(of: note))
                && (q.isEmpty || note.searchableText.localizedStandardContains(q))
        }
    }

    var body: some View {
        let pendingMaterials = term.isEmpty && readingFilter == nil ? self.pendingMaterials : []
        let filtered = self.filtered
        return LazyVStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 9) {
                Text("笔记").vosFont(WorkspaceText.pageTitle).accessibilityAddTraits(.isHeader)
                if !notes.isEmpty {
                    Text("\(filtered.count) 篇").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                }
                Spacer(minLength: 8)
                WorkspaceSearchField(text: $query, placeholder: "搜索笔记")
                    .frame(maxWidth: 200)
                    .accessibilityIdentifier("notes.search")
            }
            if !notes.isEmpty {
                Picker("按阅读状态筛选", selection: $readingFilter) {
                    Text("全部").tag(nil as SourceReadingState?)
                    ForEach(SourceReadingState.allCases, id: \.self) { state in
                        Text(state.noteLabel).tag(Optional(state))
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 300)
                .accessibilityIdentifier("notes.reading.filter")
            }
            if loadedNotes == nil && model.startupNoteRows == nil {
                ProgressView().controlSize(.small)
            } else if notes.isEmpty {
                Text("还没有整理出笔记。打开一份材料让它整理成笔记后，会出现在这里。")
                    .foregroundStyle(palette.secondaryText)
            } else if filtered.isEmpty {
                Text("没有匹配的笔记").foregroundStyle(palette.secondaryText)
            } else {
                let groups = Dictionary(grouping: filtered, by: \.day)
                ForEach(groups.keys.sorted { ($0 ?? .distantPast) > ($1 ?? .distantPast) }, id: \.self) { day in
                    let entries = groups[day] ?? []
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            if let day {
                                Text(day.formatted(.dateTime.day(.twoDigits)))
                                    .vosFont(22, weight: .medium, monospacedDigit: true)
                                Text(day.formatted(.dateTime.year().month(.abbreviated)))
                                    .vosFont(WorkspaceText.caption)
                                    .foregroundStyle(palette.secondaryText)
                            } else {
                                Text("日期未知").vosFont(WorkspaceText.meta)
                            }
                        }
                        .frame(width: 78 * vosLayoutScale(textScale), alignment: .leading)
                        .padding(.top, 12)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(day?.formatted(date: .long, time: .omitted) ?? "日期未知")
                        .accessibilityAddTraits(.isHeader)

                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(entries) { stored in
                                if stored.id != entries.first?.id {
                                    WorkspaceListDivider().padding(.horizontal, 18)
                                }
                                noteRow(stored)
                            }
                        }
                        .padding(.vertical, 4)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10))
                        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(palette.border) }
                    }
                }
            }
            if !pendingMaterials.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        WorkspaceSectionHeading("待整理成笔记", count: "\(pendingMaterials.count)")
                        Spacer(minLength: 8)
                        Button("全部材料", action: openMaterials)
                            .buttonStyle(.workspaceQuietCompact)
                    }
                    WorkspaceListDivider()
                    if !selectedPending.isEmpty {
                        HStack(spacing: 10) {
                            Text("已选 \(selectedPending.count) 份").vosFont(WorkspaceText.meta)
                            Button(organizingSelected ? "整理中…" : "整理成笔记（\(selectedPending.count) 份）") {
                                let records = pendingMaterials.filter { selectedPending.contains($0.id) }
                                organizingSelected = true
                                Task {
                                    await model.generateNotesSequentially(records)
                                    organizingSelected = false
                                    selectedPending = []
                                }
                            }
                            .buttonStyle(.workspaceSecondaryCompact)
                            .disabled(organizingSelected)
                            Button("取消选择") { selectedPending = [] }.buttonStyle(.workspaceQuietCompact)
                            Spacer(minLength: 0)
                        }
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(pendingMaterials.prefix(12).enumerated()), id: \.element.id) { index, record in
                            if index > 0 { WorkspaceListDivider() }
                            HStack(spacing: 8) {
                                Button {
                                    if selectedPending.contains(record.id) { selectedPending.remove(record.id) }
                                    else { selectedPending.insert(record.id) }
                                } label: {
                                    Image(systemName: selectedPending.contains(record.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedPending.contains(record.id) ? palette.accent : palette.tertiaryText)
                                        .padding(4).contentShape(Rectangle()).workspaceHoverHighlight()
                                }
                                .buttonStyle(.plain)
                                .help(selectedPending.contains(record.id) ? "取消选择" : "选择这份材料")
                                .accessibilityLabel(selectedPending.contains(record.id) ? "取消选择" : "选择这份材料")
                            Button { openNote(record.id, nil) } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text(record.displayTitle)
                                        .vosFont(WorkspaceText.meta)
                                        .foregroundStyle(palette.text)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 8)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                                .padding(.horizontal, 6)
                                .contentShape(Rectangle()).workspaceHoverHighlight()
                            }
                            .buttonStyle(.plain)
                            .help("打开并整理成笔记")
                            .accessibilityIdentifier("notes.pending.row")
                            }
                        }
                    }
                    if pendingMaterials.count > 12 {
                        Button("还有 \(pendingMaterials.count - 12) 条，去材料页", action: openMaterials)
                            .buttonStyle(.workspaceQuietCompact)
                    }
                }
            }
        }
        .task(id: NoteLibraryLoadKey(ready: model.workspaceLoaded, records: model.recordsRevision,
                                     notes: model.materialNotesRevision)) {
            guard model.workspaceLoaded, let store = model.store else { return }
            let rows = try? await store.noteLibraryRows(sources: model.sourcePageIndex.recordsByID)
            if !Task.isCancelled, let rows {
                loadedNotes = rows
                model.startupNoteRows = nil
            }
        }
        .onChange(of: model.workspaceLoaded) { _, ready in
            guard ready, let queuedNote else { return }
            self.queuedNote = nil
            open(queuedNote)
        }
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func noteRow(_ stored: NoteLibraryRow) -> some View {
        let summary = stored.preview.flatMap { $0 == stored.title ? nil : $0 }
        return Button { open(stored) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(highlight(stored.title)).vosFont(WorkspaceText.rowTitle.size, weight: .medium)
                        .foregroundStyle(palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(state(of: stored).noteLabel)
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(state(of: stored) == .reading ? palette.accent : palette.secondaryText)
                        .fixedSize()
                }
                if let excerpt = searchExcerpt(for: stored) {
                    Text(highlight(excerpt)).vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText).lineLimit(2)
                } else if let summary {
                    Text(summary).vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                        .frame(maxWidth: 420 * vosLayoutScale(textScale), alignment: .leading)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 18).padding(.vertical, 15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle()).workspaceHoverHighlight()
        }
        .buttonStyle(.plain)
        .help(summary ?? stored.title)
        .contextMenu {
            stateActions(stored)
            if summary != nil {
                Divider()
                Button("预览摘要") { previewedNoteID = stored.id }
            }
        }
        .accessibilityActions {
            stateActions(stored)
            if summary != nil {
                Button("预览摘要") { previewedNoteID = stored.id }
            }
        }
        .popover(isPresented: Binding(
            get: { previewedNoteID == stored.id },
            set: { if !$0, previewedNoteID == stored.id { previewedNoteID = nil } }
        )) {
            VStack(alignment: .leading, spacing: 12) {
                Text(stored.title).vosFont(WorkspaceText.rowTitle)
                    .accessibilityAddTraits(.isHeader)
                if let summary {
                    Text(summary).vosFont(WorkspaceText.body)
                        .foregroundStyle(palette.secondaryText)
                        .textSelection(.enabled)
                }
                Button("打开笔记") {
                    previewedNoteID = nil
                    open(stored)
                }
                .buttonStyle(.workspaceSecondaryCompact)
            }
            .padding(18)
            .frame(width: 340, alignment: .leading)
        }
        .accessibilityIdentifier("notes.row")
    }

    private func searchExcerpt(for row: NoteLibraryRow) -> String? {
        guard !term.isEmpty, row.title.localizedStandardRange(of: term) == nil,
              let match = row.searchableText.localizedStandardRange(of: term) else { return nil }
        let left = row.searchableText[..<match.lowerBound].suffix(14)
        let right = row.searchableText[match.upperBound...].prefix(64)
        let prefix = left.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? ""
        return String(prefix) + String(row.searchableText[match]) + String(right.prefix { !$0.isNewline })
    }

    private func state(of note: NoteLibraryRow) -> SourceReadingState {
        model.noteReadingStates[note.expressionKey] ?? .unread
    }

    @ViewBuilder private func stateActions(_ note: NoteLibraryRow) -> some View {
        ForEach(SourceReadingState.allCases.filter { $0 != state(of: note) }, id: \.self) { state in
            Button("标为" + state.noteLabel) {
                Task { await model.setNoteReading(note.expressionKey, state: state) }
            }
        }
    }

    private func highlight(_ value: String) -> AttributedString {
        var text = AttributedString(value)
        if !term.isEmpty, let match = value.localizedStandardRange(of: term),
           let range = Range(match, in: text) {
            text[range].inlinePresentationIntent = .stronglyEmphasized
            text[range].underlineStyle = .single
        }
        return text
    }

    private func open(_ stored: NoteLibraryRow) {
        guard model.workspaceLoaded else {
            queuedNote = stored
            return
        }
        let ids = stored.expressionKey.split(separator: "|").map(String.init)
        let index = model.sourcePageIndex
        for id in ids {
            if let expression = index.expression(for: id),
               VoiceOSStore.materialNoteExpressionKey(expression.sourceIDs + Array((expression.externalVersions ?? [:]).keys)) == stored.expressionKey,
               let personalID = expression.sourceIDs.first {
                openNote(personalID, stored.expressionKey)
                return
            }
        }
        if let id = ids.first(where: { index.recordsByID[$0]?.origin == "user" }) ?? ids.first {
            openNote(id, stored.expressionKey)
        }
    }
}

private struct NoteLibraryLoadKey: Equatable {
    let ready: Bool
    let records: Int
    let notes: Int
}

struct NoteLibraryRow: Identifiable, Sendable {
    let id: String
    let expressionKey: String
    let title: String
    let preview: String?
    let sourceDate: Date?
    var day: Date? { sourceDate.map { Calendar.current.startOfDay(for: $0) } }
    let searchableText: String
}

extension VoiceOSStore {
    /// Read saved notes before startup recovery and reuse the same ordering on refresh.
    func noteLibraryRows(sources: [String: SourceRecord]? = nil) throws -> [NoteLibraryRow] {
        let notes = try recentMaterialNotes(limit: nil).map { stored in
            (stored, stored.expressionKey.split(separator: "|").map(String.init))
        }
        let catalog = try sources ?? Dictionary(
            sourceRecords(ids: Array(Set(notes.flatMap { $0.1 }))).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return notes.compactMap { stored, ids in
            let members = ids.compactMap { catalog[$0] }
            guard !members.contains(where: \.isTrashed) else { return nil }
            let personal = members.filter { $0.origin == "user" }
            // Multi-part notes belong to the start of the user's material, even
            // when the expression also references an older external source.
            let sourceDate = (personal.isEmpty ? members : personal).compactMap {
                $0.expressedDate ?? ConversationReflectionFocus.date($0.createdAt)
            }.min()
            return NoteLibraryRow(id: stored.id, expressionKey: stored.expressionKey,
                           title: MaterialNoteHomeText.title(stored.note) ?? "未命名笔记",
                           preview: MaterialNoteHomeText.preview(stored.note),
                           sourceDate: sourceDate,
                           searchableText: stored.note.searchableText)
        }.sorted {
            ($0.sourceDate ?? .distantPast) > ($1.sourceDate ?? .distantPast)
        }
    }
}


/// 首页与笔记页共用的标题与预览文本：lead 优先，其次第一个文字块的首句，
/// 截断到 80 字；笔记板（v6）与旧 sections 都能取。
enum MaterialNoteHomeText {
    static func title(_ note: MaterialNote) -> String? {
        let title = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    static func preview(_ note: MaterialNote) -> String? {
        if let lead = note.lead {
            let text = flattened(lead)
            if !text.isEmpty { return text }
        }
        for section in note.sections {
            for paragraph in section.paragraphs {
                let text = flattened(paragraph.text)
                if !text.isEmpty { return excerpt(text) }
            }
        }
        // 笔记板（v6）：预览取第一个文字块的正文。
        for block in NoteBoardAdapting.blocks(for: note) where block.kind == "text" {
            for paragraph in block.paragraphs ?? [] {
                let text = flattened(paragraph.text)
                if !text.isEmpty { return excerpt(text) }
            }
        }
        return nil
    }

    private static let excerptLength = 80
    private static let sentenceEndings: Set<Character> = ["。", "！", "？", "!", "?", "…"]

    private static func flattened(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func excerpt(_ text: String) -> String {
        if let ending = text.firstIndex(where: { sentenceEndings.contains($0) }),
           text.distance(from: text.startIndex, to: ending) < excerptLength {
            var end = text.index(after: ending)
            while end < text.endIndex, text[end] == "…" { end = text.index(after: end) }
            return String(text[..<end])
        }
        guard text.count > excerptLength else { return text }
        return String(text.prefix(excerptLength)) + "…"
    }
}


extension SourceReadingState {
    var noteLabel: String {
        switch self {
        case .unread: "未读"
        case .reading: "在读"
        case .read: "已读"
        }
    }
}
