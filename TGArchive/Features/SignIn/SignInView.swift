import SwiftUI

/// Account or share link, for the server chosen on the connect screen.
struct SignInView: View {
    let server: ServerAddress
    let reason: EndReason?
    var onChangeServer: () -> Void

    @Environment(SessionStore.self) private var store
    @State private var model: SignInModel
    @FocusState private var focus: Field?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var formSize: CGSize?
    @State private var formViewportSize: CGSize?
    /// The Share Link field's height in whole points. A long token wraps and grows the field downwards.
    @State private var tokenHeight = 0
    @ScaledMetric(relativeTo: .body) private var fullFormHeight: CGFloat = 480

    private enum Field: Hashable { case username, password, token }

    /// On an iPad, the focused field and the space the form has above Sign In.
    private struct FocusedViewport: Equatable {
        let field: Field
        let size: CGSize?
    }

    /// The space the form's scroll view gives its content, in whole points: its size and the bottom inset the
    /// keyboard adds.
    struct FormViewport: Equatable {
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
                .errorBanner(model.error?.message, until: model.error?.retryAt, retry: retry)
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
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { formViewportSize = $0 }
                        // The focused field in the middle leaves room for the row after it.
                        .task(id: focusedViewport) {
                            guard let focusedViewport else { return }
                            // Form can reset its scroll offset while the keyboard and pane are still moving.
                            try? await Task.sleep(for: .milliseconds(300))
                            guard !Task.isCancelled else { return }
                            proxy.scrollTo(focusedViewport.field, anchor: .center)
                        }
                    if pinsSubmit { pinnedSubmit }
                }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { formSize = $0 }
            }
        } else {
            ScrollViewReader { proxy in
                form
                    // A turn can leave the focused field behind the landscape keyboard. The form's own scroll view
                    // reports its new size and keyboard inset once it has applied them, so the field is centred
                    // then. The scroll offset is not part of the key: a scroll by hand never moves the form back.
                    .onScrollGeometryChange(for: FormViewport.self) { FormViewport($0) } action: { _, _ in
                        guard let focus else { return }
                        proxy.scrollTo(focus, anchor: .center)
                    }
                    // A pasted or typed token can wrap to more lines and push the field's bottom behind the keyboard.
                    // A scroll by hand never changes the height, so this never moves the form back either.
                    .onChange(of: tokenHeight) {
                        guard focus == .token else { return }
                        proxy.scrollTo(Field.token, anchor: .center)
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
                    Text(verbatim: server.hostAndPort)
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

    private var focusedViewport: FocusedViewport? {
        guard pinsSubmit, let focus else { return nil }
        return FocusedViewport(field: focus, size: formViewportSize)
    }

    private var pinnedSubmit: some View {
        submitButton
            // White on the dark appearance's pale accent reads at 1.9:1.
            .foregroundStyle(model.canSubmit ? AnyShapeStyle(Color.onAccent) : AnyShapeStyle(.secondary))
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

                passwordRow
                    .id(Field.password)
            } footer: {
                Text("signin.password.footer")
            }
        case .shareLink:
            Section {
                TextField(text: $model.token, prompt: Text("signin.token.prompt"), axis: .vertical) {
                    Text("signin.token")
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                // A field that wraps takes Return as a line break, so the break goes out again and signs in.
                .onChange(of: model.token) { before, typed in
                    guard SignInModel.isReturn(typed, in: before) else { return }
                    model.token = before
                    submit()
                }
                .lineLimit(1...4)
                // Without it, a paste after a turn could size the field's row for the whole unwrapped token, and
                // centring that tall row put the field behind the navigation bar.
                .fixedSize(horizontal: false, vertical: true)
                .focused($focus, equals: .token)
                .onGeometryChange(for: Int.self) { Int($0.size.height.rounded()) } action: { tokenHeight = $0 }
                .accessibilityIdentifier("signin.token")
                .id(Field.token)
            } footer: {
                Text("signin.token.footer")
            }
        }
    }

    /// The password, hidden unless the user shows it, with a paste button beside it. A long press inside a
    /// secure field does not always offer Paste, and a hidden paste cannot be checked.
    /// At accessibility sizes the buttons go under the field, which needs the whole width.
    private var passwordRow: some View {
        let row = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .trailing)) : AnyLayout(HStackLayout())
        return row {
            Group {
                if model.revealsPassword {
                    TextField(text: $model.password, prompt: Text("signin.password")) {
                        Text("signin.password")
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                } else {
                    SecureField(text: $model.password, prompt: Text("signin.password")) {
                        Text("signin.password")
                    }
                }
            }
            .textContentType(.password)
            .submitLabel(.go)
            .focused($focus, equals: .password)
            .onSubmit(submit)
            .accessibilityIdentifier("signin.password")

            HStack {
                ClearButton(text: $model.password) { focus = .password }
                    .accessibilityIdentifier("signin.password.clear")

                Button {
                    let wasFocused = focus == .password
                    model.revealsPassword.toggle()
                    // Swapping the field drops the keyboard; put it back where it was.
                    if wasFocused { focus = .password }
                } label: {
                    Image(systemName: model.revealsPassword ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(model.revealsPassword ? "signin.password.hide" : "signin.password.show"))
                .accessibilityIdentifier("signin.password.reveal")

                PasteButton(payloadType: String.self) { strings in
                    Task { @MainActor in model.pastePassword(strings) }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("signin.password.paste")
            }
        }
    }

    /// Why the user is here, when it is not their own choice.
    private var notice: String? {
        switch reason {
        case .expired: return String(localized: "signin.notice.expired")
        case .ended: return String(localized: "api.error.unauthorized")
        case nil:
            return store.signOutUnconfirmedAt == server ? String(localized: "signin.notice.localSignOut") : nil
        }
    }

    private var retry: (() async -> Void)? {
        // Locked out, it counts down until the server takes another try.
        guard model.error?.canRetry == true, model.canSubmit || model.isLockedOut else { return nil }
        return {
            focus = nil
            await model.submit(using: store, retrying: true)
        }
    }

    private func submit() {
        focus = nil
        Task { @MainActor in
            await model.submit(using: store)
        }
    }
}
