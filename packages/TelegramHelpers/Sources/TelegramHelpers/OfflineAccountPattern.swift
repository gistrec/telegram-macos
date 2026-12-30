#if DEBUG || SAMPLE_ACCOUNT
import Foundation
@_spi(Testing) import TelegramCore

extension OfflineAccountSeed {
    static var patternItems: [Item] { ProcessInfo.processInfo.environment["TG_OFFLINE_SEED_PATTERN"] == "1" ? [Item(id: 9_301, fixture: "gift1.tgs")] : [] }

    static func populatePattern(transaction: EngineTestTransaction) {
        guard let item = patternItems.first else { return }
        let emoji = EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: 8_820_901)
        transaction.storeMediaIfNotPresent(media: TelegramMediaFile(fileId: emoji, partialReference: nil, resource: resource(item), previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil,
            mimeType: "application/x-tgsticker", size: 4_096, attributes: [.CustomEmoji(isPremium: false, isSingleColor: true, alt: "💎", packReference: nil), .ImageSize(size: PixelDimensions(width: 512, height: 512)), .FileName(fileName: "emoji.tgs")],
            alternativeRepresentations: []))
        let person = TelegramUser(id: friendId, accessHash: .personal(friendId.toInt64()), firstName: "Alice", lastName: "Cooper", username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [],
            emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: .blue, profileBackgroundEmojiId: emoji.id, subscriberCount: nil, verificationIconFileId: nil)
        transaction.updatePeersInternal([person], update: { _, updated in updated })
    }
}
#endif
