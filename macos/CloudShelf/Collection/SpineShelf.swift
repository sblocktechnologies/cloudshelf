import SwiftUI

/// Pure geometry for the spine shelf. Objects keep their physical proportions at one scale.
nonisolated enum ShelfLayout {
    static let gap = 2.0
    static let selectedScale = 1.10
    static let minimumSpine = 6.0

    /// Points per millimetre so the tallest emphasized object fits, staying close to 1 pt/mm.
    static func pointsPerMm(availableHeight: Double, tallestMm: Double) -> Double {
        guard availableHeight > 0, tallestMm > 0 else { return 1 }
        return min(max(availableHeight / (tallestMm * selectedScale), 0.6), 2.4)
    }

    static func spineWidth(_ size: PhysicalSize, scale: Double) -> Double {
        max(size.depthMm * scale, minimumSpine)
    }

    /// The selected slot reserves the full emphasized cover width, so neighbours move aside.
    static func slotWidths(_ sizes: [PhysicalSize], selected: Int?, scale: Double) -> [Double] {
        sizes.indices.map { i in
            i == selected ? sizes[i].widthMm * scale * selectedScale : spineWidth(sizes[i], scale: scale)
        }
    }

    static func origins(_ widths: [Double], gap: Double = gap) -> [Double] {
        var x = 0.0
        return widths.map { w in
            defer { x += w + gap }
            return x
        }
    }

    /// Horizontal offset that puts the middle of slot `index` at the middle of the view.
    static func centeringOffset(index: Int, origins: [Double], widths: [Double], viewWidth: Double) -> Double {
        guard origins.indices.contains(index) else { return 0 }
        return viewWidth / 2 - (origins[index] + widths[index] / 2)
    }

    /// Slots that intersect the view, plus a margin so objects slide in instead of popping.
    static func visible(origins: [Double], widths: [Double], offset: Double, viewWidth: Double, margin: Double = 200) -> [Int] {
        origins.indices.filter { i in
            let left = origins[i] + offset
            return left + widths[i] > -margin && left < viewWidth + margin
        }
    }
}

/// Stable per-title hue, so generated spines keep their colour across launches.
nonisolated func stableHue(_ text: String) -> Double {
    var hash: UInt32 = 5381
    for scalar in text.unicodeScalars { hash = (hash &* 33) &+ scalar.value }
    return Double(hash % 360) / 360
}

struct SpineShelfView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage("shelf.filter") private var filter = "recent"
    @AppStorage("shelf.selected") private var selectedID = ""
    @FocusState private var focused: Bool
    @State private var hovering = false
    @State private var scrollMonitor: Any?
    @State private var scrollAccumulator = 0.0
    @State private var dragStart: (index: Int, steps: Int)?

    private static let dragStep = 26.0
    private static let scrollStep = 22.0

    private var libraries: [Library] {
        app.libraries.filter { !app.shelfEntries(for: $0).isEmpty }
    }

    private var entries: [ShelfEntry] {
        if filter == "recent" {
            let recent = app.recentEntries()
            if !recent.isEmpty { return recent }
        }
        if filter == "added" {
            let added = app.recentlyAddedEntries()
            if !added.isEmpty { return added }
        }
        let libs = filter == "all" || filter == "recent" || filter == "added" ? libraries : libraries.filter { $0.id == filter }
        return libs.flatMap { app.shelfEntries(for: $0) }
    }

    var body: some View {
        let entries = entries
        let selected = entries.firstIndex { $0.id == selectedID } ?? 0
        VStack(spacing: 0) {
            if !(entries.isEmpty && app.isLoading) { header(count: entries.count) }
            if entries.isEmpty {
                if !app.isLoading {
                    ContentUnavailableView("Nothing on this shelf", systemImage: "books.vertical")
                } else {
                    Spacer()
                }
            } else {
                shelf(entries, selected: selected)
                info(entries[selected])
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(wall)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { move(-1, in: entries); return .handled }
        .onKeyPress(.rightArrow) { move(1, in: entries); return .handled }
        .onKeyPress(.return) { openSelected(entries); return .handled }
        .onHover { hovering = $0 }
        .onAppear { installScrollMonitor() }
        .task {
            // Focus only sticks once the view is in its window.
            try? await Task.sleep(for: .milliseconds(150))
            focused = true
        }
        .onDisappear { removeScrollMonitor() }
    }

    // MARK: Pieces

    private func header(count: Int) -> some View {
        HStack {
            Picker("Collection", selection: $filter) {
                Text("Recent").tag("recent")
                Text("Recently added").tag("added")
                Text("All collections").tag("all")
                ForEach(libraries) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .labelsHidden()
            Text("\(count) editions").foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
    }

    private func shelf(_ entries: [ShelfEntry], selected: Int) -> some View {
        GeometryReader { geo in
            let sizes = entries.map(\.size)
            // A narrow screen (a phone held upright) is taller than the shelf can use: at full height
            // the selected cover would fill the width and hide its neighbours.
            let available = min(geo.size.height - 28, sizeClass == .compact ? geo.size.width * 0.95 : .infinity)
            let scale = ShelfLayout.pointsPerMm(availableHeight: available, tallestMm: sizes.map(\.heightMm).max() ?? 200)
            let widths = ShelfLayout.slotWidths(sizes, selected: selected, scale: scale)
            let origins = ShelfLayout.origins(widths)
            let offset = ShelfLayout.centeringOffset(index: selected, origins: origins, widths: widths, viewWidth: geo.size.width)
            let visible = ShelfLayout.visible(origins: origins, widths: widths, offset: offset, viewWidth: geo.size.width)
            ZStack(alignment: .bottomLeading) {
                ForEach(visible, id: \.self) { i in
                    ShelfObject(entry: entries[i], size: sizes[i], scale: scale, isSelected: i == selected)
                        .frame(width: widths[i], alignment: .bottom)
                        .offset(x: origins[i] + offset, y: -18)
                        .onTapGesture { select(i, in: entries) }
                        .simultaneousGesture(TapGesture(count: 2).onEnded { select(i, in: entries); openSelected(entries) })
                        .contextMenu { EntryMenu(entry: entries[i]) }
                }
                ShelfLedge()
                    .frame(width: geo.size.width, height: 18)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .bottomLeading)
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 6)
                .onChanged { value in
                    let start = dragStart ?? (selected, 0)
                    let steps = Int((-value.translation.width / Self.dragStep).rounded(.towardZero))
                    if steps != start.steps {
                        select(start.index + steps, in: entries)
                    }
                    dragStart = (start.index, steps)
                }
                .onEnded { _ in dragStart = nil })
            .animation(.spring(duration: 0.32, bounce: 0.12), value: selected)
        }
    }

    private func info(_ entry: ShelfEntry) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title).font(.title2.weight(.semibold)).lineLimit(1)
                if let subtitle = entry.subtitle { Text(subtitle).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            Button { app.open(entry, openWindow: openWindow) } label: { Label("Open", systemImage: "play.fill").fixedSize() }
                .buttonStyle(.borderedProminent).tint(Theme.gold)
            NavigationLink(value: entry.navigationValue) { Text("Details").fixedSize() }
        }
        .controlSize(.large)
        .padding(.horizontal, 28)
        .padding(.vertical, 18)
    }

    private var wall: some View {
        ZStack {
            Theme.background
            RadialGradient(colors: [Color(white: 0.16), .clear], center: .init(x: 0.5, y: 0.35), startRadius: 20, endRadius: 700)
        }
        .ignoresSafeArea()
    }

    // MARK: Selection

    private func select(_ index: Int, in entries: [ShelfEntry]) {
        guard !entries.isEmpty else { return }
        let clamped = min(max(index, 0), entries.count - 1)
        if entries[clamped].id != selectedID { selectedID = entries[clamped].id }
        focused = true
    }

    private func move(_ delta: Int, in entries: [ShelfEntry]) {
        let current = entries.firstIndex { $0.id == selectedID } ?? 0
        select(current + delta, in: entries)
    }

    private func openSelected(_ entries: [ShelfEntry]) {
        guard let entry = entries.first(where: { $0.id == selectedID }) ?? entries.first else { return }
        app.open(entry, openWindow: openWindow)
    }

    /// Trackpad and mouse-wheel scrolling over the shelf steps through editions.
    private func installScrollMonitor() {
        #if os(macOS)
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let horizontal = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
            let delta = Double(horizontal ? event.scrollingDeltaX : event.scrollingDeltaY)
            let precise = event.hasPreciseScrollingDeltas
            let began = event.phase == .began
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard hovering else { return false }
                if began { scrollAccumulator = 0 }
                scrollAccumulator += precise ? delta : delta * Self.scrollStep
                let steps = Int((scrollAccumulator / Self.scrollStep).rounded(.towardZero))
                if steps != 0 {
                    scrollAccumulator -= Double(steps) * Self.scrollStep
                    move(-steps, in: entries)
                }
                return true
            }
            return consumed ? nil : event
        }
        #endif
    }

    private func removeScrollMonitor() {
        #if os(macOS)
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        #endif
    }
}

/// One standing object: a spine, or the cover when selected.
struct ShelfObject: View {
    let entry: ShelfEntry
    let size: PhysicalSize
    let scale: Double
    let isSelected: Bool

    var body: some View {
        let height = size.heightMm * scale
        ZStack(alignment: .bottom) {
            if isSelected {
                CoverFace(entry: entry, width: size.widthMm * scale, height: height)
                    .transition(.asymmetric(insertion: .modifier(active: FlipOpen(angle: -82), identity: FlipOpen(angle: 0)),
                                            removal: .opacity))
            } else {
                SpineFace(entry: entry, width: ShelfLayout.spineWidth(size, scale: scale), height: height)
                    .transition(.opacity)
            }
        }
        .frame(height: height * ShelfLayout.selectedScale, alignment: .bottom)
        // Offline editions get the green dot in the ledge fascia below them, as on Android.
        .overlay(alignment: .bottom) { OfflineDot(entry: entry).offset(y: 13) }
    }
}

/// Rotates the cover out from the spine edge like pulling a book from the shelf.
struct FlipOpen: ViewModifier {
    let angle: Double

    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.6)
    }
}

struct CoverFace: View {
    let entry: ShelfEntry
    let width: Double
    let height: Double

    var body: some View {
        RemoteImage(url: entry.cover, maxPixel: Int(max(width, height) * 2.5), contentMode: .fill) {
            GeneratedCover(title: entry.title)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .overlay(alignment: .leading) {
            LinearGradient(colors: [.white.opacity(0.25), .black.opacity(0.3), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: 8)
        }
        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Theme.gold.opacity(0.7), lineWidth: 1.5))
        .scaleEffect(ShelfLayout.selectedScale, anchor: .bottom)
        .shadow(color: .black.opacity(0.65), radius: 16, y: 10)
    }
}

struct SpineFace: View {
    let entry: ShelfEntry
    let width: Double
    let height: Double

    var body: some View {
        Group {
            if let url = entry.spine {
                PanelImage(url: url, panel: entry.spinePanel, width: width, height: height) {
                    GeneratedSpine(title: entry.title, width: width, height: height)
                }
            } else {
                GeneratedSpine(title: entry.title, width: width, height: height)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 1.5))
        .overlay {
            // Rounded light across the spine so it reads as a solid edge.
            LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0),
                                   .init(color: .white.opacity(0.12), location: 0.35),
                                   .init(color: .clear, location: 0.6),
                                   .init(color: .black.opacity(0.4), location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .shadow(color: .black.opacity(0.5), radius: 3, x: 2, y: 2)
    }
}

/// Shows a spine's art at the spine's shape. Never stretched and never cut: art of another shape is fitted
/// and its outermost row or column fills the space left (`SpineArt.extended`).
struct PanelImage<Placeholder: View>: View {
    let url: URL
    let panel: PanelBounds?
    let width: Double
    let height: Double
    @ViewBuilder var placeholder: () -> Placeholder

    @Environment(AppModel.self) private var app
    @State private var image: PlatformImage?

    var body: some View {
        Group {
            if let image {
                Image(platformImage: image).resizable().interpolation(.high)
            } else {
                placeholder()
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .task(id: url) {
            image = nil
            guard let loader = app.images, height > 0 else { return }
            for attempt in 0..<3 {
                do {
                    let loaded = try await loader.image(url, maxPixel: Int(max(width, height) * 2))
                    image = PackageScene.image(loaded, panel: panel, aspect: width / height, extend: true) ?? loaded
                    return
                } catch is CancellationError {
                    return
                } catch {
                    try? await Task.sleep(for: .seconds(Double(attempt + 1)))
                }
            }
        }
    }
}

/// Generated label for editions without spine art: colour from the title, vertical title text.
struct GeneratedSpine: View {
    let title: String
    let width: Double
    let height: Double

    var body: some View {
        let hue = stableHue(title)
        ZStack {
            LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.42),
                                    Color(hue: hue, saturation: 0.55, brightness: 0.24)],
                           startPoint: .top, endPoint: .bottom)
            Text(title)
                .font(.system(size: max(min(width * 0.45, 15), 7), weight: .semibold, design: .serif))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: max(height - 16, 10))
                .rotationEffect(.degrees(90))
                .fixedSize()
        }
    }
}

struct ShelfLedge: View {
    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Theme.shelf.opacity(1), Color(red: 0.14, green: 0.1, blue: 0.06)],
                           startPoint: .top, endPoint: .bottom)
            Rectangle().fill(.white.opacity(0.12)).frame(height: 1)
        }
        .shadow(color: .black.opacity(0.6), radius: 10, y: 6)
    }
}
