import SwiftUI

/// A round-ended filter pill of the Collections toolbar and a collection's chips
/// (`ArchiveKindPill`, `ArchiveBrowsePill`): 38 points high, outlined, lightly filled when chosen.
struct BrowsePill: View {
    var label: String
    /// An SF Symbol name.
    var icon: String
    var selected: Bool
    var iconOnly = false
    var action: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 14, weight: .medium)).frame(width: 16, height: 16)
                if !iconOnly { Text(label).shelfText(.labelLarge).lineLimit(1) }
            }
            .padding(.horizontal, 11)
            .frame(height: 38)
            .foregroundStyle(selected ? colors.primary : colors.onSurfaceVariant)
            .background(selected ? colors.primary.opacity(0.15) : .clear, in: Capsule())
            .overlay { Capsule().strokeBorder(selected ? colors.primary.opacity(0.85) : colors.outlineVariant) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .inputFocus(cornerRadius: 19, action: action)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("pill-\(label.lowercased().replacingOccurrences(of: " ", with: "-"))")
    }
}

/// The search field of a collection and of Search: outlined, with a magnifier.
struct ShelfSearchField: View {
    @Binding var text: String
    var placeholder = "Search titles, series, creators…"
    var focused: FocusState<Bool>.Binding

    @Environment(\.appColors) private var colors

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").foregroundStyle(colors.onSurfaceVariant)
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(colors.onSurfaceVariant))
                .font(ShelfTextStyle.bodyLarge.font)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused(focused)
                .accessibilityIdentifier("search-field")
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(colors.onSurfaceVariant) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear text")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
        .overlay {
            RoundedRectangle(cornerRadius: ShelfShape.medium)
                .strokeBorder(focused.wrappedValue ? colors.primary : colors.outline, lineWidth: focused.wrappedValue ? 2 : 1)
        }
    }
}

/// A banner at the top of Collections: the catalog could not be reached, or cloud sync needs a look.
struct ConnectionBanner: View {
    var message: String
    var title = "Catalog connection unavailable"

    @Environment(\.appColors) private var colors

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "icloud.slash").font(.system(size: 17)).frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).shelfText(.labelLarge)
                Text(message).shelfText(.bodySmall).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .foregroundStyle(colors.onSecondaryContainer)
        .background(colors.secondaryContainer, in: RoundedRectangle(cornerRadius: ShelfShape.medium))
        .padding(.horizontal, 16).padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("banner")
    }
}

/// "No matches", with Clear filters when a filter is on.
struct NoResults: View {
    var hasFilters: Bool
    var onClear: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 22)).foregroundStyle(colors.onSurfaceVariant)
            Text("No matches").shelfText(.headlineSmall)
            Text("Nothing matches the current filters.").shelfText(.bodyLarge).foregroundStyle(colors.onSurfaceVariant)
            if hasFilters {
                Button("Clear filters", action: onClear)
                    .font(ShelfTextStyle.labelLarge.font)
                    .foregroundStyle(colors.primary)
                    .frame(height: 40)
                    .accessibilityIdentifier("clear-filters")
            }
        }
        .padding(32)
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity)
    }
}

/// Collections with no collection and no item: opening, unavailable, or ready and empty.
struct EmptyCollection: View {
    var error: String?
    var refreshing: Bool
    var onRefresh: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(spacing: 14) {
            if refreshing {
                ProgressView().controlSize(.large).tint(colors.secondary)
                Text("Opening your archive…").shelfText(.headlineSmall)
            } else if let error {
                Image(systemName: "icloud.slash").font(.system(size: 22)).foregroundStyle(colors.error)
                Text("Your archive is unavailable").shelfText(.headlineSmall)
                Text(error).shelfText(.bodyLarge).foregroundStyle(colors.onSurfaceVariant).multilineTextAlignment(.center)
                FilledButton(label: "Try again", action: onRefresh)
            } else {
                Image(systemName: "book").font(.system(size: 22)).foregroundStyle(colors.primary)
                Text("Your archive is ready").shelfText(.headlineSmall)
                Text("Collections from your CloudShelf server will appear here.").shelfText(.bodyLarge)
                    .foregroundStyle(colors.onSurfaceVariant).multilineTextAlignment(.center)
                FilledButton(label: "Refresh", action: onRefresh)
            }
        }
        .padding(32)
        .frame(maxWidth: 380)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("empty-collection")
    }
}

/// Material's filled button: a 40 point pill in the primary colour.
struct FilledButton: View {
    var label: String
    var icon: String?
    var enabled = true
    var action: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).font(.system(size: 15, weight: .semibold)) }
                Text(label).shelfText(.labelLarge).lineLimit(1)
            }
            .padding(.horizontal, 24)
            .frame(height: 40)
            .foregroundStyle(enabled ? colors.onPrimary : colors.onSurface.opacity(0.38))
            .background(enabled ? colors.primary : colors.onSurface.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .inputFocus(enabled: enabled, cornerRadius: 20, action: action)
        .disabled(!enabled)
    }
}

/// One row of the Details layout and of Search results (`MediaDetailRow`). A tap opens Details.
struct MediaDetailRow: View {
    var item: ShelfItem
    var action: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                let spec = PackageSpecs.spec(for: item)
                let thumbnail = CollectionRules.detailThumbnail(ratio: spec.faceRatio)
                PackageArtworkView(item: item, flatFace: .front)
                    .frame(width: thumbnail.width, height: thumbnail.height)
                    .frame(width: 64, height: 58)
                VStack(alignment: .leading, spacing: 3) {
                    Text(ShelfRules.shelfTitle(item)).shelfText(.titleMedium).lineLimit(1)
                    Text(ShelfRules.aboutLine(item)).shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant).lineLimit(1)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(ShelfRules.kindLabel(item).uppercased()).shelfText(.labelMedium).foregroundStyle(colors.primary).lineLimit(1)
            }
            .padding(8)
            .frame(minHeight: 76)
            .foregroundStyle(colors.onSurface)
            .background(colors.surface, in: RoundedRectangle(cornerRadius: ShelfShape.small))
            .overlay { RoundedRectangle(cornerRadius: ShelfShape.small).strokeBorder(colors.outlineVariant) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .inputFocus(action: action)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ShelfRules.cardDescription(item))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("row-item-\(item.id)")
    }
}

/// A cover in a collection's grid (`MediaCard`): the front at its own ratio with a kind badge, the
/// title and the subtitle. Selected, it wears a 2 point primary outline.
struct MediaGridCard: View {
    var item: ShelfItem
    var selected: Bool
    var action: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                PackageArtworkView(item: item, flatFace: .front)
                    .aspectRatio(PackageSpecs.spec(for: item).faceRatio, contentMode: .fit)
                    .overlay(alignment: .bottomLeading) {
                        Text(ShelfRules.kindLabel(item)).shelfText(.labelMedium).fontWeight(.semibold).lineLimit(1)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .foregroundStyle(colors.onSurface)
                            .background(colors.surface.opacity(0.92), in: UnevenRoundedRectangle(topTrailingRadius: 7))
                    }
                    .shadow(color: .black.opacity(0.3), radius: 3, y: 2)
                Text(ShelfRules.shelfTitle(item)).shelfText(.bodyMedium).fontWeight(.semibold).lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let subtitle = ShelfRules.subtitle(item), !subtitle.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(subtitle).shelfText(.labelMedium).foregroundStyle(colors.onSurfaceVariant).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(3)
            .overlay {
                if selected { RoundedRectangle(cornerRadius: ShelfShape.medium).strokeBorder(colors.primary, lineWidth: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusedCard(selected && InputCommands.shared.isActive)
        .zIndex(selected ? 1 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CollectionRules.spokenLabel(item, selected: selected))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityIdentifier("card-\(item.id)")
    }
}
