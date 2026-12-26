import SwiftUI

/// One error sentence pinned to the top of a screen, with an optional Retry and an optional close button.
/// Every screen shows its errors this way: `.errorBanner(model.error, retry: { ... })`. The model keeps its error until
/// the retry has an answer, so the banner stays and its button shows the try.
struct ErrorBanner: View {
    let message: String
    /// When the server takes the next try, if it said so. Retry counts down to it.
    var until: ContinuousClock.Instant?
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
                RetryButton(until: until, action: retry)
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

/// Content that scrolls when it is higher than the space it gets, so its buttons stay in reach at the largest text
/// sizes.
struct ScrollsWhenTall<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
    }
}

/// Offers its content no more than `height`. Unlike a frame with a maximum, it stays as low as its content.
private struct NoHigher: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: min(proposal.height ?? height, height))) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Retry, which turns into progress while it tries. A try that fails at once still shows for a moment, or a tap would
/// seem to do nothing. When the server asked for a pause, the button shows the time left and works once it is over.
struct RetryButton: View {
    var until: ContinuousClock.Instant?
    var clock: () -> ContinuousClock.Instant = { .now }
    let action: () async -> Void
    @State private var isTrying = false
    @State private var now = ContinuousClock.now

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
                .opacity(isTrying || wait != nil ? 0 : 1)
                // Over the hidden word, so the banner keeps its size while the time runs.
                .overlay {
                    if isTrying {
                        ProgressView()
                    } else if let wait {
                        Text(verbatim: MediaFrame.duration(wait) ?? "").monospacedDigit().fixedSize()
                    }
                }
        }
        .disabled(isTrying || wait != nil)
        .accessibilityLabel(Text("banner.retry"))
        .accessibilityValue(Text(verbatim: wait.map(Self.spoken) ?? ""))
        .task(id: until) {
            while !Task.isCancelled {
                // One look at the clock for what shows and for the end: with two, the end could pass between them, and the
                // button would stay off.
                let read = clock()
                now = read
                guard let until, until > read else { return }
                // At each whole second that is left, the last one at the end itself.
                try? await Task.sleep(until: until - .seconds(Self.seconds(until - read).rounded(.up) - 1))
            }
        }
    }

    /// The whole seconds left, nil once the server takes a try.
    private var wait: Double? {
        guard let until, until > now else { return nil }
        return Self.seconds(until - now).rounded(.up)
    }

    private static func seconds(_ duration: Duration) -> Double { duration / .seconds(1) }

    private static func spoken(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }
}

extension View {
    /// Shows `message` in a banner above the content; nothing when it is nil.
    func errorBanner(_ message: String?, until: ContinuousClock.Instant? = nil, retry: (() async -> Void)? = nil,
                     dismiss: (() -> Void)? = nil) -> some View {
        modifier(BannerInset(banner: message.map { ErrorBanner(message: $0, until: until, retry: retry, dismiss: dismiss) }))
    }

    /// Shows the error over the top of a thread. The banner is no part of the thread's layout: as an inset, one that came
    /// or went moved the messages by its height. VoiceOver reads it before them. One too tall for the thread scrolls,
    /// so that Retry stays in reach at the largest text sizes.
    ///
    /// A `notice` shows there while there is no error, until the reader closes it.
    func errorBannerOverThread(_ error: APIError?, notice: String? = nil, closeNotice: @escaping () -> Void = {},
                               retry: @escaping () async -> Void) -> some View {
        let shown = error.flatMap { $0.isCancellation ? nil : $0 }
        return modifier(BannerOverlay(banner: shown.map {
            ErrorBanner(message: $0.message, until: $0.retryAt, retry: $0.canRetry ? retry : nil)
        } ?? notice.map { ErrorBanner(message: $0, dismiss: closeNotice) }))
    }

    /// Shows an `APIError`'s sentence, with Retry when it can help. A cancelled request is not an error worth showing.
    func errorBanner(_ error: APIError?, retry: (() async -> Void)? = nil, dismiss: (() -> Void)? = nil) -> some View {
        errorBanner(error.flatMap { $0.isCancellation ? nil : $0.message }, until: error?.retryAt,
                    retry: error?.canRetry == true ? retry : nil, dismiss: dismiss)
    }
}

private struct BannerInset: ViewModifier {
    let banner: ErrorBanner?
    /// Of the whole screen. The banner takes half at most, so what is under it stays in reach.
    @State private var height = CGFloat.infinity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if let banner {
                    NoHigher(height: height / 2) { ScrollsWhenTall { banner } }
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .default, value: banner?.message)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
}

private struct BannerOverlay: ViewModifier {
    let banner: ErrorBanner?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            ZStack(alignment: .top) {
                if let banner {
                    ScrollsWhenTall { banner }
                        .accessibilityElement(children: .contain)
                        .accessibilitySortPriority(1)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .default, value: banner?.message)
        }
    }
}

#Preview {
    NavigationStack {
        List { Text(verbatim: "Content") }
            .errorBanner(APIError.transport(.notConnectedToInternet), retry: {})
    }
}
