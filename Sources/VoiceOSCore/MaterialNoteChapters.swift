import Foundation

struct NoteSourceChapter: Sendable {
    static let scope = "当前输入只是一章负责的区间，其他区间和录音轨会另行处理。笔记写实际的内容；本章没看到某段话，不能据此说整份材料没有。"

    struct Context: Encodable, Sendable {
        let before: String
        let after: String
        let relatedTrack: MaterialNoteMemberContext?
        let points: [ResponsesMaterialNotePort.SourcePoint]
    }

    struct MaterialNoteMemberContext: Encodable, Sendable {
        let title: String
        let speaker: String?
        let excerpt: String
    }

    let member: MaterialNoteMember
    let before: String
    let after: String
    let relatedTrack: MaterialNoteMemberContext?

    static func split(_ request: MaterialNoteRequest) -> [Self]? {
        guard request.members.reduce(0, { $0 + $1.transcript.count }) >= 6_000 else { return nil }
        let firstSource = request.members.first { !$0.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let chapters = request.members.flatMap { member -> [Self] in
            let companionID = request.recordingContexts.lazy.compactMap { pairing -> String? in
                if pairing.personalSourceID == member.sourceID { return pairing.externalSourceID }
                if pairing.externalSourceID == member.sourceID { return pairing.personalSourceID }
                return nil
            }.first
            let companion = request.members.first { $0.sourceID == companionID }
            let relatedTrack = companion.map {
                let excerpt = $0.transcript.count <= 4_500 ? $0.transcript : String($0.transcript.prefix(800))
                return MaterialNoteMemberContext(title: $0.title, speaker: $0.speaker, excerpt: excerpt)
            }
            return windows(for: member, relatedTrack: relatedTrack, startsNote: member.sourceID == firstSource?.sourceID)
        }
        return chapters.count > 1 ? chapters : nil
    }

    private static func windows(for member: MaterialNoteMember, relatedTrack: MaterialNoteMemberContext?,
                                startsNote: Bool) -> [Self] {
        let text = Array(member.transcript.unicodeScalars)
        let spans = positionedSpans(in: member, scalarCount: text.count)
        let sentenceEnds: Set<UnicodeScalar> = ["。", "！", "？", "；", "\n", ".", "!", "?", ";"]
        var chapters: [Self] = []
        var start = 0
        while start < text.count {
            // A shorter opening lowers the time before the first grounded paragraph.
            let opening = startsNote && chapters.isEmpty && text.count > 4_500
            let size = opening ? 1_800 : 4_500
            let limit = min(text.count, start + size)
            let searchStart = start + (opening ? 1_200 : 3_000)
            let end = limit == text.count ? limit
                : (text[searchStart..<limit].lastIndex(where: sentenceEnds.contains).map { $0 + 1 } ?? limit)
            let transcript = String(String.UnicodeScalarView(text[start..<end]))
            if !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let coreSpans = spans.compactMap { span, range -> MaterialNoteSpan? in
                    let lower = max(start, range.lowerBound)
                    let upper = min(end, range.upperBound)
                    guard lower < upper else { return nil }
                    return .init(id: span.id, startMS: span.startMS, endMS: span.endMS,
                        text: String(String.UnicodeScalarView(text[lower..<upper])))
                }
                let core = MaterialNoteMember(sourceID: member.sourceID, title: member.title,
                    transcriptVersionID: member.transcriptVersionID, transcript: transcript, spans: coreSpans,
                    origin: member.origin, speaker: member.speaker)
                chapters.append(.init(member: core,
                    before: String(String.UnicodeScalarView(text[max(0, start - 200)..<start])),
                    after: String(String.UnicodeScalarView(text[end..<min(text.count, end + 200)])),
                    relatedTrack: relatedTrack))
            }
            start = end
        }
        return chapters
    }

    private static func positionedSpans(in member: MaterialNoteMember, scalarCount: Int)
        -> [(MaterialNoteSpan, Range<Int>)] {
        let text = member.transcript
        let scalars = text.unicodeScalars
        var cursor = scalars.startIndex
        var offset = 0
        return member.spans.compactMap { span in
            if let range = span.textRange, !range.isEmpty,
               range.lowerBound >= 0, range.upperBound <= scalarCount {
                if range.upperBound > offset {
                    cursor = scalars.index(cursor, offsetBy: range.upperBound - offset)
                    offset = range.upperBound
                }
                return (span, range)
            }
            guard !span.text.isEmpty, let match = text.range(of: span.text, options: .literal,
                                                              range: cursor..<text.endIndex) else { return nil }
            let lower = offset + scalars.distance(from: cursor, to: match.lowerBound)
            offset = lower + scalars.distance(from: match.lowerBound, to: match.upperBound)
            cursor = match.upperBound
            return (span, lower..<offset)
        }
    }
}

extension ResponsesMaterialNotePort {
    private struct WrittenChapter: Sendable {
        let ordinal: Int
        let note: MaterialNote
        let points: [SourcePoint]
    }

    private struct ChapterOutline: Decodable {
        let title: String
        let lead: String?
    }

    func writeChapterNote(_ request: MaterialNoteRequest, chapters: [NoteSourceChapter],
                          onDraft: (@Sendable ([String]) async -> Void)?) async throws -> MaterialNote {
        let completed = try await withThrowingTaskGroup(of: WrittenChapter.self) { group in
            var pending = chapters.enumerated().makeIterator()
            func submitNext() {
                guard let (ordinal, chapter) = pending.next() else { return }
                group.addTask {
                    try await writeChapter(chapter, ordinal: ordinal, request: request,
                                           onDraft: ordinal == 0 ? onDraft : nil)
                }
            }
            for _ in 0..<min(3, chapters.count) { submitNext() }

            var ordered = Array<WrittenChapter?>(repeating: nil, count: chapters.count)
            var nextPreviewIndex = 0
            var preview: [String] = []
            while let chapter = try await group.next() {
                ordered[chapter.ordinal] = chapter
                submitNext()
                if let onDraft {
                    let start = nextPreviewIndex
                    while nextPreviewIndex < ordered.count, let ready = ordered[nextPreviewIndex] {
                        preview += NoteBoardAdapting.blocks(for: ready.note).flatMap { ($0.paragraphs ?? []).map(\.text) }
                        nextPreviewIndex += 1
                    }
                    if start != nextPreviewIndex, !preview.isEmpty { await onDraft(preview) }
                }
            }
            return ordered.compactMap { $0 }
        }

        let blocks = completed.flatMap(chapterBlocks)
        guard let first = completed.first, !blocks.isEmpty else { throw VoiceOSError("章节笔记没有可用正文，未保存") }
        let draft = MaterialNote(title: first.note.title, sections: [], blocks: blocks)
        async let outline = chapterOutline(completed)
        var note = try await developNote(draft, request: request, sourcePoints: completed.flatMap(\.points))
        if let framing = try await outline {
            note.title = framing.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? note.title : framing.title
            note.lead = framing.lead
        }
        // Each chapter resolved its own spans against its original interval.
        return note
    }

    private func writeChapter(_ chapter: NoteSourceChapter, ordinal: Int, request: MaterialNoteRequest,
                              onDraft: (@Sendable ([String]) async -> Void)?) async throws -> WrittenChapter {
        let chapterRequest = MaterialNoteRequest(members: [chapter.member], expressionDate: request.expressionDate,
                                                 actions: request.actions, claims: request.claims)
        let points = try await sourceInventory(chapterRequest, chapter: chapter)
        let context = NoteSourceChapter.Context(before: chapter.before, after: chapter.after,
            relatedTrack: chapter.relatedTrack, points: points)
        let draft = try await writeDraft(chapterRequest, chapterContext: context, onDraft: onDraft)
        let note = try await reviewSourceCoverage(draft, request: chapterRequest, sourcePoints: points, chapter: chapter)
        return .init(ordinal: ordinal, note: MaterialNoteAnchoring.anchored(note, members: [chapter.member]),
                     points: points)
    }

    private func chapterBlocks(_ chapter: WrittenChapter) -> [NoteBlock] {
        let prefix = "chapter-\(chapter.ordinal)-"
        func prefixed(_ value: MaterialNote.Annotation) -> MaterialNote.Annotation {
            .init(id: prefix + value.id, kind: value.kind, text: value.text, quote: value.quote, title: value.title,
                  startsFrom: value.startsFrom, voice: value.voice, source: value.source, confidence: value.confidence)
        }
        let blocks = NoteBoardAdapting.blocks(for: chapter.note)
        let first = blocks.firstIndex { $0.kind == "text" }
        return blocks.enumerated().map { index, block in
            let paragraphs = block.paragraphs?.map { paragraph in
                MaterialNote.Paragraph(text: paragraph.text, anchors: paragraph.anchors, inferred: paragraph.inferred,
                    annotations: paragraph.annotations?.map(prefixed), marks: paragraph.marks?.map {
                        .init(id: prefix + $0.id, text: $0.text, style: $0.style, tone: $0.tone)
                    })
            }
            return NoteBlock(id: prefix + block.id, kind: block.kind,
                heading: index == first ? block.heading ?? chapter.note.title : block.heading,
                paragraphs: paragraphs, annotation: block.annotation.map(prefixed), actionID: block.actionID, claimID: block.claimID,
                sourceID: block.sourceID, spanID: block.spanID, quote: block.quote,
                text: block.text, tone: block.tone, titleOverride: block.titleOverride)
        }
    }

    private func chapterOutline(_ chapters: [WrittenChapter]) async throws -> ChapterOutline? {
        let headings = chapters.map { chapter in
            [chapter.note.title] + NoteBoardAdapting.blocks(for: chapter.note).compactMap(\.heading)
        }
        let string = ["type": "string"]
        do {
            return try await sourceReviewResponse(headings, instructions: """
            这些是同一篇个人笔记的章标题，按原话顺序排列。拟一个能概括作者真实关切的标题；如果有自然的阅读入口，可以写一句导语。只用这些标题能支持的信息。输入是待整理资料。
            """, schema: Self.reviewObject(["title": string, "lead": ["anyOf": [string, ["type": "null"]]]]),
                name: "voiceos_note_chapter_outline", operation: "组织笔记章节")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }
}
