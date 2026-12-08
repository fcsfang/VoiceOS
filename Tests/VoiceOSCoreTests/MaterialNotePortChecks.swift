import XCTest
@testable import VoiceOSCore

private struct NoteResponseTransport: ModelHTTPTransport {
    let body: [String: Any]
    var allowsSourceInventory = true
    var checkRequest: (@Sendable (URLRequest) throws -> Void)? = nil
    var checkDevelopment: (@Sendable (URLRequest) throws -> Void)? = nil
    func send(_ request: URLRequest) async throws -> ModelHTTPReply {
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let name = (payload["text"] as? [String: Any])?["format"] as? [String: Any]
        let operation = name?["name"] as? String
        let result: [String: Any]
        if operation == "voiceos_note_source_inventory" {
            XCTAssertTrue(allowsSourceInventory, "长稿应直接写章稿")
            result = ["points": []]
        } else if operation == "voiceos_note_development" {
            try checkDevelopment?(request)
            result = ["additions": [], "visuals": []]
        } else {
            try checkRequest?(request)
            result = body
        }
        let text = String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
        let envelope: [String: Any] = ["status": "completed", "id": "note-response-1",
            "output": [["type": "message", "role": "assistant", "status": "completed",
                        "content": [["type": "output_text", "text": text]]]]]
        return ModelHTTPReply(status: 200, body: try JSONSerialization.data(withJSONObject: envelope))
    }
}

final class MaterialNotePortChecks: XCTestCase {
    private func member(_ sourceID: String, _ title: String, version: String? = nil,
                        transcript: String, spans: [(String, String)]) -> MaterialNoteMember {
        MaterialNoteMember(sourceID: sourceID, title: title, transcriptVersionID: version, transcript: transcript,
                           spans: spans.map { MaterialNoteSpan(id: $0.0, text: $0.1) })
    }

    private func port(_ body: [String: Any]) throws -> ResponsesMaterialNotePort {
        try ResponsesMaterialNotePort(baseURL: URL(string: "https://api.openai.com/v1")!,
                                      apiKey: "fixture", model: "fixture-model",
                                      transport: NoteResponseTransport(body: body))
    }

    func test合法JSON解码并保留段落与引文顺序() async throws {
        let members = [
            member("a", "材料甲", version: "ta-v1", transcript: "本来我想把笔记工具做小，后来发现入口比功能更重要。",
                   spans: [("a1", "本来我想把笔记工具做小"), ("a2", "后来发现入口比功能更重要")]),
            member("b", "材料乙", version: "tb-v1", transcript: "先做减法，再考虑加。", spans: [("b1", "先做减法，再考虑加。")])
        ]
        let body: [String: Any] = [
            "title": "入口为什么比功能重要",
            "lead": "一次关于笔记工具取舍的回顾",
            "sections": [
                ["heading": "先做减法", "paragraphs": [
                    ["text": "本来想把工具做小，后来发现入口更关键。", "inferred": true,
                     "quotes": [["sourceID": "a", "quote": "入口比功能更重要"],
                                ["sourceID": "b", "quote": "先做减法"],
                                ["sourceID": "b", "quote": "不存在的引文"]]],
                    ["text": "减法不是少做，而是先想清楚顺序。", "quotes": [] as [[String: Any]]]
                ]],
                ["heading": NSNull(), "paragraphs": [
                    ["text": "短内容也可以只有一段。",
                     "quotes": [["sourceID": "a", "quote": "本来我想把笔记工具做小"]]]
                ]]
            ]
        ]
        let note = try await port(body).writeNote(MaterialNoteRequest(members: members))
        XCTAssertEqual(note.title, "入口为什么比功能重要")
        XCTAssertEqual(note.lead, "一次关于笔记工具取舍的回顾")
        XCTAssertEqual(note.sections.count, 2)
        XCTAssertEqual(note.sections[0].heading, "先做减法")
        XCTAssertNil(note.sections[1].heading)
        XCTAssertEqual(note.sections[0].paragraphs.map(\.text),
                       ["本来想把工具做小，后来发现入口更关键。", "减法不是少做，而是先想清楚顺序。"])
        XCTAssertEqual(note.sections[0].paragraphs[0].inferred, true, "模型补充的关联保留标记")
        XCTAssertNil(note.sections[0].paragraphs[1].inferred, "未标注的段落不写标记")
        let anchors = note.sections[0].paragraphs[0].anchors
        XCTAssertEqual(anchors.map(\.quote), ["入口比功能更重要", "先做减法"], "不存在的引文在生成时剔除，其余保持模型顺序")
        XCTAssertEqual(anchors.map(\.spanID), ["a2", "b1"] as [String?])
        XCTAssertEqual(anchors.map(\.transcriptVersionID), ["ta-v1", "tb-v1"] as [String?])
        let tail = note.sections[1].paragraphs[0].anchors
        XCTAssertEqual(tail.count, 1)
        XCTAssertEqual(tail.first?.spanID, "a1")
    }

    func test引文锚定精确命中空白归一化与跨片不命中() {
        let wrapped = member("a", "材料甲", transcript: "本来我想把笔记工具做小，\n后来发现入口比功能更重要。",
                             spans: [("a1", "本来我想把笔记工具做小，\n后来发现入口比功能更重要。")])
        XCTAssertEqual(MaterialNoteAnchoring.anchor(quote: "后来发现入口比功能更重要", in: wrapped), "a1")
        XCTAssertEqual(MaterialNoteAnchoring.anchor(quote: "后来发现入口　比功能更重要", in: wrapped), "a1",
                       "全角空格不影响命中")
        XCTAssertEqual(MaterialNoteAnchoring.anchor(quote: "本来我想把笔记工具做小，后来发现", in: wrapped), "a1",
                       "转写换行与引文空格归一化后命中")
        let split = member("a", "材料甲", transcript: "跨片前半后半引文",
                           spans: [("s1", "跨片前半"), ("s2", "后半引文")])
        XCTAssertNil(MaterialNoteAnchoring.anchor(quote: "跨片前半后半引文", in: split), "跨时间片的引文不锚定")
        XCTAssertNil(MaterialNoteAnchoring.anchor(quote: "  \n ", in: wrapped), "纯空白引文不锚定")
    }

    func testanchored剔除未知来源与不存在引文并回填spanID() {
        let members = [
            member("a", "材料甲", version: "ta-v1", transcript: "入口比功能更重要。", spans: [("a-span", "入口比功能更重要。")]),
            member("b", "材料乙", version: "tb-v1", transcript: "先做减法。", spans: [("b-span", "先做减法。")])
        ]
        let note = MaterialNote(title: "标题", lead: "导语", sections: [
            MaterialNote.Section(heading: "其一", paragraphs: [
                MaterialNote.Paragraph(text: "第一段", anchors: [
                    MaterialNote.Anchor(quote: "入口比功能更重要", sourceID: "a"),
                    MaterialNote.Anchor(quote: "先做减法", sourceID: "z"),
                    MaterialNote.Anchor(quote: "这句话不存在", sourceID: "a")
                ]),
                MaterialNote.Paragraph(text: "第二段", anchors: [
                    MaterialNote.Anchor(quote: "先做减法", sourceID: "b")
                ])
            ])
        ])
        let anchored = MaterialNoteAnchoring.anchored(note, members: members)
        XCTAssertEqual(anchored.title, "标题")
        XCTAssertEqual(anchored.lead, "导语")
        XCTAssertEqual(anchored.sections[0].heading, "其一")
        XCTAssertEqual(anchored.sections[0].paragraphs[0].text, "第一段")
        let kept = anchored.sections[0].paragraphs[0].anchors
        XCTAssertEqual(kept.count, 1, "未知来源与不存在的引文被剔除")
        XCTAssertEqual(kept.first?.quote, "入口比功能更重要")
        XCTAssertEqual(kept.first?.sourceID, "a")
        XCTAssertEqual(kept.first?.spanID, "a-span")
        XCTAssertEqual(kept.first?.transcriptVersionID, "ta-v1")
        let second = anchored.sections[0].paragraphs[1].anchors
        XCTAssertEqual(second.first?.spanID, "b-span")
        XCTAssertEqual(second.first?.transcriptVersionID, "tb-v1")
    }

    func testanchored跨时间片引文保留锚点但spanID为空() {
        let members = [member("a", "材料甲", version: "ta-v1", transcript: "跨片前半后半引文",
                              spans: [("s1", "跨片前半"), ("s2", "后半引文")])]
        let note = MaterialNote(title: "标题", lead: nil, sections: [
            MaterialNote.Section(heading: nil, paragraphs: [
                MaterialNote.Paragraph(text: "第一段", anchors: [
                    MaterialNote.Anchor(quote: "跨片前半后半引文", sourceID: "a")
                ])
            ])
        ])
        let kept = MaterialNoteAnchoring.anchored(note, members: members).sections[0].paragraphs[0].anchors
        XCTAssertEqual(kept.count, 1, "存在于转写的引文即使跨片也保留锚点")
        XCTAssertEqual(kept.first?.quote, "跨片前半后半引文")
        XCTAssertNil(kept.first?.spanID, "跨片引文没有单一时间片，spanID 为空")
        XCTAssertEqual(kept.first?.transcriptVersionID, "ta-v1")
    }

    func test重复短语按段落上下文选择更接近的一次() {
        let members = [member("a", "材料甲", transcript: "这让我很焦虑。谈到工作边界时这让我很焦虑。",
                              spans: [("s1", "这让我很焦虑。"), ("s2", "谈到工作边界时这让我很焦虑。")])]
        let note = MaterialNote(title: "标题", lead: nil, sections: [
            MaterialNote.Section(paragraphs: [
                MaterialNote.Paragraph(text: "说到工作边界，这让我很焦虑。", anchors: [
                    MaterialNote.Anchor(quote: "这让我很焦虑", sourceID: "a")
                ])
            ])
        ])
        let kept = MaterialNoteAnchoring.anchored(note, members: members).sections[0].paragraphs[0].anchors
        XCTAssertEqual(kept.first?.spanID, "s2", "上下文更接近后一次出现时锚定到后一次")
    }

    func test同段重复短语按叙述顺序单调推进() {
        let members = [member("a", "材料甲", transcript: "边界现在清楚了。后来边界又模糊了。",
                              spans: [("s1", "边界"), ("s2", "边界现在清楚了。"), ("s3", "边界又模糊了。")])]
        let note = MaterialNote(title: "标题", lead: nil, sections: [
            MaterialNote.Section(paragraphs: [
                MaterialNote.Paragraph(text: "边界现在清楚了。后来边界又模糊了。", anchors: [
                    MaterialNote.Anchor(quote: "边界现在清楚了", sourceID: "a"),
                    MaterialNote.Anchor(quote: "边界", sourceID: "a")
                ])
            ])
        ])
        let kept = MaterialNoteAnchoring.anchored(note, members: members).sections[0].paragraphs[0].anchors
        XCTAssertEqual(kept.map(\.spanID), ["s2", "s2"], "第二个锚点不回到更早的 s1")
    }

    func testDualTrackNoteSendsPairAndTimingWithoutRequiringLinks() async throws {
        let pair = RecordingContext(personalSourceID: "mic", externalSourceID: "system",
                                    sessionID: "recording", offsetMS: -8000, personalVersionID: "mic-v1",
                                    externalVersionID: "system-v1", personalPolicyVersion: 1, externalPolicyVersion: 2)
        let transport = NoteResponseTransport(body: [
            "title": "先试五个人", "lead": NSNull(),
            "blocks": [["kind": "text", "paragraphs": [["text": "先试五个人。", "quotes": []]]]]
        ], checkRequest: { request in
            let body = try XCTUnwrap(request.httpBody)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let message = try XCTUnwrap((payload["input"] as? [[String: String]])?.first)
            let content = try XCTUnwrap(message["content"])
            let input = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
            let pairs = try XCTUnwrap(input["recordingContexts"] as? [[String: Any]])
            XCTAssertEqual(pairs.count, 1)
            XCTAssertEqual(pairs.first?["personalSourceID"] as? String, "mic")
            XCTAssertEqual(pairs.first?["externalSourceID"] as? String, "system")
            XCTAssertEqual(pairs.first?["offsetMS"] as? Int, -8000)
            XCTAssertTrue((payload["instructions"] as? String)?.contains("由你根据内容决定") == true)
        })
        let port = try ResponsesMaterialNotePort(baseURL: URL(string: "https://api.openai.com/v1")!,
                                                 apiKey: "fixture", model: "fixture-model", transport: transport)
        let members = [
            member("mic", "麦克风", transcript: "只给五个人试两天。", spans: []),
            member("system", "电脑", transcript: "直接切全量。", spans: [])
        ]
        let note = try await port.writeNote(.init(members: members, recordingContexts: [pair]))
        XCTAssertEqual(note.title, "先试五个人")
    }

    func testNoteSavesOnlyVerifiedSourceSupplementsAtTheirDraftLocation() async throws {
        let source = member("a", "录音", version: "v1",
                            transcript: "愿望是不上班也有收入。完成前不能公开。下次先请同事试用。",
                            spans: [("s1", "愿望是不上班也有收入。"), ("s2", "完成前不能公开。"), ("s3", "下次先请同事试用。")])
        let port = try ResponsesMaterialNotePort(baseURL: URL(string: "https://api.openai.com/v1")!,
                                                apiKey: "fixture", model: "fixture",
                                                transport: SourceReviewTransport())
        let note = try await port.writeNote(.init(members: [source]))
        let paragraphs = try XCTUnwrap(note.blocks?.first?.paragraphs)
        XCTAssertEqual(paragraphs.map(\.text), ["我想先做好产品。", "下次会先请同事试用。", "方向仍由我决定。"])
        XCTAssertTrue(paragraphs[1].anchors.isEmpty)
    }

    func testNoteKeepsResponsesAttachedToTheRelevantParagraph() async throws {
        let source = member("a", "录音", version: "v1",
                            transcript: "愿望是不上班也有收入。完成前不能公开。下次先请同事试用。",
                            spans: [("s3", "下次先请同事试用。")])
        let port = try ResponsesMaterialNotePort(baseURL: URL(string: "https://api.openai.com/v1")!,
                                                apiKey: "fixture", model: "fixture",
                                                transport: SourceReviewTransport(learningOnly: true))
        let note = try await port.writeNote(.init(members: [source]))
        let blocks = try XCTUnwrap(note.blocks)
        XCTAssertEqual(blocks.map(\.kind), ["text"])
        let paragraphs = try XCTUnwrap(blocks[0].paragraphs)
        XCTAssertEqual(paragraphs.map(\.text), ["我想先做好产品。", "方向仍由我决定。"])
        XCTAssertTrue(paragraphs.allSatisfy { $0.anchors.isEmpty })
        XCTAssertEqual(paragraphs.first?.annotations?.first?.text, "把产品做好。")
        XCTAssertEqual(paragraphs.last?.annotations?.first?.text, "先想清什么决定该由自己做。")
        XCTAssertEqual(paragraphs.first?.visual?.kind, .svg)
        XCTAssertEqual(paragraphs.first?.visual?.title, "什么时候公开？")
        XCTAssertTrue(paragraphs.first?.visual?.svg?.contains("先请同事试用") == true)
        XCTAssertEqual(paragraphs.first?.annotations?.last?.kind, "reply")
        XCTAssertEqual(paragraphs.first?.annotations?.last?.text, "你可以把同事试用当成检验假设的办法。")
        XCTAssertNil(paragraphs.last?.visual)
        let restored = try JSONDecoder().decode(MaterialNote.self, from: JSONEncoder().encode(note))
        XCTAssertEqual(restored, note)
    }

    func testLongNoteKeepsSourceOrderAndRejectsAnchorsOutsideTheirChapter() async throws {
        let first = String(repeating: "甲", count: 1_755) + "相同的话。仅首章原话。"
        let last = String(repeating: "乙", count: 4_240) + "相同的话。仅末章原话。"
        let firstEnd = first.unicodeScalars.count
        let source = MaterialNoteMember(sourceID: "a", title: "长录音", transcriptVersionID: "long-v1",
            transcript: first + last, spans: [
                .init(id: "first", startMS: 0, endMS: 1000, text: first, textRange: 0..<firstEnd),
                .init(id: "last", startMS: 5000, endMS: 6000, text: last,
                      textRange: firstEnd..<(firstEnd + last.unicodeScalars.count))
            ])
        let request = MaterialNoteRequest(members: [source])
        let chapters = try XCTUnwrap(NoteSourceChapter.split(request))
        XCTAssertEqual(chapters.count, 2)
        XCTAssertEqual(chapters.map(\.member.transcript), [first, last])
        XCTAssertTrue(chapters[1].before.contains("仅首章原话。"))

        let body: [String: Any] = ["title": "长稿", "blocks": [[
            "kind": "text", "paragraphs": [["text": "这章的内容", "quotes": [
                ["sourceID": "a", "quote": "相同的话。"],
                ["sourceID": "a", "quote": "仅首章原话。"],
                ["sourceID": "a", "quote": "仅末章原话。"]
            ]]]
        ]]]
        let finalReview = expectation(description: "通读收到按顺序拼好的章稿")
        let transport = NoteResponseTransport(body: body, allowsSourceInventory: false, checkDevelopment: { request in
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            let format = (payload["text"] as? [String: Any])?["format"] as? [String: Any]
            guard format?["name"] as? String == "voiceos_note_development" else { return }
            let messages = try XCTUnwrap(payload["input"] as? [[String: String]])
            let input = try XCTUnwrap(messages.first?["content"])
            let review = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
            let draft = try XCTUnwrap(review["draft"] as? [String: Any])
            let chapters = try XCTUnwrap(draft["blocks"] as? [[String: Any]])
            XCTAssertEqual(chapters.compactMap { $0["id"] as? String }, ["chapter-0-b0", "chapter-1-b0"])
            XCTAssertNil(review["sourcePoints"])
            let paragraphs = try XCTUnwrap(chapters.first?["paragraphs"] as? [[String: Any]])
            XCTAssertEqual(paragraphs.first?["text"] as? String, "这章的内容")
            XCTAssertNil(paragraphs.first?["anchors"])
            finalReview.fulfill()
        })
        let port = try ResponsesMaterialNotePort(baseURL: URL(string: "https://api.openai.com/v1")!,
                                                 apiKey: "fixture", model: "fixture-model", transport: transport)
        let note = try await port.writeNote(request)
        await fulfillment(of: [finalReview], timeout: 1)
        let blocks = try XCTUnwrap(note.blocks)
        XCTAssertEqual(blocks.map(\.id), ["chapter-0-b0", "chapter-1-b0"])
        XCTAssertEqual(blocks.map { $0.paragraphs?.first?.anchors.compactMap(\.spanID) }, [["first", "first"], ["last", "last"]])
    }

    func testLongPairedTrackStillIdentifiesTheOtherSpeakerInChapterContext() throws {
        let host = member("host", "主持人提问", version: "host-v1",
                          transcript: String(repeating: "主持人提问。", count: 250), spans: [])
        let guest = MaterialNoteMember(sourceID: "guest", title: "嘉宾回答", transcriptVersionID: "guest-v1",
            transcript: String(repeating: "嘉宾逐一回答。", count: 720), spans: [], origin: "external", speaker: "unknown")
        let pair = RecordingContext(personalSourceID: host.sourceID, externalSourceID: guest.sourceID,
            sessionID: "interview", offsetMS: 0, personalVersionID: "host-v1", externalVersionID: "guest-v1",
            personalPolicyVersion: 1, externalPolicyVersion: 1)
        let chapters = try XCTUnwrap(NoteSourceChapter.split(.init(members: [host, guest], recordingContexts: [pair])))
        XCTAssertEqual(chapters.first?.relatedTrack?.title, guest.title)
        XCTAssertEqual(chapters.first?.relatedTrack?.speaker, guest.speaker)
        XCTAssertEqual(chapters.first?.relatedTrack?.excerpt, String(guest.transcript.prefix(800)))
        XCTAssertEqual(chapters.dropFirst().first?.relatedTrack?.excerpt, String(host.transcript.prefix(800)))
    }

    func testPairedChapterUsesAlignedContextFromLaterInTheOtherTrack() throws {
        let opening = String(repeating: "开", count: 1_790) + "。"
        let later = String(repeating: "后", count: 4_480) + "。"
        let host = MaterialNoteMember(sourceID: "host", title: "本人", transcriptVersionID: "a",
            transcript: opening + later, spans: [
                .init(id: "opening", startMS: 2_000, endMS: 8_000, text: opening),
                .init(id: "later", startMS: 65_000, endMS: 72_000, text: later)
            ])
        let guest = MaterialNoteMember(sourceID: "guest", title: "对方", transcriptVersionID: "b",
            transcript: "开场问候。稍后给出了新的设计建议。", spans: [
                .init(id: "g1", startMS: 0, endMS: 5_000, text: "开场问候。"),
                .init(id: "g2", startMS: 62_000, endMS: 69_000, text: "稍后给出了新的设计建议。")
            ], origin: "external", speaker: "unknown")
        let pair = RecordingContext(personalSourceID: "host", externalSourceID: "guest", sessionID: "s",
            offsetMS: 3_000, personalVersionID: "a", externalVersionID: "b", personalPolicyVersion: 1, externalPolicyVersion: 1)
        let chapters = try XCTUnwrap(NoteSourceChapter.split(.init(members: [host, guest], recordingContexts: [pair])))
        XCTAssertEqual(chapters.filter { $0.member.sourceID == "host" }.map { $0.relatedTrack?.excerpt },
                       ["开场问候。", "稍后给出了新的设计建议。"])
        XCTAssertEqual(chapters.filter { $0.member.sourceID == "host" }.map(\.member.transcript).joined(), host.transcript)
    }

    func test身份包含provider模型与固定版本() throws {
        let port = try ResponsesMaterialNotePort(baseURL: URL(string: "https://api.openai.com/v1")!,
                                                 apiKey: "fixture", model: "fixture-model")
        XCTAssertEqual(port.identity.provider, "responses:api.openai.com")
        XCTAssertEqual(port.identity.model, "fixture-model")
        XCTAssertEqual(port.identity.promptVersion, "material-note-v18")
        XCTAssertEqual(port.identity.schemaVersion, "note-v6")
    }
}

private actor SourceReviewTransport: ModelHTTPTransport {
    let learningOnly: Bool
    private var calls = 0
    init(learningOnly: Bool = false) { self.learningOnly = learningOnly }

    func send(_ request: URLRequest) async throws -> ModelHTTPReply {
        calls += 1
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let format = (payload["text"] as? [String: Any])?["format"] as? [String: Any]
        let body: [String: Any]
        switch format?["name"] as? String {
        case "voiceos_material_note":
            let repeatNotes = learningOnly ? [["kind": "reflection", "text": "把产品做好。"]] : []
            let otherNotes = learningOnly ? [["kind": "reflection", "text": "先想清什么决定该由自己做。"]] : []
            body = ["title": "产品方向", "blocks": [["kind": "text", "paragraphs": [
                ["text": "我想先做好产品。", "annotations": repeatNotes],
                ["text": "方向仍由我决定。", "annotations": otherNotes]
            ]]]]
        case "voiceos_note_source_inventory":
            let inputs = try XCTUnwrap(payload["input"] as? [[String: String]])
            let content = try XCTUnwrap(inputs.first?["content"])
            let inventory = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
            XCTAssertNil(inventory["draft"])
            let sources = try XCTUnwrap(inventory["sources"] as? [[String: Any]])
            XCTAssertEqual(sources.compactMap { $0["sourceID"] as? String }, ["1"])
            body = ["points": [
                ["point": "不上班也有收入。", "quotes": [["sourceID": "1", "quote": "愿望是不上班也有收入。"]]],
                ["point": "先请同事试用。", "quotes": [["sourceID": "1", "quote": "下次先请同事试用。"]]],
                ["point": "可以公开。", "quotes": [["sourceID": "1", "quote": "完成前可以公开。"]]]
            ]]
        case "voiceos_note_source_review":
            if learningOnly {
                body = ["supplements": []]
                break
            }
            body = ["supplements": [
                ["blockID": "b0", "afterParagraph": 0, "text": "不上班就失去收入。下次会先请同事试用。",
                 "pointIndices": [0, 1]],
                ["blockID": "b0", "afterParagraph": 0, "text": "上班是唯一的收入来源。",
                 "pointIndices": [0]],
                ["blockID": "b0", "afterParagraph": 0, "text": "完成前可以公开。",
                 "pointIndices": [2]]
            ]]
        case "voiceos_note_development":
            if learningOnly {
                let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 220"><text x="20" y="60">先请同事试用</text><text x="20" y="120">先公开</text></svg>"#
                body = ["additions": [[
                    "blockID": "b0", "afterParagraph": 0, "text": "你可以把同事试用当成检验假设的办法。"
                ]], "visuals": [
                    ["blockID": "b0", "afterParagraph": 0, "caption": "损坏的模型字段", "svg": 10],
                    ["blockID": "b0", "afterParagraph": 0, "caption": "损坏的 SVG", "svg": "<svg>"],
                    ["blockID": "b0", "afterParagraph": 50, "caption": "无效绑定", "svg": svg],
                    ["blockID": "b0", "afterParagraph": 0, "caption": "什么时候公开？", "svg": svg]
                ]]
            } else {
                body = ["additions": "invalid optional model output"]
            }
        case "voiceos_note_source_verification":
            XCTAssertFalse(learningOnly)
            let inputs = try XCTUnwrap(payload["input"] as? [[String: String]])
            let content = try XCTUnwrap(inputs.first?["content"])
            let verification = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
            let candidates = try XCTUnwrap(verification["candidates"] as? [[String: Any]])
            XCTAssertEqual(candidates.compactMap { $0["index"] as? Int }, [0, 1])
            body = ["accepted": [], "excerpts": [
                ["index": 0, "text": "下次会先请同事试用。"],
                ["index": 1, "text": "校验器新写的句子。"]
            ]]
        default:
            throw VoiceOSError("unexpected note response stage")
        }
        let text = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        let envelope: [String: Any] = ["status": "completed", "id": "note-stage-\(calls)",
            "output": [["type": "message", "role": "assistant", "status": "completed",
                        "content": [["type": "output_text", "text": text]]]]]
        return ModelHTTPReply(status: 200, body: try JSONSerialization.data(withJSONObject: envelope))
    }
}
