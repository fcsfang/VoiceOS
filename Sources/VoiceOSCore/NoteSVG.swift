import Foundation

/// Validates a self-contained, static SVG before it enters the note or image decoder.
public enum NoteSVG {
    public static func validated(_ source: String) -> String? {
        guard source.utf8.count <= 256_000 else { return nil }
        let markup = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !markup.contains("<!DOCTYPE"), !markup.contains("<!ENTITY") else { return nil }
        let parser = XMLParser(data: Data(markup.utf8))
        let document = StaticDocument()
        parser.delegate = document
        parser.shouldProcessNamespaces = true
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), document.hasRoot else { return nil }
        return markup
    }

    private final class StaticDocument: NSObject, XMLParserDelegate {
        private static let namespace = "http://www.w3.org/2000/svg"
        private static let elements: Set<String> = [
            "svg", "g", "defs", "symbol", "use", "title", "desc", "path", "rect", "circle", "ellipse",
            "line", "polyline", "polygon", "text", "tspan", "textPath", "linearGradient", "radialGradient",
            "stop", "clipPath", "mask", "marker", "pattern", "filter", "feDropShadow", "feGaussianBlur",
            "feOffset", "feFlood", "feMerge", "feMergeNode", "feBlend", "feComposite", "feColorMatrix"
        ]
        private static let fragment = #"\A#[\p{L}\p{N}_.:-]+\z"#
        private static let paintServer = ##"url\(\s*(?:"#[\p{L}\p{N}_.:-]+"|'#[\p{L}\p{N}_.:-]+'|#[\p{L}\p{N}_.:-]+)\s*\)"##
        private static let localPaint = try! NSRegularExpression(pattern: paintServer, options: .caseInsensitive)
        private static let localFragment = try! NSRegularExpression(pattern: fragment)
        private var depth = 0
        private var elements = 0
        private(set) var hasRoot = false

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            guard namespaceURI == Self.namespace, Self.elements.contains(elementName),
                  depth < 64, elements < 4_000,
                  attributes.allSatisfy({ Self.isLocalAttribute($0.key, value: $0.value) }) else {
                parser.abortParsing()
                return
            }
            if depth == 0 {
                guard elementName == "svg", !hasRoot, Self.validViewBox(attributes["viewBox"]) else {
                    parser.abortParsing()
                    return
                }
                hasRoot = true
            }
            depth += 1
            elements += 1
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            depth -= 1
        }

        func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
            parser.abortParsing()
        }

        private static func validViewBox(_ value: String?) -> Bool {
            guard let value else { return false }
            let fields = value.split(whereSeparator: { $0.isWhitespace || $0 == "," })
            let numbers = fields.compactMap { Double($0) }
            guard fields.count == 4, numbers.count == 4,
                  numbers.allSatisfy({ $0.isFinite && abs($0) <= 20_000 }),
                  numbers[2] >= 1, numbers[3] >= 1 else { return false }
            return true
        }

        private static func isLocalAttribute(_ qualifiedName: String, value: String) -> Bool {
            let name = qualifiedName.lowercased()
            if name == "href" || name == "xlink:href" {
                let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return localFragment.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
            }
            guard !name.hasPrefix("on"), name != "src", name != "xml:base" else { return false }
            // CSS escapes and comments can obscure URL functions. Plain geometry,
            // presentation attributes and inline declarations need neither.
            guard !value.contains("\\"), !value.contains("/*"), !value.contains("@") else { return false }
            let withoutLocalPaint = localPaint.stringByReplacingMatches(
                in: value, range: NSRange(value.startIndex..., in: value), withTemplate: "")
            let remaining = withoutLocalPaint.lowercased()
            return !remaining.contains("url(") && !remaining.contains("image(") && !remaining.contains("image-set(")
        }
    }
}
