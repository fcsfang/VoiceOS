import SwiftUI

struct PlaybackChapterMark {
    let startMS: Int
    let title: String

    var timeLabel: String {
        let seconds = startMS / 1000
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
            : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

struct PlaybackChapterMenu: View {
    let marks: [PlaybackChapterMark]
    let current: Int?
    let seek: (PlaybackChapterMark) -> Void

    var body: some View {
        Menu {
            ForEach(marks.indices, id: \.self) { index in
                let mark = marks[index]
                Button { seek(mark) } label: {
                    if current == index {
                        Label("\(mark.timeLabel) · \(mark.title)", systemImage: "checkmark")
                    } else {
                        Text("\(mark.timeLabel) · \(mark.title)")
                    }
                }
                .accessibilityIdentifier("material.playback.chapter.\(index)")
            }
        } label: {
            Label("章节", systemImage: "list.bullet.indent")
        }
        .fixedSize()
        .help(current.map { marks[$0].title } ?? "跳到章节")
        .accessibilityValue(current.map { marks[$0].title } ?? "")
        .accessibilityIdentifier("material.playback.chapters")
    }
}

struct PlaybackChapterMarkers: View {
    @Environment(\.workspacePalette) private var palette
    let marks: [PlaybackChapterMark]
    let duration: Double
    let current: Int?
    let seek: (PlaybackChapterMark) -> Void

    var body: some View {
        GeometryReader { proxy in
            let inset: CGFloat = 7
            let width = max(1, proxy.size.width - inset * 2)
            ZStack(alignment: .leading) {
                Capsule().fill(palette.border).frame(height: 2)
                    .accessibilityHidden(true)
                ForEach(marks.indices, id: \.self) { index in
                    let mark = marks[index]
                    let fraction = CGFloat(Double(mark.startMS) / (duration * 1000))
                    Button { seek(mark) } label: {
                        Circle().fill(current == index ? palette.action : palette.secondaryText)
                            .frame(width: current == index ? 8 : 6)
                            .frame(width: 14, height: proxy.size.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(mark.timeLabel) · \(mark.title)")
                    .accessibilityAddTraits(current == index ? .isSelected : [])
                    .accessibilityIdentifier("material.playback.marker.\(index)")
                    .help("\(mark.timeLabel) · \(mark.title)")
                    .position(x: inset + fraction * width, y: proxy.size.height / 2)
                }
            }
            .frame(maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("章节标记")
        }
    }
}
