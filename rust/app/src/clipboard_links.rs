use loom_bridge::{LoomBridgeAnswer, bytes};
use telegram_clipboard_links::{Links, contents, file_url, links, web_url};

const MOZILLA: &str = "text/x-moz-url";

pub fn read(is_mozilla: u64, input: &[u8]) -> LoomBridgeAnswer {
    bytes(|| {
        let found = links(input, if is_mozilla == 1 { MOZILLA } else { "text/uri-list" });
        Some([found.files.join("\n"), found.web.join("\n")].join("\0").into_bytes())
    })
}

pub fn write(_id: u64, input: &[u8]) -> LoomBridgeAnswer {
    bytes(|| {
        let (files, web) = std::str::from_utf8(input).ok()?.split_once('\0')?;
        let list = |text: &str| text.split_terminator('\n').map(str::to_owned).collect::<Vec<_>>();
        let mut given = Links { files: list(files), web: list(web) };
        if !given.files.is_empty() {
            given.web.retain(|url| web_url(url).is_some());
        }
        let has_page = given.web.first().is_some_and(|url| web_url(url).is_some());
        let written = contents(&given);
        let part = |name: &str| written.iter().find(|part| part.0 == name).map_or(&[][..], |part| part.1.as_slice());
        let page = if has_page { part(MOZILLA) } else { &[] };
        Some([part("text/uri-list"), part("x-special/gnome-copied-files"), page].join(&0))
    })
}

pub fn file(is_directory: u64, input: &[u8]) -> LoomBridgeAnswer {
    bytes(|| file_url(std::str::from_utf8(input).ok()?, is_directory == 1).map(String::into_bytes))
}
