import SwiftUI

/// First run and after a sign-out from an open server: the server address, or a pasted share link.
struct ConnectView: View {
    /// Set when the user came here from sign-in to change server; shows a Cancel button.
    var onCancel: (() -> Void)?
    /// Called once the store has moved on.
    var onConnected: (() -> Void)?

    @Environment(SessionStore.self) private var store
    @State private var model: ConnectModel
    @FocusState private var addressFocused: Bool
    /// From the address field to the end of Continue.
    @ScaledMetric(relativeTo: .body) private var fieldAndContinue: CGFloat = 250

    private enum Row { case address, proceed }

    static let serverDocs = URL(string: "https://github.com/GeiserX/Telegram-Archive")!
    static let accessDocs = URL(string: "https://github.com/GeiserX/Telegram-Archive/blob/main/docs/viewer/access.md")!

    init(initialAddress: String = "", onCancel: (() -> Void)? = nil, onConnected: (() -> Void)? = nil) {
        _model = State(initialValue: ConnectModel(address: initialAddress))
        self.onCancel = onCancel
        self.onConnected = onConnected
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                form
                    // As on the sign-in form: once the form has the keyboard's space. Continue rests on the keyboard, with
                    // the field above it. Without room for both, the field goes to the middle.
                    .onScrollGeometryChange(for: SignInView.FormViewport.self) { .init($0) } action: { _, viewport in
                        guard addressFocused else { return }
                        let fitsBoth = CGFloat(viewport.height - viewport.bottomInset) > fieldAndContinue + 100
                        proxy.scrollTo(fitsBoth ? Row.proceed : .address, anchor: fitsBoth ? .bottom : .center)
                    }
            }
            .onChange(of: model.isSlow) { _, isSlow in
                if isSlow { AccessibilityNotification.Announcement(String(localized: "connect.slow")).post() }
            }
            .readableContentWidth()
            .errorBanner(errorMessage, until: model.error?.retryAt, retry: retry)
            // An iPad window draws its controls in the top-leading corner. The bar, empty here, keeps the
            // banner below them.
            .toolbar(DeviceLayout.isPad ? .visible : .automatic, for: .navigationBar)
            .toolbar {
                if let onCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            model.cancel()
                            onCancel()
                        } label: {
                            Text("common.cancel")
                        }
                        .accessibilityIdentifier("connect.cancel")
                    }
                }
            }
        }
    }

    private var form: some View {
        Form {
            Section {
                header
            }
            .listRowBackground(Color.clear)
            addressSection
            actionsSection
            demoSection
            if model.needsServerSetup {
                Section {
                    Link(destination: Self.accessDocs) {
                        Label { Text("connect.setup.docs") } icon: { Image(systemName: "book") }
                    }
                }
            }
        }
    }

    private var errorMessage: String? { model.error?.connectMessage }

    private var retry: (() async -> Void)? {
        guard model.error?.canRetry == true else { return nil }
        return {
            addressFocused = false
            if await model.connect(using: store, retrying: true) { onConnected?() }
        }
    }

    private var addressSection: some View {
        Section {
            HStack {
                TextField(text: $model.address, prompt: Text("connect.address.prompt")) {
                    Text("connect.address.label")
                }
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($addressFocused)
                .onSubmit { connect() }
                .accessibilityIdentifier("connect.address")

                ClearButton(text: $model.address) { addressFocused = true }
                    .accessibilityIdentifier("connect.address.clear")
            }
            .id(Row.address)
        } header: {
            Text("connect.address.label")
        } footer: {
            Text("connect.address.footer")
        }
    }

    private var actionsSection: some View {
        Section {
            Button {
                connect()
            } label: {
                HStack {
                    Text("connect.continue")
                    Spacer()
                    if model.isConnecting {
                        ProgressView()
                    }
                }
            }
            .disabled(!model.canConnect)
            .accessibilityIdentifier("connect.continue")
            .id(Row.proceed)

            if model.isSlow {
                Text("connect.slow")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("connect.slow")
            }

            LabeledContent {
                PasteButton(payloadType: String.self) { strings in
                    paste(strings)
                }
                .labelStyle(.titleAndIcon)
                .buttonBorderShape(.capsule)
                .disabled(model.isConnecting)
                .accessibilityIdentifier("connect.paste")
            } label: {
                Text("connect.paste.label")
            }
        } footer: {
            Text("connect.paste.footer")
        }
    }

    private var demoSection: some View {
        Section {
            Button {
                addressFocused = false
                Task { @MainActor in
                    if await model.startDemo(using: store) { onConnected?() }
                }
            } label: {
                Label { Text("connect.demo") } icon: { Image(systemName: "sparkles.rectangle.stack") }
                    .foregroundStyle(model.isConnecting ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
            }
            .disabled(model.isConnecting)
            .accessibilityIdentifier("connect.demo")
        } footer: {
            Text("connect.demo.footer")
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            AppMark()
            Text("app.name")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("root.title")
            Text("connect.intro")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Link(destination: Self.serverDocs) {
                Text("connect.docs")
            }
            .font(.body)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private func paste(_ strings: [String]) {
        addressFocused = false
        Task { @MainActor in
            if await model.paste(strings, using: store) { onConnected?() }
        }
    }

    private func connect() {
        addressFocused = false
        Task { @MainActor in
            if await model.connect(using: store) { onConnected?() }
        }
    }
}

#Preview {
    ConnectView()
        .environment(SessionStore())
}
