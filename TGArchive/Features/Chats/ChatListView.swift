import SwiftUI

/// The Chats tab: the chat list in its own navigation stack on an iPhone, and beside the open chat on an iPad.
struct ChatListView: View {
    let session: Session
    @State private var availability = ChatAvailability()
    @State private var navigation = ChatNavigation()

    var body: some View {
        Group {
            if DeviceLayout.isPad {
                ChatSplitView(session: session, navigation: $navigation, empty: .chats) {
                    ChatListScreen(session: session, archived: false)
                }
            } else {
                NavigationStack {
                    ChatListScreen(session: session, archived: false)
                        .chatRoutes(session: session)
                }
            }
        }
        .environment(availability)
    }
}

extension View {
    /// Where every `Route` leads. The Search tab's stack uses it too.
    func chatRoutes(session: Session) -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .archived:
                ChatListScreen(session: session, archived: true)
            case let .topics(ref, title):
                TopicListView(session: session, ref: ref, title: title)
            case let .chat(ref, title, topicID, anchor):
                ChatView(session: session, ref: ref, title: title, topicID: topicID, anchor: anchor)
            }
        }
    }
}

/// The list itself, for every chat or for the archived ones.
struct ChatListScreen: View {
    let session: Session
    let archived: Bool
    @Environment(SessionStore.self) private var store: SessionStore?
    @Environment(ChatAvailability.self) private var availability: ChatAvailability?
    @State private var model: ChatListModel
    /// The last `ChatAvailability.generation` this screen acted on.
    @State private var seenGeneration: Int?
    @State private var search = ""
    @State private var folderID: Int?

    init(session: Session, archived: Bool) {
        self.session = session
        self.archived = archived
        _model = State(initialValue: ChatListModel(client: session.client, archived: archived))
    }

    private var query: ChatListModel.Query { .init(search: search, folderID: folderID) }

    var body: some View {
        List {
            // The launch check's banner already says it when it is the same error.
            if let error = model.error, error != store?.connectionProblem {
                Section {
                    ErrorRow(error: error) { await model.retry() }
                }
            }
            if showsArchivedRow {
                NavigationLink(value: Route.archived) {
                    Label {
                        Text("chats.archived \(model.archivedCount)")
                    } icon: {
                        Image(systemName: "archivebox")
                    }
                }
                .accessibilityIdentifier("chats.archived")
            }
            ForEach(model.chats) { chat in
                NavigationLink(value: route(for: chat)) {
                    ChatRow(chat: chat)
                }
                .selectedRow(route(for: chat))
            }
            if model.hasMore && model.error == nil {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .task(id: model.chats.count) { await model.loadMore() }
            }
        }
        .listStyle(.plain)
        .padScrollEdge()
        .overlay { emptyState }
        .navigationTitle(archived ? Text("chats.archived.title") : Text("chats.title"))
        .searchable(text: $search, prompt: Text("chats.search.prompt"))
        .toolbar {
            if !archived && !model.folders.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { folderMenu }
            }
        }
        .refreshable { await model.refresh() }
        .task(id: query) {
            model.sessionEnded = { [weak store] client in await store?.sessionEnded(client) }
            // Typing waits for a pause; the first load and a folder change do not.
            if let applied = model.appliedQuery, applied.search != (search.nonBlank ?? "") {
                try? await Task.sleep(for: .milliseconds(300))
                if Task.isCancelled { return }
            }
            await model.open(query)
        }
        .task(id: availability?.generation) {
            // A thread found its chat gone: the rows may hold it, so ask the server again.
            let generation = availability?.generation ?? 0
            defer { seenGeneration = generation }
            if let seenGeneration, seenGeneration != generation, model.appliedQuery != nil {
                await model.refresh()
            }
        }
    }

    private var showsArchivedRow: Bool {
        !archived && model.archivedCount > 0 && model.appliedQuery == ChatListModel.Query()
            && search.nonBlank == nil && folderID == nil
    }

    private func route(for chat: Chat) -> Route {
        chat.isForum
            ? .topics(ref: chat.ref, title: chat.displayTitle)
            : .chat(ref: chat.ref, title: chat.displayTitle)
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.chats.isEmpty && model.error == nil && !model.isLoading && model.appliedQuery != nil
            && !showsArchivedRow {
            if let text = model.appliedQuery?.search.nonBlank {
                ContentUnavailableView.search(text: text)
            } else {
                ContentUnavailableView(archived ? "chats.archived.empty" : "chats.empty",
                                       systemImage: "bubble.left.and.bubble.right")
            }
        } else if model.chats.isEmpty && model.isLoading && !showsArchivedRow {
            ProgressView()
        }
    }

    private var folderMenu: some View {
        Menu {
            Picker(selection: $folderID) {
                Text("chats.folder.all").tag(Int?.none)
                ForEach(model.folders) { folder in
                    Text(verbatim: [folder.emoticon, folder.title].compactMap(\.self).joined(separator: " "))
                        .tag(Int?.some(folder.id))
                }
            } label: {
                Text("chats.folders")
            }
        } label: {
            Label("chats.folders", systemImage: folderID == nil
                ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityIdentifier("chats.folders")
    }
}

/// An error inside a list, with Retry. Only `.unauthorized` leaves the screen, and it never gets here.
struct ErrorRow: View {
    let error: APIError
    let retry: () async -> Void
    @State private var retrying = false

    var body: some View {
        // Retry lines up with the sentence, not with the icon.
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(error.message)
                    .foregroundStyle(.secondary)
                Button("list.retry") {
                    retrying = true
                    Task {
                        await retry()
                        retrying = false
                    }
                }
                .disabled(retrying)
            }
        }
        .padding(.vertical, 4)
    }
}
