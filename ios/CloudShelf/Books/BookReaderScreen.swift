import SwiftUI
import UIKit
import WebKit

/// The text reader's screen, laid out as Android's `BookReaderActivity.Reader`: the page alone, edge
/// to edge, with a small page number in its bottom margin. A tap in the middle brings the bar (Shelf,
/// Contents, Search, Display, More) and a strip with the time, the place and a slider through the
/// whole book. The bar and its panels are drawn over the foot of the page, so showing them never
/// reflows it.
struct BookReaderScreen: View {
    let item: MediaItem
    /// Set when the book is a PDF's text edition.
    var pdf: BookReaderModel.PDFTextSource? = nil

    @Environment(AppModel.self) private var app
    @Environment(\.shellRouter) private var router
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: BookReaderModel?

    var body: some View {
        let theme = AppThemeStore.shared.theme
        ZStack {
            theme.page.ignoresSafeArea()
            if let model {
                BookReaderContent(model: model)
            }
        }
        .environment(\.appColors, AppColors(theme))
        .environment(\.readerChromeTheme, theme)
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            guard model == nil else { return model?.start() ?? () }
            let created = BookReaderModel(app: app, item: item, theme: theme, pdf: pdf)
            created.onClose = { toShelf in
                created.destroy()
                if toShelf, let router { router.returnToShelf(app: app) } else { app.presentedReaderID = nil }
            }
            model = created
            created.start()
            created.loadBook()
        }
        .onDisappear { model?.destroy() }
        // A theme picked anywhere reaches this book: the page is drawn again in it.
        .onChange(of: theme) { model?.followAppTheme(theme) }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model?.start()
            case .inactive: model?.pause()
            default:
                model?.pause()
                model?.stop()
            }
        }
    }
}

private struct BookReaderContent: View {
    @Bindable var model: BookReaderModel
    @Environment(\.appColors) private var colors
    @State private var noteTarget: NoteTarget?

    /// What the note editor is writing for: a new highlight or an existing one.
    private struct NoteTarget: Identifiable {
        let id = UUID()
        let quote: String
        let text: String
        let save: (String) -> Void
    }

    private var loaded: Bool { model.book != nil }
    private var illustrated: Bool { model.illustrationMode && model.illustrations != nil }
    private var pageView: Bool { loaded && !model.rsvpMode && !model.illustrationMode }
    /// Search uses the top of the screen and the page below it, so the bar steps aside.
    private var barShown: Bool {
        (!pageView || model.showHeader) && !model.searchOpen && model.selectedParagraph == nil && model.zoomedImage == nil
            && model.editingAnnotationID == nil
    }
    private var pageLabel: String { textPageLabel(model.shownPage, columns: model.textColumns) }
    private var totalPages: Int { model.bookPages * model.textColumns }

    var body: some View {
        ZStack {
            content
            if model.rsvpMode, loaded { rapidReader }
            if model.searchOpen, loaded, !model.rsvpMode { search }
            if let picked = model.selectedParagraph, loaded, !model.rsvpMode { selectionCard(picked) }
            if let id = model.editingAnnotationID, let annotation = model.bookAnnotations.first(where: { $0.id == id }) { annotationBar(annotation) }
            if let image = model.zoomedImage, loaded {
                ReaderZoomedImage(image: image, description: "Picture from \(model.chapterLabel(model.chapter))") { model.zoomedImage = nil }
            }
            if barShown { bar }
            if model.showChapters, let book = model.book { contents(book) }
            if let banner = model.banner { bannerView(banner) }
        }
        .foregroundStyle(colors.onSurface)
        .modifier(RapidReaderRestoration(model: model))
        .onChange(of: model.openNoteID) { _, note in model.noteCovers(note != nil) }
        .onChange(of: barShown) {
            // Panels close with the bar.
            if !barShown {
                if model.showControls { model.setControlsVisible(false) }
                model.showMore = false
            }
        }
        .onChange(of: model.bookAnnotations) { model.paintAnnotations() }
        .onInputCommand { model.handle($0) }
        .fullScreenCover(item: Binding(get: { model.openNoteID.map(NoteID.init) }, set: { model.openNoteID = $0?.id })) { note in
            PageNoteScreen(noteID: note.id, onShelf: {
                model.openNoteID = nil
                model.onClose(true)
            }, onClose: { model.openNoteID = nil })
        }
        .sheet(isPresented: $model.showAnnotations) {
            if let book = model.book {
                NavigationStack {
                    AnnotationsPanel(book: book, annotations: model.bookAnnotations, currentSha: model.revision,
                                     onJump: { model.jump(to: $0) }, onDelete: { model.deleteAnnotation($0.id) })
                        .navigationTitle("Highlights and notes")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.showAnnotations = false } } }
                }
                .presentationDetents([.medium, .large])
            }
        }
        .sheet(item: $noteTarget) { target in
            AnnotationNoteEditor(quote: target.quote, text: target.text, onSave: target.save)
                .presentationDetents([.medium])
        }
    }

    private struct NoteID: Identifiable { let id: String }

    // MARK: Page

    @ViewBuilder private var content: some View {
        if let error = model.error {
            VStack(alignment: .leading, spacing: 12) {
                Text(error).shelfText(.bodyLarge).foregroundStyle(colors.onBackground)
                Button("Retry") { model.loadBook() }
                    .shelfText(.labelLarge).foregroundStyle(colors.onPrimary)
                    .padding(.horizontal, 24).frame(height: 40).background(colors.primary, in: Capsule())
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("reader-retry")
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if !loaded {
            loading
        } else {
            VStack(spacing: 0) {
                // Nothing lives at the top but the thin countdown to the next timed illustration.
                if illustrated { IllustrationCountdownBar(model: model) }
                ZStack(alignment: .bottom) {
                    BookPageHost(model: model)
                    // The page number, small, in the page's bottom margin. The bar shows the place when it is up.
                    if model.settings.pageNumber, !model.illustrationMode, !model.rsvpMode, !model.showHeader, !model.searchOpen,
                       model.selectedParagraph == nil, model.zoomedImage == nil {
                        ReaderPageNumberPill(text: pageLabel, description: "Page \(pageLabel) of \(totalPages). Show the bar") {
                            model.touched()
                            model.showHeader.toggle()
                        }
                        .accessibilityValue(model.pageSettled ? "ready" : "loading")
                        .padding(.bottom, 3)
                    }
                    if model.illustrationMode { BookIllustrationView(model: model, showTranscript: !model.rsvpMode) }
                }
            }
        }
    }

    private var loading: some View {
        VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: ShelfShape.extraLarge).fill(colors.secondaryContainer).frame(width: 88, height: 88)
                .overlay { Image(systemName: "book.fill").font(.system(size: 36)).foregroundStyle(colors.onSecondaryContainer) }
            Text(model.loadingMessage).shelfText(.headlineSmall).multilineTextAlignment(.center).padding(.top, 28)
                .accessibilityIdentifier("reader-loading")
            Text(model.title).shelfText(.titleMedium).foregroundStyle(colors.onSurfaceVariant).lineLimit(2)
                .multilineTextAlignment(.center).padding(.top, 8)
            Group {
                if let value = model.loadingProgress {
                    ProgressView(value: value).tint(colors.primary).frame(maxWidth: 420)
                } else {
                    ProgressView().controlSize(.large)
                }
            }
            .padding(.top, 22).padding(.bottom, 12)
            Text(model.loadingDetail).shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant).multilineTextAlignment(.center)
            if model.loadingProgress != nil {
                Text("The verified copy stays available offline.").shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant).padding(.top, 6)
            }
        }
        .padding(.horizontal, 32).padding(.vertical, 72)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Layers over the page

    private var rapidReader: some View {
        RsvpReaderScreen(
            token: model.rsvpToken, window: model.rsvpWindow, wordsPerMinute: model.settings.rsvpWordsPerMinute,
            sansSerif: model.settings.font == .sansSerif, loading: model.rsvpLoading,
            playing: model.rsvpListening ? model.narrationPlaying : model.rsvpPlaying, listening: model.rsvpListening,
            narrationSpeed: model.narrationSpeed, message: model.rsvpMessage, illustrated: illustrated,
            onTogglePlayback: { model.toggleRsvpTransport() }, onMoveWords: { model.advanceRsvp($0) },
            onMoveSentence: { model.moveRsvpToSentence($0) }, onChangeSpeed: { model.changeRsvpSpeed($0) },
            onChangeNarrationSpeed: { model.changeNarrationSpeed($0) }, onKey: { model.handleRsvpKey($0) })
            .padding(.top, illustrated ? 6 : 0)
            .padding(.bottom, ShelfBar.height)
    }

    private var search: some View {
        ReaderSearchPanel(
            query: model.searchQuery, searching: model.searching,
            results: model.searchHits.map { ReaderSearchResult(place: model.chapterLabel($0.section), snippet: $0.snippet) },
            current: model.searchCurrent, message: model.searchMessage, placeholder: "Search this book",
            onClose: { model.closeSearch() }, onSearch: { model.runSearch($0) },
            onResult: { model.openSearchHit($0) }, onStep: { model.stepSearchHit($0) })
    }

    private func selectionCard(_ picked: BookReaderModel.SelectedParagraph) -> some View {
        ReaderSelectionCard(place: picked.place, description: "Selected text from \(picked.place)", text: picked.text,
                            onDismiss: { model.clearSelection() },
                            highlight: picked.words.isEmpty ? nil : { color, note, selection in
            guard note else { return model.addAnnotation(color: color, selection: selection) }
            let quote = SelectedWords.range(in: picked.text, words: picked.words, selection: selection)?.quote ?? picked.text
            noteTarget = NoteTarget(quote: quote, text: "") { model.addAnnotation(color: color, note: $0, selection: selection) }
        })
    }

    /// The bar over a tapped highlight: its colours, its note, Copy and delete.
    private func annotationBar(_ annotation: BookAnnotation) -> some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.001).ignoresSafeArea().onTapGesture { model.editingAnnotationID = nil }
            VStack(alignment: .leading, spacing: 8) {
                Text("“\(annotation.quote)”").shelfText(.bodyMedium).italic().lineLimit(3).foregroundStyle(colors.onSurfaceVariant)
                if let note = annotation.note, !note.isEmpty { Text(note).shelfText(.bodyMedium).lineLimit(4) }
                HStack(spacing: 10) {
                    ForEach(AnnotationColor.allCases) { color in
                        Button { model.updateAnnotation(annotation.id, color: color) } label: {
                            AnnotationSwatch(color: color, selected: annotation.color == color).frame(width: 36, height: 36)
                        }
                        .accessibilityLabel(color == .underline ? "Underline" : "Highlight \(color.label.lowercased())")
                    }
                    Spacer()
                    Button((annotation.note ?? "").isEmpty ? "Note" : "Edit Note") {
                        noteTarget = NoteTarget(quote: annotation.quote, text: annotation.note ?? "") { model.updateAnnotation(annotation.id, note: $0) }
                    }
                    Button("Copy") {
                        UIPasteboard.general.string = annotation.quote
                        model.editingAnnotationID = nil
                    }
                    Button(role: .destructive) { model.deleteAnnotation(annotation.id) } label: { Image(systemName: "trash").frame(width: 36, height: 36) }
                        .accessibilityLabel("Delete highlight").accessibilityIdentifier("highlight-delete")
                }
                .buttonStyle(.plain)
                .shelfText(.labelLarge)
            }
            .padding(16)
            .background(colors.surface, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
            .frame(maxWidth: 640)
            .padding(12)
            .accessibilityIdentifier("highlight-bar")
        }
    }

    /// The Contents dialog: every chapter of the book, in order.
    private func contents(_ book: EpubBook) -> some View {
        ZStack {
            Color.black.opacity(0.32).ignoresSafeArea().onTapGesture { model.showChapters = false }
            VStack(alignment: .leading, spacing: 0) {
                Text("Contents").shelfText(.headlineSmall).padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 12)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(book.chapters.enumerated()), id: \.offset) { index, entry in
                            Button {
                                model.showChapters = false
                                model.goTo(index)
                            } label: {
                                Text(entry.named ? entry.title : "\(index + 1). \(entry.title)").shelfText(.labelLarge)
                                    .foregroundStyle(colors.primary).multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 24).frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("contents-\(index)")
                        }
                    }
                }
                // As tall as its rows up to 480 points, and shorter where the screen is, so Close stays on screen.
                .frame(maxHeight: min(CGFloat(book.chapters.count) * 44, 480))
                HStack {
                    Spacer()
                    Button("Close") { model.showChapters = false }
                        .shelfText(.labelLarge).foregroundStyle(colors.primary).padding(.horizontal, 16).frame(minHeight: 44)
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("contents-close")
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .frame(maxWidth: 420)
            .background(colors.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 28))
            .padding(32)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("contents-dialog")
        }
    }

    private func bannerView(_ banner: BookReaderModel.Banner) -> some View {
        ToastView(text: banner.text)
            .padding(.bottom, barShown ? ShelfBar.height + 80 : 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
            .task(id: banner.id) {
                try? await Task.sleep(for: .seconds(banner.long ? 3.5 : 2))
                model.dismissBanner(banner)
            }
    }

    // MARK: The bar

    /// The bar at the foot of the reader, the same five places as on every other screen. Over a page
    /// it comes on a tap; while the book loads, and in the rapid reader and with timed illustrations,
    /// it stays.
    private var bar: some View {
        ZStack(alignment: .bottom) {
            if model.showControls || model.showMore {
                BarScrim { model.setControlsVisible(false); model.showMore = false }.ignoresSafeArea()
            }
            VStack(spacing: 0) {
                if loaded, model.showControls, !model.rsvpMode {
                    BarPanel(title: "Display") {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) { BookDisplayControls(model: model) }
                                .padding(.horizontal, 20).padding(.bottom, 12)
                        }
                        .frame(maxHeight: 440)
                    }
                } else if loaded, model.showMore {
                    BarPanel(title: "More", scrollsWhenTall: true) {
                        BookMoreContent(model: model).padding(.bottom, 8)
                    }
                } else if pageView {
                    strip
                }
                ShelfBar(
                    onShelf: { model.onClose(true) },
                    place: loaded ? BarAction(label: "Contents", icon: "list.bullet", action: {
                        model.setControlsVisible(false)
                        model.showMore = false
                        model.showChapters = true
                    }) : nil,
                    onSearch: pageView ? {
                        model.setControlsVisible(false)
                        model.showMore = false
                        model.openSearch()
                    } : nil,
                    onDisplay: loaded && !model.rsvpMode ? {
                        model.showMore = false
                        model.setControlsVisible(!model.showControls)
                    } : nil,
                    displaySelected: model.showControls,
                    onMore: loaded ? {
                        model.setControlsVisible(false)
                        model.showMore.toggle()
                    } : nil,
                    moreSelected: model.showMore)
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    /// The strip above the bar: the time and chapter, the page and progress, and the place slider.
    /// While the slider is dragged it shows where it would land; the book moves on release.
    private var strip: some View {
        let preview = model.sliderTarget.map { BookPages.pagePosition(weights: model.chapterWeights, measured: model.measuredChapterPages, page: $0) }
        // A turn into another chapter keeps the place it left until it lands.
        let placeChapter = preview?.chapter ?? model.turnOriginPlace?.chapter ?? model.chapter
        let placeFraction = preview?.fraction ?? model.turnOriginPlace?.fraction ?? model.restorePosition
        let placePage = model.sliderTarget.map { $0 + 1 } ?? model.shownPage
        let placeProgress = preview.map { BookPages.progress(weights: model.chapterWeights, chapter: $0.chapter, fraction: $0.fraction) } ?? model.progress
        let label = textPageLabel(placePage, columns: model.textColumns)
        let pdfPage = model.pdfPages.map { "PDF p. \($0.page(chapter: placeChapter, fraction: placeFraction) + 1) · " } ?? ""
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                // The time changes on the minute, as on Android.
                TimelineView(.everyMinute) { timeline in
                    Text("\(timeline.date.formatted(date: .omitted, time: .shortened)) · \(model.chapterLabel(placeChapter))")
                        .shelfText(.labelMedium).lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("place-chapter")
                }
                Text("\(pdfPage)\(label) of \(totalPages) · ≈\(String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), placeProgress * 100))%")
                    .shelfText(.labelMedium).lineLimit(1).fixedSize()
                    .accessibilityLabel("At page \(label) of \(totalPages)")
                    .accessibilityIdentifier("place-page")
            }
            .padding(.horizontal, 16).padding(.top, 10)
            // The slider runs the way the pages turn: right to left in a vertical Japanese book.
            ReaderPlaceSlider(value: model.shownPage - 1, last: model.bookPages - 1, rightToLeft: model.layout.pageProgression == .rtl,
                              onPreview: { model.sliderTarget = $0 }, onCommit: { model.goToBookPage($0) })
                .padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity)
        .background(colors.surfaceContainerLow)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("place-strip")
    }
}

/// Hosts the UIKit page view. The model builds it once per open book.
private struct BookPageHost: UIViewRepresentable {
    let model: BookReaderModel

    func makeUIView(context: Context) -> BookPageView { model.makePageView() }
    func updateUIView(_ view: BookPageView, context: Context) {}
}

/// The Display panel's groups, in Android's order (`ReaderAppearanceControls`).
private struct BookDisplayControls: View {
    let model: BookReaderModel
    @Environment(\.appColors) private var colors
    @AppStorage(DisplayRotation.key) private var rotation = DisplayRotation.followSystem.rawValue

    var body: some View {
        let settings = model.settings
        // The app theme. The picker saves it; this book then redraws its page in it.
        ReaderControlGroup(title: "Theme") {
            AppThemeChips()
            Text("Changes the whole app.").shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
        }
        // A PDF read as reflowed text can go back to its pages from the same place it left them.
        if model.pdfPages != nil {
            ReadingLayoutGroup(reflowed: true, onOriginal: {
                model.setControlsVisible(false)
                model.openPagesView()
            }, onReflowed: {})
        }
        ReaderControlGroup(title: "Page layout") {
            FlowLayout(spacing: 8, lineSpacing: 6) {
                ForEach(ReaderLayoutSelection.allCases) { selection in
                    ReaderChip(label: selection.label, selected: model.layoutSelection == selection) { model.changeReaderLayout(selection) }
                        .accessibilityIdentifier("layout-\(selection.rawValue)")
                }
            }
            Text(model.layoutSelection.caption).shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
            // The page reader's Pages choice, in the same place, shown only where two pages fit.
            if model.canShowTwoPages { ReaderPagesChoice(pages: model.textPages) { model.changeTextPages($0) } }
        }
        ReaderControlGroup(title: "Typography") {
            Text("Font").shelfText(.labelMedium)
            HStack(spacing: 8) {
                ForEach(ReaderFont.allCases) { font in
                    ReaderChip(label: font.label, selected: settings.font == font, fill: true) { model.changeFontFamily(font) }
                        .accessibilityIdentifier("font-\(font.rawValue)")
                }
            }
            ReaderStepper(label: "Text size", value: "\(settings.textZoom)%",
                          decreaseEnabled: settings.textZoom > ReaderSettings.minTextZoom, increaseEnabled: settings.textZoom < ReaderSettings.maxTextZoom,
                          onDecrease: { model.changeTextSize(settings.textZoom - 10) }, onIncrease: { model.changeTextSize(settings.textZoom + 10) })
            ReaderStepper(label: "Line spacing", value: "\(settings.lineHeightPercent)%",
                          decreaseEnabled: settings.lineHeightPercent > ReaderSettings.lineHeightChoices[0],
                          increaseEnabled: settings.lineHeightPercent < ReaderSettings.lineHeightChoices.last!,
                          onDecrease: { model.changeLineHeight(ReaderSettings.adjacentChoice(ReaderSettings.lineHeightChoices, current: settings.lineHeightPercent, direction: -1)) },
                          onIncrease: { model.changeLineHeight(ReaderSettings.adjacentChoice(ReaderSettings.lineHeightChoices, current: settings.lineHeightPercent, direction: 1)) })
        }
        ReaderControlGroup(title: "Page") {
            ReaderStepper(label: "Side margins", value: "\(settings.pageMarginPx) px",
                          decreaseEnabled: settings.pageMarginPx > ReaderSettings.pageMarginChoices[0],
                          increaseEnabled: settings.pageMarginPx < ReaderSettings.pageMarginChoices.last!,
                          onDecrease: { model.changePageMargin(ReaderSettings.adjacentChoice(ReaderSettings.pageMarginChoices, current: settings.pageMarginPx, direction: -1)) },
                          onIncrease: { model.changePageMargin(ReaderSettings.adjacentChoice(ReaderSettings.pageMarginChoices, current: settings.pageMarginPx, direction: 1)) })
            ReaderSwitchRow(title: "Page-turn animation", checked: settings.effectiveAnimationEnabled,
                            subtitle: settings.theme == .eink ? "E-ink always uses static turns" : settings.animationEnabled ? "On" : "Off",
                            enabled: settings.theme != .eink) { model.changeAnimationEnabled($0) }
            ReaderSwitchRow(title: "Page number", checked: settings.pageNumber,
                            subtitle: settings.pageNumber ? "A small number at the foot of the page" : "Off") { model.changePageNumber($0) }
        }
        ReaderControlGroup(title: "Screen rotation") {
            FlowLayout(spacing: 8, lineSpacing: 6) {
                ForEach(DisplayRotation.allCases, id: \.self) { choice in
                    ReaderChip(label: choice.label, selected: DisplayRotation.from(stored: rotation) == choice) {
                        guard DisplayRotation.from(stored: rotation) != choice else { return }
                        DisplayRotationController.writeAndApply(choice)
                    }
                }
            }
        }
    }
}

/// The More list: the other ways to take in this book, then notes (`ReaderMoreContent`). Only what
/// this book has appears.
private struct BookMoreContent: View {
    let model: BookReaderModel
    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.rsvpMode {
                BarPanelRow(icon: "book", label: "Return to page view") { model.showMore = false; model.exitRsvpMode() }
            } else {
                BarPanelRow(icon: "gauge.with.needle", label: "Rapid reader", value: "One word at a time") {
                    model.showMore = false
                    model.showHeader = false
                    model.enterRsvpMode()
                }
            }
            switch model.narrationLoadState {
            case .ready:
                BarPanelRow(icon: model.narrationPlaying ? "pause.fill" : "headphones",
                            label: model.rsvpMode && model.rsvpListening ? "Stop listening in rapid reader"
                                : model.rsvpMode ? "Listen in rapid reader" : model.narrationPlaying ? "Pause narration" : "Listen from this page",
                            selected: model.narrationPlaying) {
                    if !model.narrationStartPending && (!model.rsvpMode || !model.rsvpLoading) { model.toggleNarration() }
                }
            case .failed:
                BarPanelRow(icon: "arrow.clockwise", label: "Retry listening controls") { model.retryReaderFeatures() }
            default: EmptyView()
            }
            switch model.illustrationLoadState {
            case .ready:
                BarPanelRow(icon: model.illustrationMode ? "book" : "photo",
                            label: model.illustrationMode ? "Show book pages" : "Show timed illustrations", selected: model.illustrationMode) {
                    model.showMore = false
                    model.showHeader = false
                    model.applyIllustrationMode(!model.illustrationMode)
                }
            case .loading:
                BarPanelRow(icon: "photo", label: "Checking for timed illustrations…") {}
            case .failed:
                BarPanelRow(icon: "arrow.clockwise", label: "Retry timed illustrations") { model.retryReaderFeatures() }
            case .unavailable: EmptyView()
            }
            if !model.rsvpMode {
                BarPanelRow(icon: "pencil", label: "Annotate this page") { model.showMore = false; model.openPageNote() }
                // Synced highlights and notes, which the Mac app also keeps.
                BarPanelRow(icon: "highlighter", label: "Highlights and notes") { model.showMore = false; model.showAnnotations = true }
            }
            VStack(alignment: .leading, spacing: 14) {
                if model.narrationLoadState == .loading {
                    ReaderControlGroup(title: "Listening") {
                        HStack(spacing: 12) {
                            ProgressView().controlSize(.small)
                            Text("Getting narration ready…").shelfText(.bodyMedium)
                        }
                    }
                }
                if let value = model.narration { listening(value) }
                if model.narrationMessage != nil || model.illustrationMessage != nil {
                    ReaderControlGroup(title: "Needs attention") {
                        if let message = model.narrationMessage { featureMessage(message, retry: model.narrationLoadState == .failed) }
                        if let message = model.illustrationMessage { featureMessage(message, retry: model.illustrationLoadState == .failed) }
                    }
                }
            }
            .padding(.horizontal, 20).padding(.top, 8)
        }
    }

    private func listening(_ value: NarrationManifest) -> some View {
        ReaderControlGroup(title: "Listening") {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(NarrationMath.formatPosition(ms: model.narrationPositionMs)) of \(NarrationMath.formatPosition(ms: value.audio.durationMs))")
                        .shelfText(.titleSmall).monospacedDigit()
                        .accessibilityIdentifier("narration-position")
                    if let narrator = value.narrator, !narrator.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("Read by \(narrator)").shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // The speed steps in place, beside the time.
                let index = NarrationMath.speeds.firstIndex(of: model.narrationSpeed) ?? 1
                speedButton("−", description: "Slower", enabled: index > 0) { model.stepNarrationSpeed(-1) }
                Text(NarrationMath.formatSpeed(model.narrationSpeed)).shelfText(.labelLarge).frame(minWidth: 48)
                    .accessibilityLabel("Listening speed \(NarrationMath.formatSpeed(model.narrationSpeed))")
                    .accessibilityIdentifier("narration-speed")
                speedButton("+", description: "Faster", enabled: index < NarrationMath.speeds.count - 1) { model.stepNarrationSpeed(1) }
            }
            HStack(spacing: 0) {
                Button { model.seekNarration(by: -10_000) } label: { Image(systemName: "gobackward.10").font(.system(size: 22)).frame(width: 56, height: 56) }
                    .accessibilityLabel("Back 10 seconds")
                Button { model.toggleNarration() } label: {
                    Image(systemName: model.narrationPlaying ? "pause.fill" : "play.fill").font(.system(size: 26))
                        .foregroundStyle(colors.onPrimary).frame(width: 64, height: 64).background(colors.primary, in: Circle())
                }
                .accessibilityLabel(model.narrationPlaying ? "Pause narration" : "Play narration")
                .accessibilityIdentifier("narration-play")
                Button { model.seekNarration(by: 10_000) } label: { Image(systemName: "goforward.10").font(.system(size: 22)).frame(width: 56, height: 56) }
                    .accessibilityLabel("Forward 10 seconds")
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
        }
    }

    private func speedButton(_ glyph: String, description: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(glyph).font(.system(size: 22)).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.38)
            .accessibilityLabel(description)
    }

    private func featureMessage(_ message: String, retry: Bool) -> some View {
        HStack {
            Text(message).shelfText(.bodySmall).foregroundStyle(colors.error).frame(maxWidth: .infinity, alignment: .leading)
            if retry {
                Button("Retry") { model.retryReaderFeatures() }.shelfText(.labelLarge).foregroundStyle(colors.primary).buttonStyle(.plain)
            }
        }
    }
}

extension BookReaderModel {
    /// A hardware keyboard or a controller. Android's page view takes no keys; these follow the Mac
    /// reader: left and right turn the page the way the book reads, Escape or B goes back one layer,
    /// and Return, A or Menu shows the bar. In the rapid reader they are Android's keys.
    func handle(_ command: InputCommand) -> Bool {
        guard book != nil else { return command == .back ? { back(); return true }() : false }
        touched()
        if command == .back {
            back()
            return true
        }
        if rsvpMode {
            // Android's `handleRsvpKey`: only the first press counts, L1 and R1 move by a sentence,
            // and up and down do nothing.
            if InputCommands.shared.isRepeat { return true }
            switch command {
            case .confirm: return handleRsvpKey(.toggle)
            case .left: return handleRsvpKey(.back5)
            case .right: return handleRsvpKey(.forward5)
            case .l1: return handleRsvpKey(.previousSentence)
            case .r1: return handleRsvpKey(.nextSentence)
            case .up, .down: return true
            default: return false
            }
        }
        guard !searchOpen, !showControls, !showMore, !showChapters, selectedParagraph == nil, zoomedImage == nil, !illustrationMode else { return false }
        switch command {
        case .left: turnPage(PageTurnRules.logicalForward(physicalLeft: false, progression: layout.pageProgression))
        case .right: turnPage(PageTurnRules.logicalForward(physicalLeft: true, progression: layout.pageProgression))
        case .confirm, .menu: showHeader.toggle()
        default: return false
        }
        return true
    }
}
