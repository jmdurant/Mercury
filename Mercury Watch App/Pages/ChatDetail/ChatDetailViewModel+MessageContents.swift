//
//  ChatDetailViewModel+MessageContents.swift
//  Mercury Watch App
//
//  Created by Alessandro Alberti on 11/10/24.
//

import SwiftUI
import AgentCore
import TDLibKit
import SDWebImageWebPCoder
import SDWebImageLottieCoder

extension ChatDetailViewModel {
    
    func messageContentFrom(_ msg: Message) async ->  MessageModel.MessageContent {
        if msg.protectAttachment { return .pill(title: nil, description: "Disappearing media") }
        switch msg.content {
            
        case .messageText(let message):
            return .text(message.text.watchMessage)
            
        case .messageVoiceNote(let message):
            guard var model = await message.getModel()
            else { return .text(msg.description) }
            model.onPress = { self.setMessageAsOpened(msg.id) }
            return .voiceNote(model: model)
            
        case .messagePhoto(let message):
            return .photo(photo: message.photo, spoiler: message.hasSpoiler, caption: message.caption.watchMessage)
            
        case .messageSticker(let message):
            // Materialize the enum before switching. Xcode 27's Release
            // optimizer otherwise mismanages the borrow of Sticker.format.
            let format = message.sticker.format
            switch format {
            case .stickerFormatWebp:
                return .stickerImage(model: message.getImageModel())
            case .stickerFormatTgs:
                return .stickerImage(model: message.getLottieModel())
            case .stickerFormatWebm:
                return .stickerImage(model: message.getThumbnailModel())
            }
            
        case .messageVideo(let message):
            return .video(model: message.getModel())

        case .messageAnimation(let message):
            return .video(model: message.getModel())

        case .messageVideoNote(let message):
            return .video(model: message.getModel())

        case .messageLocation(let message):
            return .location(model: message.getModel())
            
        case .messageVenue(let message):
            return .location(model: message.getModel())
            
        case .messagePinMessage(_):
            return await getPillModel(message: msg, text: "pinned a message")
            
        case .messageChatChangeTitle(let message):
            return await getPillModel(
                message: msg,
                text: "changed the group name to _\(message.title)_"
            )
            
        case .messageChatChangePhoto(_):
            return await getPillModel(
                message: msg,
                text: "changed group photo"
            )
            
            
        default:
            return .text(msg.description)
        }
        
    }
    
    func getPillModel(message: Message, text: LocalizedStringKey) async ->  MessageModel.MessageContent {
        let sender = await self.senderNameFrom(message)
        return .pill(
            title: sender.name,
            description: text
        )
    }
}

extension MessageVoiceNote {
    func getModel() async -> VoiceNoteModel? {
        return VoiceNoteModel(
            caption: caption.text.isEmpty ? nil : caption.watchMessage,
            isListened: self.isListened,
            getPlayer: {
                guard let file = await FileService.getFilePath(for: voiceNote.voice),
                      let player = try? PlayerService(audioFilePath: file)
                else { return nil }
                return player
            }
        )
    }
}

extension MessageSticker {
    func getImageModel() -> StickerImageModel {
        return StickerImageModel(
            emoji: sticker.emoji,
            getImage: {
                guard let filePath = await FileService.getFilePath(for: sticker.sticker),
                      let data = try? Data(contentsOf: filePath)
                else { return nil }
                return SDImageWebPCoder.shared.decodedImage(with: data, options: nil)
            }
        )
    }
}

extension MessageVideo {
    func getModel() -> VideoModel {
        var thumbnail: UIImage? = nil
        if let data = video.minithumbnail?.data {
            thumbnail = UIImage(data: data)
        }
        return VideoModel(
            thumbnail: thumbnail,
            autoplay: false,
            spoilerID: hasSpoiler ? video.video.id : nil,
            caption: caption.text.isEmpty ? nil : caption.watchMessage,
            getVideoURL: {
                return await FileService.getFilePath(for: self.video.video)
            }
        )
    }
}

extension MessageAnimation {
    func getModel() -> VideoModel {
        var thumbnail: UIImage? = nil
        if let data = animation.minithumbnail?.data {
            thumbnail = UIImage(data: data)
        }
        return VideoModel(
            thumbnail: thumbnail,
            autoplay: true,
            spoilerID: hasSpoiler ? animation.animation.id : nil,
            caption: caption.text.isEmpty ? nil : caption.watchMessage,
            getVideoURL: {
                return await FileService.getFilePath(for: self.animation.animation)
            }
        )
    }
}

extension MessageVideoNote {
    func getModel() -> VideoModel {
        var thumbnail: UIImage? = nil
        if let data = videoNote.minithumbnail?.data {
            thumbnail = UIImage(data: data)
        }
        return VideoModel(
            thumbnail: thumbnail,
            autoplay: false,
            caption: nil,
            getVideoURL: {
                return await FileService.getFilePath(for: self.videoNote.video)
            }
        )
    }
}

extension MessageSticker {
    func getLottieModel() -> StickerImageModel {
        return StickerImageModel(
            emoji: sticker.emoji,
            getImage: {
                guard let url = await FileService.getFilePath(for: sticker.sticker) else {
                    return nil
                }
                guard let lottieData = FileService.getLottieJson(for: url) else {
                    return nil
                }
                return SDImageLottieCoder.shared.decodedImage(with: lottieData, options: nil)
            }
        )
    }

    func getThumbnailModel() -> StickerImageModel {
        return StickerImageModel(
            emoji: sticker.emoji,
            getImage: {
                guard let thumbnailFile = sticker.thumbnail?.file,
                      let filePath = await FileService.getFilePath(for: thumbnailFile),
                      let data = try? Data(contentsOf: filePath)
                else { return nil }
                return SDImageWebPCoder.shared.decodedImage(with: data, options: nil)
                    ?? UIImage(data: data)
            }
        )
    }
}

extension MessageLocation {
    func getModel() -> LocationModel {
        return LocationModel(
            coordinate: CLLocationCoordinate2D(
                latitude: self.location.latitude,
                longitude: self.location.longitude
            )
        )
    }
}

extension MessageVenue {
    func getModel() -> LocationModel {
        let style = pinStyle()
        
        return LocationModel(
            title: venue.title,
            coordinate: CLLocationCoordinate2D(
                latitude: venue.location.latitude,
                longitude: venue.location.longitude
            ),
            color: style.color,
            markerSymbol: style.symbol
        )
    }
    
    private func pinStyle() -> (symbol: String, color: Color) {
        switch venue.type {
        case "arts_entertainment/museum":
            return ("building.columns.fill", .pink)
        case "travel/hotel":
            return ("bed.double.fill", .purple)
        case let type where type.contains("food"):
            return ("fork.knife", .orange)
        case let type where type.contains("parks_outdoors"):
            return ("tree.fill", .green)
        case let type where type.contains("shops"):
            return ("bag.fill", .yellow)
        case let type where type.contains("building"):
            return ("building.2.fill", .gray)
        default:
            return ("mapin", .red)
        }
    }
}

private extension FormattedText {
    var watchMessage: AttributedString {
        guard entities.isEmpty else { return attributedString }
        let raw = text
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var result = AttributedString()
        for segment in MessageSegment.parse(raw) {
            if !result.characters.isEmpty { result.append(AttributedString("\n")) }
            switch segment {
            case .prose(_, let text):
                result.append((try? AttributedString(markdown: text, options: options)) ?? AttributedString(text))
            case .code(_, let language, let code):
                if !language.isEmpty {
                    var label = AttributedString(language + "\n")
                    label.font = .caption2.monospaced()
                    result.append(label)
                }
                var block = AttributedString(code)
                block.font = .footnote.monospaced()
                result.append(block)
            }
        }
        return result.characters.isEmpty ? AttributedString(raw) : result
    }
}
