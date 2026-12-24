//
//  FormattedText+.swift
//  Mercury Watch App
//
//  Created by Alessandro Alberti on 31/05/24.
//

import TDLibKit
import SwiftUI

extension FormattedText {
    var containsSpoiler: Bool {
        entities.contains { if case .textEntityTypeSpoiler = $0.type { return true }; return false }
    }

    var visibleText: String { containsSpoiler ? String(attributedString.characters) : text }

    var attributedString: AttributedString {
        
        // Telegram offsets refer to the original UTF-16 buffer. Mask spoilers
        // before applying attributes and keep every subsequent offset stable.
        let count = text.utf16.count
        func validRange(_ offset: Int, _ length: Int) -> Range<String.Index>? {
            guard offset >= 0, length > 0, offset <= count, length <= count - offset else { return nil }
            let start = text.utf16.index(text.utf16.startIndex, offsetBy: offset)
            let end = text.utf16.index(start, offsetBy: length)
            guard let lower = start.samePosition(in: text), let upper = end.samePosition(in: text) else { return nil }
            return lower..<upper
        }
        var masked = text
        var hidden = IndexSet()
        for entity in entities {
            guard case .textEntityTypeSpoiler = entity.type else { continue }
            guard validRange(entity.offset, entity.length) != nil,
                  let range = Range(NSRange(location: entity.offset, length: entity.length), in: masked) else {
                return AttributedString("Hidden message")
            }
            hidden.insert(integersIn: entity.offset..<(entity.offset + entity.length))
            masked.replaceSubrange(range, with: String(repeating: "•", count: entity.length))
        }
        var resultString = AttributedString(masked)
        for entity in entities {
            guard let original = validRange(entity.offset, entity.length),
                  !hidden.intersects(integersIn: entity.offset..<(entity.offset + entity.length)) else { continue }
            let nsRange = NSRange(location: entity.offset, length: entity.length)
            guard let range = Range(nsRange, in: resultString) else { continue }

            switch entity.type {
            case .textEntityTypeBold:
                resultString[range].font = .system(.body).bold()
            case .textEntityTypeItalic:
                resultString[range].font = .system(.body).italic()
            case .textEntityTypeCode, .textEntityTypePre, .textEntityTypePreCode:
                resultString[range].font = .system(.body).monospaced()
            case .textEntityTypeUnderline:
                resultString[range].underlineStyle = .single
            case .textEntityTypeStrikethrough:
                resultString[range].strikethroughStyle = .single
            case .textEntityTypeMention:
                resultString[range].foregroundColor = .blue
            case .textEntityTypeUrl:
                let urlString = String(text[original])
                if let url = URL(string: urlString) {
                    resultString[range].link = url
                    resultString[range].foregroundColor = .blue
                }
            case .textEntityTypeTextUrl(let textUrl):
                if let url = URL(string: textUrl.url) {
                    resultString[range].link = url
                    resultString[range].foregroundColor = .blue
                }
            case .textEntityTypePhoneNumber:
                let phone = String(text[original])
                if let url = URL(string: "tel:\(phone.replacingOccurrences(of: " ", with: ""))") {
                    resultString[range].link = url
                    resultString[range].foregroundColor = .blue
                }
            case .textEntityTypeBlockQuote:
                resultString[range].font = .system(.body).italic()
            default:
                break
            }
        }
        return resultString
    }
}
