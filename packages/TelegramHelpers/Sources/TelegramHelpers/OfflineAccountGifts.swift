#if DEBUG || SAMPLE_ACCOUNT
import Foundation
import Postbox
import TelegramCore

extension OfflineAccountSeed {
    static let giftItems = (1 ... 6).map { Item(id: 9_200 + Int64($0), fixture: "gift\($0).tgs") }

    private struct Gifts: Encodable {
        let gifts: [ProfileGiftsContext.State.StarGift]
        let count: Int32
    }

    static func populateGifts(transaction: Transaction, timestamp: Int32) {
        let environment = ProcessInfo.processInfo.environment
        if environment["TG_OFFLINE_SEED_PATTERN"] == "1" {
            let emoji = MediaId(namespace: Namespaces.Media.CloudFile, id: 8_820_901)
            transaction.storeMediaIfNotPresent(media: TelegramMediaFile(fileId: emoji, partialReference: nil, resource: resource(giftItems[0]), previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil,
                mimeType: "application/x-tgsticker", size: 4_096, attributes: [.CustomEmoji(isPremium: false, isSingleColor: true, alt: "💎", packReference: nil), .ImageSize(size: PixelDimensions(width: 512, height: 512)), .FileName(fileName: "emoji.tgs")], alternativeRepresentations: []))
            let person = TelegramUser(id: friendId, accessHash: .personal(friendId.toInt64()), firstName: "Alice", lastName: "Cooper", username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [],
                emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: .blue, profileBackgroundEmojiId: emoji.id, subscriberCount: nil, verificationIconFileId: nil)
            transaction.updatePeersInternal([person], update: { _, updated in updated })
        }
        guard environment["TG_OFFLINE_SEED_GIFTS"] == "1" else { return }
        let colours: [Int32] = [0x5588bb, 0xbb5566, 0x55aa77, 0xbb8844, 0x8866cc, 0x44aaaa]
        let gifts = giftItems.enumerated().map { index, item -> ProfileGiftsContext.State.StarGift in
            let name = "Sample \(index + 1)"
            let model = file(item, mimeType: "application/x-tgsticker", size: 4_096, attributes: [.Sticker(displayText: "🎁", packReference: nil, maskData: nil),
                .ImageSize(size: PixelDimensions(width: 512, height: 512)), .FileName(fileName: item.fixture)])
            let unique = StarGift.UniqueGift(id: 7_100 + Int64(index), giftId: 42, title: name, number: Int32(index + 1), slug: "sample-\(index + 1)", owner: .peerId(friendId),
                attributes: [.model(name: name, file: model, rarity: .rare, crafted: false), .pattern(name: name, file: model, rarity: .rare),
                             .backdrop(name: name, id: Int32(index), innerColor: colours[index], outerColor: 0x334488, patternColor: 0x7777bb, textColor: 0xffffff, rarity: .rare)],
                availability: .init(issued: 100, total: 1000), giftAddress: nil, resellAmounts: nil, resellForTonOnly: false, releasedBy: nil, valueAmount: nil,
                valueCurrency: nil, valueUsdAmount: nil, flags: [], themePeerId: nil, peerColor: nil, hostPeerId: nil, minOfferStars: nil, craftChancePermille: nil)
            return .init(gift: .unique(unique), reference: nil, fromPeer: nil, date: timestamp, text: nil, entities: nil, nameHidden: true, savedToProfile: true, pinnedToTop: true, convertStars: nil,
                canUpgrade: false, canExportDate: nil, upgradeStars: nil, transferStars: nil, canTransferDate: nil, canResaleDate: nil, collectionIds: nil, prepaidUpgradeHash: nil, upgradeSeparate: false,
                dropOriginalDetailsStars: nil, number: nil, isRefunded: false, canCraftAt: nil)
        }
        let key = ValueBoxKey(length: 8)
        key.setInt64(0, value: friendId.toInt64())
        if let entry = CodableEntry(Gifts(gifts: gifts, count: Int32(gifts.count))) {
            transaction.putItemCacheEntry(id: ItemCacheEntryId(collectionId: Namespaces.CachedItemCollection.cachedProfileGifts, key: key), entry: entry)
        }
        transaction.updatePeerCachedData(peerIds: [friendId]) { _, data in
            (data as? CachedUserData ?? CachedUserData()).withUpdatedStarGiftsCount(Int32(gifts.count))
        }
    }
}
#endif
