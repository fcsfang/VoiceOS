import Foundation
import Observation
import VoiceOSCore

@MainActor @Observable
final class MaterialNoteEditDraft {
    let base: StoredMaterialNote
    var title: String
    var lead: String
    var blocks: [NoteBlock]
    var failure: String?
    var saving = false

    init(base: StoredMaterialNote) {
        self.base = base
        title = base.note.title
        lead = base.note.lead ?? ""
        blocks = NoteBoardAdapting.blocks(for: base.note)
    }

    var canSave: Bool { !Self.isBlank(title) && !saving }

    func appendParagraph() -> String {
        let block = NoteBlock(id: UUID().uuidString, kind: "text", paragraphs: [.init(text: "")])
        blocks.append(block)
        return block.id
    }

    func materialNote() -> MaterialNote {
        let cleaned = blocks.compactMap { item -> NoteBlock? in
            var block = item
            if let annotation = block.annotation, Self.isBlank(annotation.text) {
                if block.kind == "insight" { return nil }
                block.annotation = nil
            }
            if block.heading.map(Self.isBlank) == true { block.heading = nil }
            block.paragraphs = block.paragraphs?.compactMap { item in
                var paragraph = item
                paragraph.annotations?.removeAll { Self.isBlank($0.text) }
                guard !Self.isBlank(paragraph.text) || paragraph.annotations?.isEmpty == false || paragraph.visual != nil else { return nil }
                return paragraph
            }
            if block.kind == "text", block.paragraphs?.isEmpty == true,
               block.heading == nil, block.text == nil, block.annotation == nil { return nil }
            return block
        }
        return MaterialNote(title: title, lead: Self.isBlank(lead) ? nil : lead, sections: [], blocks: cleaned)
    }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
