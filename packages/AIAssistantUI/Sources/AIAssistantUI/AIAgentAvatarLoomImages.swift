import Foundation
import LoomCore
import InputDataUI
import LocalAgent
import LoomUI

final class AIAgentAvatarLoomImages: LoomImageSource, LoomBoundLibrary {
    static let prefix = "agentAvatar:"

    static func name(_ avatar: LocalAgentAvatar, mode: Int) -> String { "\(prefix)\(avatar.emoji):\(avatar.palette):\(avatar.shape):\(mode)" }

    static func source(fallback: LoomImageSource?) -> LoomImageSource {
        LoomChainedImageSource(.prefix(prefix), fallback: fallback) { AIAgentAvatarLoomImages().loadImage($0, size: $1, scale: $2, update: $4) }
    }

    init() {}
    init(_ arguments: LoomScreenArguments) {}

    func bind(_ screen: inout LoomScreenConfiguration) { screen.images = self }

    func handles(_ name: String) -> Bool {
        return name.hasPrefix(AIAgentAvatarLoomImages.prefix)
    }

    func loadImage(_ name: String, size: CGSize, scale: CGFloat, update: @escaping (LoomPixelImage?, Bool) -> Void) -> LoomImageRequest? {
        let parts = name.dropFirst(AIAgentAvatarLoomImages.prefix.count).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 4, let palette = Int(parts[parts.count - 3]), let shape = Int(parts[parts.count - 2]) else {
            update(nil, false)
            return nil
        }
        let emoji = parts[0 ..< parts.count - 3].joined(separator: ":")
        let mode = parts[parts.count - 1]
        let image = AIAgentAvatarArtwork.image(emoji: emoji, palette: palette, shape: shape, size: min(size.width, size.height) * scale, drawsEmoji: mode != "0")
        update(image, false)
        return nil
    }
}
