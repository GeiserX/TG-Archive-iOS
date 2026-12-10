import SwiftUI

/// Account or share link, for the server chosen on the connect screen.
struct SignInView: View {
    let server: ServerAddress
    let reason: EndReason?
    var onChangeServer: () -> Void

    @Environment(SessionStore.self) private var store
    @State private var model: SignInModel
    @FocusState private var focus: Field?
    @State private var formSize: CGSize?
    @State private var formViewportSize: CGSize?
    @State private var turning = false
    @ScaledMetric(relativeTo: .body) private var fullFormHeight: CGFloat = 480

    private enum Field: Hashable { case username, password, token }

    /// The space the form's scroll view gives its content, in whole points: its size and the bottom inset the
    /// keyboard adds.
    private struct FormViewport: Equatable {
        let width: Int
        let height: Int
        let bottomInset: Int

        init(_ geometry: ScrollGeometry) {
            width = Int(geometry.containerSize.width.rounded())
            height = Int(geometry.containerSize.height.rounded())
            bottomInset = Int(geometry.contentInsets.bottom.rounded())
        }
    }

    init(server: ServerAddress, prefilledToken: String?, reason: EndReason?, username: String?,
         onChangeServer: @escaping () -> Void) {
        self.server = server
        self.reason = reason
        self.onChangeServer = onChangeServer
        _model = State(initialValue: SignInModel(prefilledToken: prefilledToken, username: username))
    }

    var body: some View {
        NavigationStack {
            signInForm
                .navigationTitle(Text("signin.title"))
                .navigationBarTitleDisplayMode(.inline)
                .errorBanner(model.error?.message)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: onChangeServer) { Text("signin.changeServer") }
                            .disabled(store.isSigningIn)
                            .accessibilityIdentifier("signin.changeServer")
                    }
                }
        }
    }

    @ViewBuilder private var signInForm: some View {
        if DeviceLayout.isPad {
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    form
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            if pinsSubmit && focus != .token { pinnedSubmit }
                        }
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { formViewportSize = $0 }
                        .task(id: focusedTokenViewport) {
                            guard focusedTokenViewport != nil else { return }
                            // Form can reset its scroll offset while the keyboard and pane are still moving.
                            try? await Task.sleep(for: .milliseconds(300))
                            guard !Task.isCancelled, focusedTokenViewport != nil else { return }
                            proxy.scrollTo(Field.token, anchor: .center)
                        }
                    if pinsSubmit && focus == .token { pinnedSubmit }
                }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { formSize = $0 }
            }
        } else {
            ScrollViewReader { proxy in
                form
                    // A turn can leave the focused field behind the landscape keyboard. The form's own scroll view
                    // reports its new size and keyboard inset once it has applied them, so the field is centred
                    // then. The scroll offset is not part of the key: a scroll by hand never moves the form back.
                    // A scroll while the turn still animates can stall that animation, and the system keyboard
                    // then drops the field, so during a turn the field is centred when the turn ends.
                    .onScrollGeometryChange(for: FormViewport.self) { FormViewport($0) } action: { _, _ in
                        guard !turning, let focus else { return }
                        proxy.scrollTo(focus, anchor: .center)
                    }
                    .background {
                        TurnObserver { turning = true } ended: {
                            turning = false
                            guard let focus else { return }
                            proxy.scrollTo(focus, anchor: .center)
                        }
                    }
            }
        }
    }

    private var form: some View {
        Form {
            if let notice {
                Section {
                    Label { Text(notice) } icon: { Image(systemName: "info.circle") }
                        .accessibilityIdentifier("signin.notice")
                }
            }

            Section {
                LabeledContent {
                    Text(verbatim: server.host)
                        .accessibilityIdentifier("signin.server")
                } label: {
                    Text("signin.server")
                }
            } footer: {
                Text("signin.server.footer")
            }

            Section {
                Picker(selection: $model.method) {
                    Text("signin.method.account").tag(SignInModel.Method.account)
                    Text("signin.method.link").tag(SignInModel.Method.shareLink)
                } label: {
                    Text("signin.method")
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("signin.method")
            }

            credentials

            if !pinsSubmit {
                Section {
                    submitButton
                } footer: {
                    Text("signin.footer.oneSession")
                }
            }
        }
        .readableContentWidth()
    }

    private var pinsSubmit: Bool {
        DeviceLayout.isPad && focus != nil && (formSize?.height ?? .infinity) < fullFormHeight
    }

    private var focusedTokenViewport: CGSize? {
        pinsSubmit && focus == .token ? formViewportSize : nil
    }

    private var pinnedSubmit: some View {
        submitButton
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(maxWidth: ReadableWidth.form)
            .frame(maxWidth: .infinity)
            .background(.regularMaterial)
    }

    private var submitButton: some View {
        Button(action: submit) {
            HStack {
                Text("signin.submit")
                Spacer()
                if store.isSigningIn {
                    ProgressView()
                }
            }
        }
        .disabled(!model.canSubmit || store.isSigningIn)
        .accessibilityIdentifier("signin.submit")
    }

    @ViewBuilder private var credentials: some View {
        switch model.method {
        case .account:
            Section {
                TextField(text: $model.username, prompt: Text("signin.username")) {
                    Text("signin.username")
                }
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focus, equals: .username)
                .onSubmit { focus = .password }
                .accessibilityIdentifier("signin.username")
                .id(Field.username)

                SecureField(text: $model.password, prompt: Text("signin.password")) {
                    Text("signin.password")
                }
                .textContentType(.password)
                .submitLabel(.go)
                .focused($focus, equals: .password)
                .onSubmit(submit)
                .accessibilityIdentifier("signin.password")
                .id(Field.password)
            }
        case .shareLink:
            Section {
                TextField(text: $model.token, prompt: Text("signin.token.prompt"), axis: .vertical) {
                    Text("signin.token")
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .lineLimit(1...4)
                .focused($focus, equals: .token)
                .accessibilityIdentifier("signin.token")
                .id(Field.token)
            } footer: {
                Text("signin.token.footer")
            }
        }
    }

    /// Why the user is here, when it is not their own choice.
    private var notice: String? {
        switch reason {
        case .expired: return String(localized: "signin.notice.expired")
        case .ended: return String(localized: "api.error.unauthorized")
        case nil:
            return store.lastSignOutWasLocalOnly ? String(localized: "signin.notice.localSignOut") : nil
        }
    }

    private func submit() {
        focus = nil
        Task { @MainActor in
            await model.submit(using: store)
        }
    }
}

/// Reports when the window starts to turn and when the turn's animation has finished.
private struct TurnObserver: UIViewControllerRepresentable {
    var began: () -> Void
    var ended: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.began = began
        controller.ended = ended
    }

    final class Controller: UIViewController {
        var began: () -> Void = {}
        var ended: () -> Void = {}

        override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            began()
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.ended() }
        }
    }
}
