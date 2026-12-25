import SwiftUI

/// The Search tab: every message the login sees, searched on the server, in its own navigation stack on an
/// iPhone. A hit opens its chat at the message: on top of the results on an iPhone, beside them on an iPad.
struct SearchView: View {
    let session: Session
    @State private var navigation = ChatNavigation()
    /// The iPhone's stack: the chat a hit opened.
    @State private var path: [Route] = []

    var body: some View {
        if DeviceLayout.isPad {
            ChatSplitView(session: session, navigation: $navigation, empty: .search) {
                SearchScreen(session: session, opened: navigation.chatPushes)
            }
        } else {
            NavigationStack(path: $path) {
                SearchScreen(session: session, opened: path.count)
                    .chatRoutes(session: session)
            }
        }
    }
}

struct SearchScreen: View {
    let session: Session
    /// Changes when a hit opens. The keyboard closes then, or it would come back over the tabs with the list.
    let opened: Int
    @Environment(SessionStore.self) private var store: SessionStore?
    @Environment(\.knownChats) private var knownChats
    @Environment(\.openChat) private var openChat
    @State private var model: SearchModel
    @State private var text = ""
    @FocusState private var isTyping: Bool

    init(session: Session, opened: Int = 0) {
        self.session = session
        self.opened = opened
        _model = State(initialValue: SearchModel(client: session.client))
    }

    var body: some View {
        List {
            if let error = model.error {
                Section {
                    ErrorRow(error: error) { await model.retry() }
                }
            }
            ForEach(model.results, id: \.key) { hit in
                link(to: hit.route) {
                    SearchRow(hit: hit, query: model.appliedQuery ?? "")
                }
                .selectedRow(hit.route)
            }
            if model.canLoadMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .task(id: model.results.count) { await model.loadMore() }
            }
            if model.reachedOffsetLimit {
                Text("search.limit")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("search.limit")
            }
        }
        .listStyle(.plain)
        .navigationLinkIndicatorVisibility(.hidden)
        .padScrollEdge()
        .overlay { emptyState }
        .navigationTitle(Text("tab.search"))
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text("search.prompt"))
        .searchFocused($isTyping)
        .onChange(of: opened) { isTyping = false }
        .autocorrectionDisabled()
        .onChange(of: model.results) { _, hits in knownChats?.add(hits) }
        .errorBanner(model.indexed ? nil : String(localized: "search.notIndexed"))
        .task(id: text) {
            model.sessionEnded = { [weak store] client in await store?.sessionEnded(client) }
            await model.search(text)
        }
    }

    /// On an iPad a link would push the chat on the sidebar's stack, which takes it back at once, and iOS gives the search
    /// field its focus back when its screen returns, after `opened` has closed the keyboard. A button pushes nothing.
    @ViewBuilder
    private func link(to route: Route, @ViewBuilder label: () -> some View) -> some View {
        if let openChat {
            Button { openChat(route) } label: {
                label()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: route, label: label)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.results.isEmpty && model.error == nil {
            if model.isLoading {
                ProgressView()
            } else if let query = model.appliedQuery {
                if model.indexed { ContentUnavailableView.search(text: query) }
            } else if text.nonBlank == nil {
                ContentUnavailableView {
                    Label("search.start.title", systemImage: "magnifyingglass")
                } description: {
                    Text("search.start.description")
                }
            }
        }
    }
}

/// One hit: the chat's avatar and title, the date, the sender (and the topic in a forum), and the matched
/// words marked in the text.
struct SearchRow: View {
    let hit: SearchResult
    let query: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(endpoint: hit.chat.avatarURL == nil ? nil : .avatar(ref: hit.chat.ref),
                       title: hit.chat.displayTitle, seed: hit.chat.ref)
            VStack(alignment: .leading, spacing: 3) {
                if dynamicTypeSize.isAccessibilitySize {
                    title
                    date
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        title
                        Spacer(minLength: 8)
                        date
                    }
                }
                byline
                snippet
                if hit.isDeleted {
                    note("chat.deleted", symbol: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("search.row.\(hit.chat.ref).\(hit.id)")
    }

    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(hit.chat.displayTitle)
                .font(.headline)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .layoutPriority(1)
            if hit.chat.showsDeletedAccountMarker {
                DeletedAccountMarker()
            }
        }
    }

    private var date: some View {
        Text(RelativeDate.string(for: hit.date))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    /// The sender, and the topic for a forum hit.
    @ViewBuilder
    private var byline: some View {
        let sender = hit.senderName?.nonBlank
        let topic = hit.topicTitle?.nonBlank
        if sender != nil || topic != nil {
            HStack(spacing: 6) {
                if let sender {
                    Text(verbatim: sender)
                        .foregroundStyle(.primary)
                }
                if let topic {
                    HStack(spacing: 2) {
                        Image(systemName: "number")
                            .accessibilityHidden(true)
                        Text(verbatim: topic)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .lineLimit(1)
        }
    }

    /// The text with the matched words marked. A hit found only in a voice message's transcript says so,
    /// since the transcript itself is not part of the hit.
    @ViewBuilder
    private var snippet: some View {
        let text = hit.text?.nonBlank
        if let text {
            Text(Self.attributed(SearchSnippet(text, query: query)))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 6 : 3)
        }
        if hit.matchedIn == "transcript" {
            note("search.matchedTranscript", symbol: "waveform")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if text == nil {
            note("search.noText", symbol: "text.bubble")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    /// Not a `Label`: a list gives a label's icon a column of its own, out of line with the text above.
    private func note(_ key: LocalizedStringKey, symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(key)
        }
    }

    /// The snippet with every matched word in bold, in the primary colour, on a tint of the accent colour.
    static func attributed(_ snippet: SearchSnippet) -> AttributedString {
        var result = AttributedString(snippet.text)
        for mark in snippet.marks {
            guard let lower = AttributedString.Index(mark.lowerBound, within: result),
                  let upper = AttributedString.Index(mark.upperBound, within: result) else { continue }
            result[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
            result[lower..<upper].foregroundColor = .primary
            result[lower..<upper].backgroundColor = Color.accentColor.opacity(0.25)
        }
        return result
    }
}
