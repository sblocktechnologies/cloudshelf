import SwiftUI

/// A book's picture opened over the page, Quick Look style: it fits the window, pinch or scroll to
/// zoom (around the pointer), drag to pan, and Escape or a click closes it.
struct ZoomedPicture: View {
    let image: PlatformImage
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(0.82).ignoresSafeArea()
            ZoomingImageView(image: image, onClose: onClose)
            Button { onClose() } label: { Image(systemName: "xmark.circle.fill").font(.title) }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.8))
                .keyboardShortcut(.cancelAction)
                .help("Close (Escape)")
                .padding(16)
        }
        .transition(.opacity)
    }
}

struct ZoomingImageView: PlatformViewRepresentable {
    let image: PlatformImage
    let onClose: () -> Void

    func makePlatformView(context: Context) -> ZoomScrollView {
        let view = ZoomScrollView()
        view.setImage(image)
        view.onClose = onClose
        return view
    }

    func updatePlatformView(_ view: ZoomScrollView, context: Context) {
        view.onClose = onClose
        if view.imageView.image !== image { view.setImage(image) }
    }
}

#if os(macOS)
/// An NSScrollView that magnifies its picture: pinch, or the scroll wheel, zooms around the pointer;
/// a drag pans; a click without a drag closes.
final class ZoomScrollView: NSScrollView {
    let imageView = PanningImageView()
    var onClose: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        allowsMagnification = true
        minMagnification = 1
        maxMagnification = 8
        hasVerticalScroller = false
        hasHorizontalScroller = false
        drawsBackground = false
        contentView = CenteringClipView()
        contentView.drawsBackground = false
        documentView = imageView
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.onClick = { [weak self] in self?.onClose?() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setImage(_ image: PlatformImage) {
        imageView.image = image
        magnification = 1
        layoutImage()
    }

    override func layout() {
        super.layout()
        layoutImage()
    }

    /// The picture at magnification 1 fits the view, never larger than twice its own size.
    private func layoutImage() {
        guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else { return }
        let bounds = contentSize
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height, 2)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        if imageView.frame.size != size { imageView.frame = NSRect(origin: .zero, size: size) }
    }

    override func scrollWheel(with event: NSEvent) {
        // A trackpad's two-finger scroll pans once zoomed in; a mouse wheel, or any scroll at fit, zooms.
        if magnification > 1.001 && event.hasPreciseScrollingDeltas && event.phase != [] || event.momentumPhase != [] {
            super.scrollWheel(with: event)
            return
        }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 120 : event.scrollingDeltaY / 12
        let factor = pow(1.25, delta)
        let point = contentView.convert(event.locationInWindow, from: nil)
        setMagnification(min(max(magnification * factor, minMagnification), maxMagnification), centeredAt: point)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose?() } else { super.keyDown(with: event) }
    }

    override var acceptsFirstResponder: Bool { true }

    // A click beside the picture closes it too.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { onClose?() }
}

/// Keeps the picture centred while it is smaller than the view.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        if rect.width > document.frame.width { rect.origin.x = (document.frame.width - rect.width) / 2 }
        if rect.height > document.frame.height { rect.origin.y = (document.frame.height - rect.height) / 2 }
        return rect
    }
}

final class PanningImageView: NSImageView {
    var onClick: (() -> Void)?
    private var dragStart: NSPoint?
    private var dragged = false

    override func mouseDown(with event: NSEvent) {
        dragStart = event.locationInWindow
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let clip = enclosingScrollView?.contentView else { return }
        let now = event.locationInWindow
        let scale = enclosingScrollView?.magnification ?? 1
        if abs(now.x - start.x) + abs(now.y - start.y) > 3 { dragged = true }
        var origin = clip.bounds.origin
        origin.x -= (now.x - start.x) / scale
        origin.y -= (now.y - start.y) / scale
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        enclosingScrollView?.reflectScrolledClipView(clip)
        dragStart = now
    }

    override func mouseUp(with event: NSEvent) {
        if !dragged { onClick?() }
        dragStart = nil
    }
}
#else
/// A UIScrollView that zooms its picture: a pinch zooms, a drag pans, and a tap closes.
final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    let imageView = UIImageView()
    var onClose: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        minimumZoomScale = 1
        maximumZoomScale = 8
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        delegate = self
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setImage(_ image: PlatformImage) {
        imageView.image = image
        zoomScale = 1
        layoutImage()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutImage()
    }

    /// The picture at zoom 1 fits the view, never larger than twice its own size.
    private func layoutImage() {
        guard zoomScale == 1, let image = imageView.image, image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height, 2)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        if imageView.frame.size != size {
            imageView.frame = CGRect(origin: .zero, size: size)
            contentSize = size
        }
        centre()
    }

    /// Keeps the picture centred while it is smaller than the view.
    private func centre() {
        let x = max((bounds.width - contentSize.width) / 2, 0)
        let y = max((bounds.height - contentSize.height) / 2, 0)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }

    @objc private func tapped() { onClose?() }
}
#endif
