import Testing
@testable import TGArchive

/// An iPad tab's sidebar stack and detail column, as the rows' pushes move them.
@Suite("Chat navigation")
struct ChatNavigationTests {
    private let hikers = Route.chat(ref: "hikers", title: "Weekend Hikers")
    private let juniper = Route.chat(ref: "juniper", title: "Juniper Vale")
    private let forum = Route.topics(ref: "maker", title: "Maker Space")
    private let topic = Route.chat(ref: "maker", title: "Events", topicID: 7)

    @Test("A chat chosen from the list opens beside it and the list stays at its root")
    func chatFromRoot() {
        var navigation = ChatNavigation()
        navigation.setSidebarPath([hikers])
        #expect(navigation.detail == hikers)
        #expect(navigation.sidebarPath == [])
    }

    @Test("A topic chosen in a forum opens beside the forum's topics")
    func topicInForum() {
        var navigation = ChatNavigation()
        navigation.setSidebarPath([forum])
        #expect(navigation.detail == nil)
        #expect(navigation.sidebarPath == [forum])
        navigation.setSidebarPath([forum, topic])
        #expect(navigation.detail == topic)
        #expect(navigation.sidebarPath == [forum])
    }

    @Test("A chat chosen in Archived opens beside the archived list")
    func chatFromArchived() {
        var navigation = ChatNavigation()
        navigation.setSidebarPath([.archived])
        navigation.setSidebarPath([.archived, juniper])
        #expect(navigation.detail == juniper)
        #expect(navigation.sidebarPath == [.archived])
    }

    @Test("Going back in the sidebar keeps the open chat")
    func popKeepsDetail() {
        var navigation = ChatNavigation()
        navigation.setSidebarPath([forum])
        navigation.setSidebarPath([forum, topic])
        navigation.setSidebarPath([])
        #expect(navigation.sidebarPath == [])
        #expect(navigation.detail == topic)
    }

    @Test("Another chat replaces the open one")
    func anotherChatReplaces() {
        var navigation = ChatNavigation()
        navigation.setSidebarPath([hikers])
        navigation.setSidebarPath([juniper])
        #expect(navigation.detail == juniper)
        #expect(navigation.sidebarPath == [])
    }

    @Test("Choosing the open chat again is still a change, so the sidebar drops its own push")
    func openChatAgain() {
        var navigation = ChatNavigation()
        navigation.setSidebarPath([hikers])
        let before = navigation
        navigation.setSidebarPath([hikers])
        #expect(navigation != before)
        #expect(navigation.detail == hikers)
        #expect(navigation.sidebarPath == [])
    }

    @Test("Closing the chat empties the detail and leaves the sidebar alone")
    func closeDetail() {
        var navigation = ChatNavigation()
        navigation.setSidebarPath([.archived, juniper])
        navigation.closeDetail()
        #expect(navigation.detail == nil)
        #expect(navigation.sidebarPath == [.archived])
    }

    @Test("The open chat's row stays selected when the list brings a new title")
    func selectionIgnoresTitle() {
        let renamed = Route.chat(ref: "hikers", title: "Hikers (2026)")
        #expect(renamed.isSameScreen(as: hikers))
        #expect(Route.topics(ref: "maker", title: "Makers").isSameScreen(as: forum))
        #expect(Route.archived.isSameScreen(as: .archived))
    }

    @Test("Another chat, topic or search hit is not the open chat")
    func selectionTellsScreensApart() {
        #expect(!juniper.isSameScreen(as: hikers))
        #expect(!topic.isSameScreen(as: .chat(ref: "maker", title: "Events", topicID: 8)))
        #expect(!Route.chat(ref: "hikers", anchor: 12).isSameScreen(as: .chat(ref: "hikers", anchor: 13)))
        #expect(!hikers.isSameScreen(as: nil))
        #expect(!forum.isSameScreen(as: .chat(ref: "maker", title: "Maker Space")))
    }
}
