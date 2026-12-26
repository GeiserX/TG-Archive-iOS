import SwiftUI

/// One error sentence pinned to the top of a screen, with an optional Retry and an optional close button.
/// Every screen shows its errors this way: `.errorBanner(model.error, retry: { ... })`. The model keeps its error until
/// the retry has an answer, so the banner stays and its button shows the try.
struct ErrorBanner: View {
    let message: String
    var retry: (() async -> Void)?
    var dismiss: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            Label {
                Text(message)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("banner.message")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let retry {
                RetryButton(action: retry)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("banner.retry")
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .accessibilityLabel(Text("banner.dismiss"))
                }
                .accessibilityIdentifier("banner.dismiss")
            }
        }
        .font(.subheadline)
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal)
        .padding(.top, 4)
        .accessibilityElement(children: .contain)
    }
}

/// The space at the top of a thread that the banner covers when the thread stands at its top. It is always there, so
/// the banner hides no message and moves none. As high as the banner with the longest sentence that comes with a Retry.
/// At the accessibility sizes that would be up to a whole screen, so there it takes nothing.
struct ErrorBannerRoom: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if !dynamicTypeSize.isAccessibilitySize {
            ErrorBanner(message: APIError.server(status: 500, detail: nil).message, retry: {})
                .hidden()
                .accessibilityHidden(true)
        }
    }
}

/// Retry, which turns into progress while it tries. A try that fails at once still shows for a moment, or a tap would
/// seem to do nothing.
struct RetryButton: View {
    let action: () async -> Void
    @State private var isTrying = false

    static let shows: Duration = .milliseconds(700)

    var body: some View {
        Button {
            isTrying = true
            Task {
                async let shown: Void? = try? Task.sleep(for: Self.shows)
                await action()
                _ = await shown
                isTrying = false
            }
        } label: {
            Text("banner.retry")
                .opacity(isTrying ? 0 : 1)
                .overlay { if isTrying { ProgressView() } }
        }
        .disabled(isTrying)
        .accessibilityLabel(Text("banner.retry"))
    }
}

extension View {
    /// Shows `message` in a banner above the content; nothing when it is nil.
    func errorBanner(_ message: String?, retry: (() async -> Void)? = nil, dismiss: (() -> Void)? = nil) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            if let message {
                ErrorBanner(message: message, retry: retry, dismiss: dismiss)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.default, value: message)
    }

    /// Shows the error over the top of a thread. The banner is no part of the thread's layout: as an inset, one that came
    /// or went moved the messages by its height. VoiceOver reads it before them. One too tall for the thread scrolls,
    /// so that Retry stays in reach at the largest text sizes.
    func errorBannerOverThread(_ error: APIError?, retry: @escaping () async -> Void) -> some View {
        let shown = error.flatMap { $0.isCancellation ? nil : $0 }
        return overlay(alignment: .top) {
            ZStack(alignment: .top) {
                if let shown {
                    let banner = ErrorBanner(message: shown.message, retry: shown.canRetry ? retry : nil)
                    ViewThatFits(in: .vertical) {
                        banner
                        ScrollView { banner }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilitySortPriority(1)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.default, value: shown?.message)
        }
    }

    /// Shows an `APIError`'s sentence, with Retry when it can help. A cancelled request is not an error worth showing.
    func errorBanner(_ error: APIError?, retry: (() async -> Void)? = nil, dismiss: (() -> Void)? = nil) -> some View {
        errorBanner(error.flatMap { $0.isCancellation ? nil : $0.message }, retry: error?.canRetry == true ? retry : nil, dismiss: dismiss)
    }
}

#Preview {
    NavigationStack {
        List { Text(verbatim: "Content") }
            .errorBanner(APIError.transport(.notConnectedToInternet), retry: {})
    }
}
