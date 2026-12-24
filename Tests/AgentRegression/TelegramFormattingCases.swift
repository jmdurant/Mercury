import SwiftUI

struct FormattedText {
    var text: String
    var entities: [Entity]
}

struct Entity {
    var offset: Int
    var length: Int
    var type: Kind
    enum Kind {
        case textEntityTypeBold, textEntityTypeItalic, textEntityTypeCode, textEntityTypePre
        case textEntityTypePreCode(String), textEntityTypeUnderline, textEntityTypeStrikethrough
        case textEntityTypeMention, textEntityTypeUrl, textEntityTypeTextUrl(Target), textEntityTypePhoneNumber
        case textEntityTypeSpoiler, textEntityTypeBlockQuote, other
    }
    struct Target { let url: String }
}

@main
struct TelegramFormattingCases {
    static func main() {
        let hidden = Entity(offset: 3, length: 6, type: .textEntityTypeSpoiler)
        let link = Entity(offset: 3, length: 6, type: .textEntityTypeTextUrl(.init(url: "https://example.org/secret")))
        let code = Entity(offset: 10, length: 6, type: .textEntityTypePreCode("swift"))
        let message = FormattedText(text: "🙂 #focus   code", entities: [link, code, hidden])
        let rendered = message.attributedString
        precondition(message.containsSpoiler && message.visibleText == "🙂 ••••••   code")
        precondition(rendered.runs.allSatisfy { $0.link == nil })
        precondition(rendered.runs.contains { String(rendered[$0.range].characters) == "  code" && $0.font != nil })
        var ordinary = message
        ordinary.entities = [link, code]
        precondition(!ordinary.containsSpoiler && ordinary.visibleText == message.text)
        precondition(ordinary.attributedString.runs.contains { $0.link != nil })
        for (start, length) in [(1,1), (0,0), (-1,2), (3, Int.max)] {
            let malformed = FormattedText(text: message.text, entities: [
                Entity(offset: start, length: length, type: .textEntityTypeSpoiler)])
            precondition(malformed.visibleText == "Hidden message", "Unexpected handling at offset \(start) length \(length)")
        }
        print("PASS: Telegram hidden text, overlapping links, UTF-16 boundaries and preformatted code")
    }
}
