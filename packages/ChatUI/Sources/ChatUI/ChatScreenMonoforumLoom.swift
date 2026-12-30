import Foundation
import PlatformServices
import ChatCore
import ChatHeaderPanels
import TelegramCore
import TelegramContext
import InputDataUI
import LoomCore
import LoomUI
import TelegramUtils

extension ChatControllerView {
    func showTopics(_ topics: ChatHeaderState.MonoforumData, animated: Bool) {
        topicTabs = topics
        screenHost.avatars.update(topics.items.compactMap { $0.renderedPeer.chatMainPeer?._asPeer() })
        let records = topics.records(chatInteraction) { item, id in
            item.threadData.map { LoomPeerAvatars.topicName($0.info, general: id == 1) } ?? item.renderedPeer.chatMainPeer.map { LoomPeerAvatars.name($0.id) }
        }
        view.dispatch("tabs", [.record(records), .bool(animated)])
    }

    func performTopics(_ name: String, _ args: [Value]) {
        guard var topics = topicTabs else { return }
        let index = args.first?.asInt ?? 0, item = topics.items.indices.contains(index - 1) ? topics.items[index - 1] : nil
        switch name {
        case "monoforumToggle":
            chatInteraction.toggleMonoforumState()
        case "monoforumSelect":
            let id = item.map(ChatHeaderState.MonoforumData.threadId) ?? 0
            chatInteraction.updateChatLocationThread(id == 0 ? nil : id)
        case "monoforumMenu":
            let menu = chatInteraction.monoforumMenuItems(item)
            if !menu.isEmpty, let event = view.menuInput { LoomMenuHost.present(menu, event: event, for: view) }
        case "monoforumMove":
            guard item != nil, let to = args.last?.asInt, topics.items.indices.contains(to - 1) else { return }
            topics.items.move(at: index - 1, to: to - 1)
            showTopics(topics, animated: false)
            view.updateNow()
        default:
            break
        }
    }
}
