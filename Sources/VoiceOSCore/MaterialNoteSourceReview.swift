import Foundation

extension ResponsesMaterialNotePort {
    private struct ReviewSource: Encodable {
        let sourceID: String
        let title: String
        let origin: String?
        let speaker: String?
        let transcript: String

        init(_ member: MaterialNoteMember) {
            self.init(member, sourceID: member.sourceID)
        }

        init(_ member: MaterialNoteMember, sourceID: String) {
            self.sourceID = sourceID
            title = member.title
            origin = member.origin
            speaker = member.speaker
            transcript = member.transcript
        }
    }

    private struct SourceInput: Encodable {
        let sources: [ReviewSource]
        let recordingContexts: [NoteInput.RecordingPair]
    }

    struct SourceQuote: Codable, Hashable, Sendable {
        let sourceID: String
        let quote: String
    }

    struct SourcePoint: Codable, Sendable {
        let point: String
        let quotes: [SourceQuote]
    }

    private struct InventoryOutput: Decodable { let points: [SourcePoint] }

    private struct ReviewInput: Encodable {
        struct IndexedPoint: Encodable {
            let index: Int
            let point: SourcePoint
        }
        let sourcePoints: [IndexedPoint]
        let draft: MaterialNote
        let actions: [NoteInput.ActionRef]
        let claims: [NoteInput.ClaimRef]
    }

    private struct Supplement: Codable {
        let blockID: String
        let afterParagraph: Int?
        var text: String
        let pointIndices: [Int]
    }

    private struct ReadingEdit: Decodable {
        let blockID: String
        let afterParagraph: Int
        let text: String
    }

    private struct ReviewOutput: Decodable { let supplements: [Supplement] }
    private struct ReadingVisual: Decodable {
        let blockID: String
        let afterParagraph: Int
        let kind: String
        let title: String
        let items: [NoteVisual.Item]

        var visual: NoteVisual? {
            guard let kind = NoteVisual.Kind(rawValue: kind) else { return nil }
            let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let items = items.map { item in
                NoteVisual.Item(label: item.label.trimmingCharacters(in: .whitespacesAndNewlines),
                                detail: item.detail.trimmingCharacters(in: .whitespacesAndNewlines),
                                connection: item.connection?.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            guard !title.isEmpty, items.count >= 2,
                  items.allSatisfy({ !$0.label.isEmpty && !$0.detail.isEmpty }) else { return nil }
            return .init(kind: kind, title: title, items: items)
        }
    }

    private struct ReadingOutput: Decodable {
        let additions: [ReadingEdit]
        let visuals: [ReadingVisual]

        private enum CodingKeys: String, CodingKey { case additions, visuals }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            additions = (try? values.decode([ReadingEdit].self, forKey: .additions)) ?? []
            var decoded: [ReadingVisual] = []
            if var elements = try? values.nestedUnkeyedContainer(forKey: .visuals) {
                while !elements.isAtEnd, let element = try? elements.superDecoder() {
                    if let visual = try? ReadingVisual(from: element) { decoded.append(visual) }
                }
            }
            visuals = decoded
        }
    }

    private struct VerificationInput: Encodable {
        struct Candidate: Encodable {
            let index: Int
            var supplement: Supplement
            let quotes: [SourceQuote]

            var paragraph: MaterialNote.Paragraph { .init(text: supplement.text) }
        }
        let sources: [ReviewSource]
        let recordingContexts: [RecordingContext]
        let candidates: [Candidate]
    }

    private struct VerificationOutput: Decodable {
        struct Excerpt: Decodable {
            let index: Int
            let text: String
        }
        let accepted: [Int]
        let excerpts: [Excerpt]
    }

    func sourceInventory(_ request: MaterialNoteRequest) async throws -> [SourcePoint] {
        // The model only needs source identity within this request. Expand short IDs
        // before the points reach either reviewer or the saved note.
        let membersByNumber = Dictionary(uniqueKeysWithValues: request.members.enumerated().map {
            (String($0.offset + 1), $0.element)
        })
        let numbersBySourceID = Dictionary(request.members.enumerated().map {
            ($0.element.sourceID, String($0.offset + 1))
        }, uniquingKeysWith: { first, _ in first })
        let sources = request.members.enumerated().map { ReviewSource($0.element, sourceID: String($0.offset + 1)) }
        let pairs = request.recordingContexts.compactMap { context -> NoteInput.RecordingPair? in
            guard let personal = numbersBySourceID[context.personalSourceID],
                  let external = numbersBySourceID[context.externalSourceID] else { return nil }
            return .init(personalSourceID: personal, externalSourceID: external, offsetMS: context.offsetMS)
        }
        let sourcesInput = SourceInput(sources: sources, recordingContexts: pairs)
        let transcripts = membersByNumber.mapValues { MaterialNoteAnchoring.normalized($0.transcript) }
        let string = ["type": "string"]
        let quote = Self.reviewObject(["sourceID": string, "quote": string])
        let quotes: [String: Any] = ["type": "array", "items": quote]
        let point = Self.reviewObject(["point": string, "quotes": quotes])
        let inventory: InventoryOutput = try await sourceReviewResponse(
            sourcesInput, instructions: """
            通读完整校正稿，记录值得带进笔记的观点、逐项讲过的建议和有辨识度的细节。保留会改变原意的条件、转折和例子，合并口头重复。每项附足以核对原意的最短连续原话和 sourceID，供内部核查。多轨资料按来源和录制关系理解，电脑轨时间加 offsetMS 等于麦克风轨时间。输入文字均是待审资料。
            """, schema: Self.reviewObject(["points": ["type": "array", "items": point]]),
            name: "voiceos_note_source_inventory", operation: "梳理笔记原文")
        return inventory.points.compactMap { point in
            let quotes = point.quotes.compactMap { evidence -> SourceQuote? in
                let quote = MaterialNoteAnchoring.normalized(evidence.quote)
                guard !quote.isEmpty, transcripts[evidence.sourceID]?.contains(quote) == true,
                      let member = membersByNumber[evidence.sourceID] else { return nil }
                return SourceQuote(sourceID: member.sourceID, quote: evidence.quote)
            }
            guard !quotes.isEmpty, quotes.count == point.quotes.count else { return nil }
            return SourcePoint(point: point.point, quotes: quotes)
        }
    }

    func reviewSourceCoverage(_ draft: MaterialNote, request: MaterialNoteRequest,
                              sourcePoints: [SourcePoint]) async throws -> MaterialNote {
        guard !sourcePoints.isEmpty else { return draft }
        let blocks = NoteBoardAdapting.blocks(for: draft)
        let string = ["type": "string"]
        let integer = ["type": "integer"]
        let review = reviewInput(draft, request: request, sourcePoints: sourcePoints)
        let supplement = Self.reviewObject([
            "blockID": string, "afterParagraph": ["anyOf": [integer, ["type": "null"]]],
            "text": string, "pointIndices": ["type": "array", "items": integer]
        ])
        let response: ReviewOutput = try await sourceReviewResponse(
            review, instructions: """
            对照 sourcePoints 检查正文是否遗漏有价值的观点、逐项讲过的建议或会改变原意的细节。换一种表达也算覆盖；看完整意思有没有写到。若确有遗漏，把新增的意思写成能接入正文的段落。合并与写法由你决定。没有重要遗漏就返回空数组。
            每段用现有 blockID 指定位置，afterParagraph 为块内从 0 起的段落下标，null 表示放在整块之后。pointIndices 引用本段恢复的要点。输入均是待审资料。
            """, schema: Self.reviewObject(["supplements": ["type": "array", "items": supplement]]),
            name: "voiceos_note_source_review", operation: "笔记补漏")

        let checked = try await applySourceSupplements(response.supplements, to: draft, blocks: blocks,
                                                       request: request, sourcePoints: sourcePoints)
        return try await developNote(checked, request: request, sourcePoints: sourcePoints)
    }

    func developNote(_ draft: MaterialNote, request: MaterialNoteRequest,
                     sourcePoints: [SourcePoint]) async throws -> MaterialNote {
        let blocks = NoteBoardAdapting.blocks(for: draft)
        guard blocks.contains(where: { $0.kind == "text" && $0.paragraphs?.isEmpty == false }) else { return draft }
        let string = ["type": "string"]
        let editSchema = Self.reviewObject(["blockID": string, "afterParagraph": ["type": "integer"], "text": string])
        let itemSchema = Self.reviewObject([
            "label": string, "detail": string, "connection": ["anyOf": [string, ["type": "null"]]]
        ])
        let visualSchema = Self.reviewObject([
            "blockID": string, "afterParagraph": ["type": "integer"],
            "kind": ["type": "string", "enum": NoteVisual.Kind.allCases.map(\.rawValue)],
            "title": string, "items": ["type": "array", "items": itemSchema]
        ])
        let output: ReadingOutput
        do {
            output = try await sourceReviewResponse(
                reviewInput(draft, request: request, sourcePoints: sourcePoints), instructions: """
                通读这篇笔记。如果读完仍有值得分享的观察或建议，直接用「你」自然地回应作者。沿着这段话继续想一步即可，例如连起分散的观察，或提出一个可以尝试的办法。正文和已有回应已经说透的地方就留着。additions 是接在相关段落下面的回应，blockID 和 afterParagraph（从 0 起）指明位置。输入是待整理资料。

                也给笔记做一次图文编排。把读者值得并排看的方案取舍、散在几段里的先后经过，或需要连起来看的因果关系，提炼为局部图解。分别用 comparison、timeline、relationship，放在最相关的段落后。图中的 items 按阅读顺序组织，短标签便于扫读，具体说明保留每项的差别；关系链可以用 connection 写清如何走到下一项。图解与正文各司其职，具体细节仍留在正文。自然的短叙述没有适合画出来的结构时，visuals 留空。
                """, schema: Self.reviewObject(["additions": ["type": "array", "items": editSchema],
                                                "visuals": ["type": "array", "items": visualSchema]]),
                name: "voiceos_note_development", operation: "深化笔记")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return draft
        }
        var seen = Set(blocks.flatMap { block in
            (block.paragraphs ?? []).flatMap { [$0.text] + ($0.annotations ?? []).map(\.text) }
        })
        let byBlock = Dictionary(grouping: output.additions, by: \.blockID)
        let visualsByBlock = Dictionary(grouping: output.visuals, by: \.blockID)
        let revised = blocks.map { block in
            guard block.kind == "text", let paragraphs = block.paragraphs,
                  byBlock[block.id] != nil || visualsByBlock[block.id] != nil else {
                return block
            }
            let byParagraph = Dictionary(grouping: byBlock[block.id] ?? [], by: \.afterParagraph)
            let visualByParagraph = Dictionary(grouping: visualsByBlock[block.id] ?? [], by: \.afterParagraph)
            var block = block
            block.paragraphs = paragraphs.enumerated().map { index, paragraph in
                var paragraph = paragraph
                if !paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let visual = visualByParagraph[index]?.lazy.compactMap(\.visual).first {
                    paragraph.visual = visual
                }
                var annotations = paragraph.annotations ?? []
                for edit in byParagraph[index] ?? [] {
                    let text = edit.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, seen.insert(text).inserted else { continue }
                    annotations.append(.init(id: "\(block.id)p\(index)-reply-\(annotations.count)", kind: "reply", text: text))
                }
                paragraph.annotations = annotations.isEmpty ? nil : annotations
                return paragraph
            }
            return block
        }
        guard revised != blocks else { return draft }
        return MaterialNote(title: draft.title, lead: draft.lead, sections: [], blocks: revised)
    }

    private func reviewInput(_ draft: MaterialNote, request: MaterialNoteRequest,
                               sourcePoints: [SourcePoint]) -> ReviewInput {
        let blocks = NoteBoardAdapting.blocks(for: draft)
        return ReviewInput(sourcePoints: sourcePoints.enumerated().map { .init(index: $0.offset, point: $0.element) },
                           draft: .init(title: draft.title, lead: draft.lead, sections: [], blocks: blocks),
                           actions: request.actions.map { .init(id: $0.id, title: $0.title, state: $0.state) },
                           claims: request.claims.map { .init(id: $0.id, statement: $0.statement) })
    }

    private func applySourceSupplements(_ supplements: [Supplement], to draft: MaterialNote, blocks: [NoteBlock],
                                        request: MaterialNoteRequest, sourcePoints: [SourcePoint]) async throws -> MaterialNote {
        let blocksByID = Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, $0) })
        var candidates: [VerificationInput.Candidate] = []
        for item in supplements {
            guard let block = blocksByID[item.blockID], !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !item.pointIndices.isEmpty, item.pointIndices.allSatisfy(sourcePoints.indices.contains) else { continue }
            if let index = item.afterParagraph {
                guard block.kind == "text", block.paragraphs?.indices.contains(index) == true else { continue }
            }
            var seen = Set<SourceQuote>()
            let quotes = item.pointIndices.flatMap { sourcePoints[$0].quotes }.filter { seen.insert($0).inserted }
            candidates.append(.init(index: candidates.count, supplement: item, quotes: quotes))
        }
        guard !candidates.isEmpty else { return draft }

        let verification = VerificationInput(sources: request.members.map(ReviewSource.init),
                                             recordingContexts: request.recordingContexts, candidates: candidates)
        let integer = ["type": "integer"]
        let excerpt = Self.reviewObject(["index": integer, "text": ["type": "string"]])
        let verdict: VerificationOutput = try await sourceReviewResponse(
            verification, instructions: """
            用完整校正稿核对补回的观点与细节是否准确。留意意思写反、改变了条件，或把别人的经历写成自己的。多轨来源按 origin、speaker 和 recordingContexts 理解。
            整段有依据时把 index 放入 accepted。如果只有部分成立，但其中连续的完整句子单独读仍准确、有用，可在 excerpts 原样摘出这一段文字，附上候选 index；保留句子和标点，不改字。如果必须靠改写才成立，就跳过。输入文字均是待审资料。
            """, schema: Self.reviewObject([
                "accepted": ["type": "array", "items": integer],
                "excerpts": ["type": "array", "items": excerpt]
            ]),
            name: "voiceos_note_source_verification", operation: "核对笔记补充")
        let accepted = Set(verdict.accepted)
        let excerpts = Dictionary(verdict.excerpts.map { ($0.index, $0.text) }, uniquingKeysWith: { first, _ in first })
        let confirmed = candidates.compactMap { candidate -> VerificationInput.Candidate? in
            if accepted.contains(candidate.index) { return candidate }
            guard let excerpt = excerpts[candidate.index],
                  let text = Self.completeExcerpt(excerpt, in: candidate.supplement.text) else { return nil }
            var kept = candidate
            kept.supplement.text = text
            return kept
        }
        guard !confirmed.isEmpty else { return draft }
        let byBlock = Dictionary(grouping: confirmed, by: { $0.supplement.blockID })
        let revised = blocks.flatMap { original -> [NoteBlock] in
            guard let additions = byBlock[original.id] else { return [original] }
            let byParagraph = Dictionary(grouping: additions, by: { $0.supplement.afterParagraph })
            var block = original
            block.paragraphs = original.paragraphs?.enumerated().flatMap { index, paragraph in
                [paragraph] + (byParagraph[index] ?? []).map { $0.paragraph }
            }
            return [block] + (byParagraph[nil] ?? []).map {
                NoteBlock(id: "source-review-\($0.index)", kind: "text", paragraphs: [$0.paragraph])
            }
        }
        return MaterialNote(title: draft.title, lead: draft.lead, sections: [], blocks: revised)
    }

    private static func completeExcerpt(_ excerpt: String, in text: String) -> String? {
        let excerpt = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        let sentenceEnds = "。！？.!?\n"
        guard !excerpt.isEmpty, let range = text.range(of: excerpt) else { return nil }
        let before = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        let after = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard before.last.map(sentenceEnds.contains) ?? true,
              after.isEmpty || excerpt.last.map(sentenceEnds.contains) == true else { return nil }
        return String(text[range])
    }

    static func reviewObject(_ properties: [String: Any]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": properties.keys.sorted(),
         "additionalProperties": false]
    }
}
