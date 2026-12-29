import Foundation
import TelegramRust

enum DesktopFileURI {
    static func fileURL(_ uri: String, isDirectory: Bool) -> URL? {
        let uri = Array(uri.utf8)
        return telegram_clipboard_links_file(isDirectory ? 1 : 0, uri, uri.count).bytes.flatMap { URL(string: String(decoding: $0, as: UTF8.self)) }
    }
}
