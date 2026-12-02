import Testing
import UIKit
@testable import CloudShelf

/// Renders a solid red snapshot through `PageCurlPainter` and reads pixels back.
@MainActor @Suite struct PageCurlTests {
    private static let width = 200, height = 300
    private struct Pixel: Equatable { var red, green, blue, alpha: UInt8 }
    private static let page = Pixel(red: 255, green: 0, blue: 0, alpha: 255)

    private static func bitmap(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    private static let snapshot: CGImage = {
        let context = bitmap(width, height)
        context.setFillColor(UIColor(red: 1, green: 0, blue: 0, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }()

    /// Draws one frame into a context flipped to a top-left origin, as `UIView.draw(_:)` supplies.
    private func render(progress: CGFloat, forward: Bool, fromTop: Bool = false) -> (Int, Int) -> Pixel {
        let context = Self.bitmap(Self.width, Self.height)
        context.translateBy(x: 0, y: CGFloat(Self.height))
        context.scaleBy(x: 1, y: -1)
        PageCurlPainter.draw(in: context, image: Self.snapshot, size: CGSize(width: Self.width, height: Self.height),
                             progress: progress, forward: forward, fromTop: fromTop,
                             touchY: CGFloat(Self.height) * 0.75, backColor: .white)
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let row = context.bytesPerRow
        // The first row in memory is the top of the picture.
        let copy = Array(UnsafeBufferPointer(start: bytes, count: row * Self.height))
        return { x, y in
            let at = y * row + x * 4
            return Pixel(red: copy[at], green: copy[at + 1], blue: copy[at + 2], alpha: copy[at + 3])
        }
    }

    @Test func aFlatPageIsTheWholeSnapshot() {
        for forward in [true, false] {
            let pixel = render(progress: 0, forward: forward)
            #expect(pixel(0, 0) == Self.page)
            #expect(pixel(Self.width - 1, 0) == Self.page)
            #expect(pixel(0, Self.height - 1) == Self.page)
            #expect(pixel(Self.width - 1, Self.height - 1) == Self.page)
        }
    }

    @Test func halfwayForwardLeavesTheRightSideClear() {
        for fromTop in [true, false] {
            let pixel = render(progress: 0.5, forward: true, fromTop: fromTop)
            #expect(pixel(Self.width - 5, Self.height / 2).alpha == 0)
            #expect(pixel(5, Self.height / 2) == Self.page)
        }
    }

    @Test func halfwayBackwardMirrors() {
        for fromTop in [true, false] {
            let pixel = render(progress: 0.5, forward: false, fromTop: fromTop)
            #expect(pixel(5, Self.height / 2).alpha == 0)
            #expect(pixel(Self.width - 5, Self.height / 2) == Self.page)
        }
    }

    @Test func halfwayFoldShowsTheBlankBackBesideTheCrease() {
        // The crease sits near x = 98 at the touch height and the fold lies over the page to its left.
        let pixel = render(progress: 0.5, forward: true)
        let fold = pixel(85, Self.height * 3 / 4)
        #expect(fold.alpha == 255)
        // White with the light-back wash of black at 16/255.
        #expect(fold.red == fold.green && fold.green == fold.blue)
        #expect(fold.red >= 236 && fold.red <= 242)
    }

    @Test func aFinishedTurnLeavesNoPage() {
        let forward = render(progress: 1, forward: true)
        let backward = render(progress: 1, forward: false)
        for y in [0, Self.height / 2, Self.height - 1] {
            // Only the crease shadow may touch the edge the sheet leaves by.
            #expect(forward(0, y) != Self.page)
            #expect(forward(0, y).red == 0 || forward(0, y).alpha < 255)
            #expect(backward(Self.width - 1, y) != Self.page)
        }
        #expect(forward(Self.width / 2, Self.height / 2).alpha == 0)
        #expect(backward(Self.width / 2, Self.height / 2).alpha == 0)
    }

    @Test func degenerateSizesDrawNothingAndDoNotCrash() {
        let context = Self.bitmap(4, 4)
        PageCurlPainter.draw(in: context, image: Self.snapshot, size: .zero, progress: 0.5, forward: true,
                             fromTop: false, touchY: 0, backColor: .black)
        PageCurlPainter.draw(in: context, image: Self.snapshot, size: CGSize(width: 4, height: 4), progress: 0.5,
                             forward: false, fromTop: true, touchY: 99, backColor: .black)
    }

    @Test func theViewIsATransparentPassiveLayer() {
        let view = PageCurlView(frame: CGRect(x: 0, y: 0, width: 100, height: 150))
        #expect(!view.isOpaque)
        #expect(!view.isUserInteractionEnabled)
        #expect(view.contentMode == .redraw)
        #expect(view.snapshot == nil)
    }
}
