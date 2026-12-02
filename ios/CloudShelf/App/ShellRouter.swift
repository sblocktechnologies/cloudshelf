import Observation
import SwiftUI

/// The browse routes, as Android's `CloudShelfNavHost` lists them. The shelf is the root and has no case.
nonisolated enum Route: Hashable, Sendable {
    case collections
    case activity
    case search
    case library(String)
    case item(String)
    case activityItem(String)
    /// nil means no item chosen yet (Android's "_").
    case activityAdd(String?)
    case activityEdit(String)
    case musicState
    case artist(libraryID: String, artistID: String)
    case playlist(String)
    case nowPlaying
    case equalizer
    /// A page a shared view pushed with its own `NavigationLink`. The router only counts it.
    case other

    /// The two places that keep their own stack (`TopLevelDestination` on Android).
    var isTopLevel: Bool { self == .collections || self == .activity }
}

/// What can be open above the bar on the browse screens.
nonisolated enum AppPanel: Hashable, Sendable { case more }

/// The browse stack and the open panel. One per window.
@Observable
final class ShellRouter {
    /// What the `NavigationStack` shows. Pages pushed by shared views are in it too.
    var path = NavigationPath()
    /// One route per page of `path`, kept level with it by `pathChanged`.
    private(set) var stack: [Route] = []
    var panel: AppPanel?
    /// Bumped by the bar's Queue place. Now Playing watches it to open its queue.
    private(set) var queueRequests = 0

    @ObservationIgnored private var saved: [Route: (path: NavigationPath, stack: [Route])] = [:]
    /// How far each screen is scrolled, by route. See `KeptScroll`.
    @ObservationIgnored private var scrollOffsets: [Route: CGFloat] = [:]
    /// Screens with a shelf selection register here. Back clears the selection before it pops.
    @ObservationIgnored private var selectionClearers: [(id: UUID, clear: () -> Bool)] = []

    var current: Route? { stack.last }
    var onShelf: Bool { stack.isEmpty }

    /// Every route with a screen in a stack: the one showing, and the one Collections or Activity
    /// keeps while the other shows. Android keeps a screen's saved state exactly this long.
    var liveRoutes: Set<Route> { Set(stack).union(saved.values.flatMap(\.stack)) }

    func scrollOffset(for route: Route) -> CGFloat { scrollOffsets[route] ?? 0 }

    /// A screen that is leaving still reports its scroll, as it empties. Only a screen of the
    /// showing stack is listened to.
    func setScrollOffset(_ offset: CGFloat, for route: Route) {
        if stack.contains(route) { scrollOffsets[route] = offset }
    }

    private func forgetLeftScreens() {
        let live = liveRoutes
        scrollOffsets = scrollOffsets.filter { live.contains($0.key) }
    }

    func push(_ route: Route) {
        panel = nil
        path.append(route)
        stack.append(route)
    }

    /// The Shelf place, and a reader's return to the shelf: close the panel and pop to the root.
    func showShelf() {
        panel = nil
        guard !stack.isEmpty else { return }
        path = NavigationPath()
        stack = []
        forgetLeftScreens()
    }

    /// Collections and Activity. Only one copy exists, and each keeps its own stack while the other shows.
    func openTopLevel(_ destination: Route) {
        panel = nil
        guard stack.first != destination else { return }
        if let first = stack.first, first.isTopLevel { saved[first] = (path, stack) }
        if let restored = saved.removeValue(forKey: destination) {
            (path, stack) = restored
        } else {
            path = NavigationPath([destination])
            stack = [destination]
        }
        forgetLeftScreens()
    }

    /// Search opens over whatever is showing, once.
    func openSearch() {
        panel = nil
        if current != .search { push(.search) }
    }

    func pop() {
        guard !stack.isEmpty else { return }
        path.removeLast()
        stack.removeLast()
        forgetLeftScreens()
    }

    /// Android's Back order: an open panel closes, then a shelf selection clears, then the route pops.
    /// Returns false on the shelf with nothing to close, where Android would leave the app.
    @discardableResult
    func back() -> Bool {
        if panel != nil { panel = nil; return true }
        if let top = selectionClearers.last, top.clear() { return true }
        guard !stack.isEmpty else { return false }
        pop()
        return true
    }

    func togglePanel(_ which: AppPanel) { panel = panel == which ? nil : which }

    func requestQueue() {
        panel = nil
        queueRequests += 1
    }

    /// Shows a transient message above the bar.
    func show(_ message: String) { ShelfMessages.shared.show(message) }

    /// Call when `path.count` changes. A swipe back or a shared view's link changes the path directly.
    func pathChanged() {
        while stack.count > path.count { stack.removeLast() }
        while stack.count < path.count { stack.append(.other) }
        panel = nil
        forgetLeftScreens()
    }

    func registerSelection(_ id: UUID, clear: @escaping () -> Bool) {
        selectionClearers.removeAll { $0.id == id }
        selectionClearers.append((id, clear))
    }

    func unregisterSelection(_ id: UUID) { selectionClearers.removeAll { $0.id == id } }

    // MARK: Bar state. Only one place is lit: an open panel takes the light from the screen behind it.

    var shelfLit: Bool { panel == nil && onShelf }
    var collectionsLit: Bool {
        guard panel == nil, let current else { return false }
        if case .library = current { return true }
        return current == .collections
    }
    var searchLit: Bool { panel == nil && current == .search }
    var activityLit: Bool {
        guard panel == nil, let current else { return false }
        switch current {
        case .activity, .activityItem, .activityAdd, .activityEdit: return true
        default: return false
        }
    }
}

extension EnvironmentValues {
    @Entry var shellRouter: ShellRouter? = nil
}

/// Keeps a screen's scroll for as long as its route is in a stack. Collections and Activity each
/// keep their stack while the other shows (`restoreState` in Android's `navigateTopLevel`), but
/// their screens are built again on the way back, so the offset is put back here.
struct KeptScroll: ViewModifier {
    let route: Route

    @Environment(\.shellRouter) private var router
    @State private var position = ScrollPosition()
    /// False until the kept offset has been put back, or there was none.
    @State private var restored = false

    private struct Extent: Equatable {
        var offset: CGFloat
        /// How far the content can scroll.
        var room: CGFloat
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: Extent.self) { geometry in
                Extent(offset: geometry.contentOffset.y, room: geometry.contentSize.height - geometry.containerSize.height)
            } action: { _, now in
                guard let router else { return }
                if restored {
                    router.setScrollOffset(now.offset, for: route)
                    return
                }
                // The list fills in after the screen appears. The offset goes back once there is room for it.
                let kept = router.scrollOffset(for: route)
                if kept <= 0 || abs(now.offset - kept) < 1 {
                    restored = true
                } else if now.room >= kept {
                    position = ScrollPosition(y: kept)
                }
            }
            .task {
                guard let kept = router?.scrollOffset(for: route), kept > 0 else {
                    restored = true
                    return
                }
                // A list that is whole on its first pass reports no change of its size.
                try? await Task.sleep(for: .milliseconds(50))
                if !restored { position = ScrollPosition(y: kept) }
                // A list that came back shorter never has the room. It starts where it is.
                try? await Task.sleep(for: .seconds(3))
                restored = true
            }
    }
}

/// The top bar of a pushed screen: Back at the top left, then the title. Android draws its own
/// top bars, so these screens hide the system navigation bar.
struct ShellTopBar<Title: View>: View {
    var onBack: () -> Void
    @ViewBuilder var title: () -> Title

    @Environment(\.appColors) private var colors

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onBack) {
                Image(systemName: "arrow.left").font(.system(size: 20, weight: .medium))
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .inputFocus(cornerRadius: 24, action: onBack)
            .accessibilityLabel("Back")
            .accessibilityIdentifier("nav-back")
            title()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 64)
        .foregroundStyle(colors.onSurface)
        .background(colors.surfaceContainerLow.ignoresSafeArea(edges: [.top, .horizontal]))
    }
}

/// Shown when a route's id no longer resolves (`MissingDestination` in `MainActivity.kt`).
struct MissingDestination: View {
    var title: String
    var message: String

    @Environment(\.appColors) private var colors
    @Environment(\.shellRouter) private var router

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "exclamationmark.magnifyingglass").font(.system(size: 24)).foregroundStyle(colors.onSurfaceVariant)
            Text(title).shelfText(.headlineSmall).padding(.top, 16)
            Text(message).shelfText(.bodyLarge).foregroundStyle(colors.onSurfaceVariant).multilineTextAlignment(.center)
                .frame(maxWidth: 360).padding(.top, 8).padding(.bottom, 20)
            Button { router?.back() } label: {
                Label("Back", systemImage: "arrow.left").shelfText(.labelLarge)
                    .padding(.horizontal, 24).frame(height: 40)
                    .foregroundStyle(colors.onPrimary)
                    .background(colors.primary, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("missing-back")
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.background)
        .toolbar(.hidden, for: .navigationBar)
    }
}

// The left-edge swipe goes back even on screens that hide the navigation bar, as Android's Back
// gesture does. It is off while a panel is open: Back then closes the panel, and a tap does that here.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1 && !ShellGestures.panelOpen
    }
}

/// What the navigation controller's swipe needs to know, set by the shell.
enum ShellGestures {
    static var panelOpen = false
}
