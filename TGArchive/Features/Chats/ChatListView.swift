import SwiftUI

/// The Chats tab: the chat list in its own navigation stack on an iPhone, and beside the open chat on an iPad.
struct ChatListView: View {
    let session: Session
    @State private var availability = ChatAvailability()
    @State private var navigation = ChatNavigation()
    /// The iPhone's stack: Archived, a forum's topics, the open chat.
    @State private var path: [Route] = []

    var body: some View {
        Group {
            if DeviceLayout.isPad {
                ChatSplitView(session: session, navigation: $navigation, empty: .chats) {
                    ChatListScreen(session: session, archived: false)
                }
            } else {
                NavigationStack(path: $path) {
                    ChatListScreen(session: session, archived: false)
                        .chatRoutes(session: session)
                }
                .environment(\.stackDepth, path.count)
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
    @Environment(\.knownChats) private var knownChats
    @Environment(\.stackDepth) private var stackDepth
    @State private var model: ChatListModel
    /// The last `ChatAvailability.generation` this screen acted on.
    @State private var seenGeneration: Int?
    @State private var search = ""
    @FocusState private var isTyping: Bool
    @State private var folderID: Int?

    init(session: Session, archived: Bool) {
        self.session = session
        self.archived = archived
        _model = State(initialValue: ChatListModel(client: session.client, archived: archived))
    }

    private var query: ChatListModel.Query { .init(search: search, folderID: folderID) }

    var body: some View {
        List {
            // Shown even when the launch check's banner says the same: only this row offers Retry.
            if let error = model.error {
                Section {
                    ErrorRow(error: error) { await model.retry() }
                }
            }
            if showsArchivedRow {
                NavigationLink(value: Route.archived) {
                    ArchivedRow(count: model.archivedCount)
                }
                .accessibilityIdentifier("chats.archived")
            }
            ForEach(model.chats) { chat in
                ChatRowLink(route: route(for: chat), isTyping: $isTyping) {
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
        // The date ends each row; a chevron after it says nothing more.
        .navigationLinkIndicatorVisibility(.hidden)
        .padScrollEdge()
        .overlay { emptyState }
        .navigationTitle(archived ? Text("chats.archived.title") : Text("chats.title"))
        .searchable(text: $search, prompt: Text("chats.search.prompt"))
        .searchFocused($isTyping)
        // Or the keyboard would come back over the list with the way back.
        .onChange(of: stackDepth) { before, depth in
            if depth > before { isTyping = false }
        }
        .toolbar {
            if !archived && !model.folders.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { folderMenu }
            }
        }
        .refreshable { await model.refresh() }
        .onChange(of: model.chats) { _, chats in knownChats?.add(chats) }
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

/// The way to the archived chats, its icon in the column of the avatars below.
private struct ArchivedRow: View {
    let count: Int
    @ScaledMetric(relativeTo: .body) private var column: CGFloat = 52

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "archivebox")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: min(column, 80))
                .accessibilityHidden(true)
            Text("chats.archived \(count)")
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// An error inside a list, with Retry when it can help. Only `.unauthorized` leaves the screen, and it never gets here.
struct ErrorRow: View {
    let error: APIError
    let retry: () async -> Void

    var body: some View {
        // Retry lines up with the sentence, not with the icon.
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(error.message)
                    .foregroundStyle(.secondary)
                if error.canRetry {
                    RetryButton(action: retry)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
