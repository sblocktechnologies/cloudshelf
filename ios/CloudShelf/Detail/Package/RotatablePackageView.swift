import SwiftUI

/// The item's package as an object you can turn with a finger: Android's `RotatableCaseArtwork`.
/// It fills the frame it is given, and the whole frame takes the drag, so the object has room to turn.
///
/// `floorColor` is the pool of light under the object, as ARGB: the theme's on-surface colour at
/// 11 percent. Inside a vertical scroller pass `yieldVerticalDrags`: a drag that starts up or
/// down then scrolls the page, and only a sideways start takes hold of the object.
struct RotatablePackageView: View {
    let item: ShelfItem
    var yieldVerticalDrags = false
    var floorColor: UInt32 = 0

    @Environment(AppModel.self) private var app
    @State private var loader: PackageArtworkLoader?

    var body: some View {
        PackageStage(itemID: item.id, title: item.title, content: loader?.content ?? PackageArtwork.content(item),
                     yieldVerticalDrags: yieldVerticalDrags, floorColor: floorColor)
            .task(id: item) {
                let loader = loader ?? PackageArtworkLoader(item: item)
                self.loader = loader
                await loader.load(item, images: app.images, maxPixel: 1024)
            }
    }
}

/// Hosts the layer view. A new item starts its motion again; anything else only redraws.
private struct PackageStage: UIViewRepresentable {
    let itemID: String
    let title: String
    let content: PackageFaceContent
    let yieldVerticalDrags: Bool
    let floorColor: UInt32

    final class Coordinator {
        var itemID: String
        init(itemID: String) { self.itemID = itemID }
    }

    func makeCoordinator() -> Coordinator { Coordinator(itemID: itemID) }

    func makeUIView(context: Context) -> PackageSolidView {
        let view = PackageSolidView(content: content)
        apply(to: view)
        return view
    }

    func updateUIView(_ view: PackageSolidView, context: Context) {
        apply(to: view)
        if context.coordinator.itemID != itemID {
            context.coordinator.itemID = itemID
            view.restart()
        }
    }

    private func apply(to view: PackageSolidView) {
        view.content = content
        view.title = title
        view.yieldVerticalDrags = yieldVerticalDrags
        view.floorColor = floorColor
    }
}
