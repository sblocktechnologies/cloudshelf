import SwiftUI
import Testing
@testable import CloudShelf

/// The rules of Android's `AppThemeTest` and `CloudShelfThemeTest`, over the Swift colour tables.
@Suite struct AppThemeTests {
    private let schemes = ReaderTheme.allCases.map(AppColors.init)

    private let surfaces: [ColorRole] = [
        .background, .surface, .surfaceContainerLowest, .surfaceContainerLow, .surfaceContainer,
        .surfaceContainerHigh, .surfaceContainerHighest, .surfaceVariant,
    ]

    /// "#RRGGBB" as 0xRRGGBB.
    private func value(_ hex: String) -> UInt32 { UInt32(hex.dropFirst(), radix: 16) ?? 0 }

    @Test func textMeetsBodyContrastOnEverySurfaceInEveryTheme() {
        let text: [ColorRole] = [.onSurface, .onBackground, .onSurfaceVariant, .primary, .tertiary, .error]
        let pairs: [(ColorRole, ColorRole)] = [
            (.onPrimary, .primary),
            (.onPrimaryContainer, .primaryContainer),
            (.onSecondaryContainer, .secondaryContainer),
            (.onTertiary, .tertiary),
            (.onErrorContainer, .errorContainer),
            (.inverseOnSurface, .inverseSurface),
        ]
        for scheme in schemes {
            for surface in surfaces {
                for role in text {
                    let ratio = scheme.contrast(role, surface)
                    #expect(ratio >= 4.5, "\(scheme.theme.label): \(role.rawValue) on \(surface.rawValue) is \(ratio)")
                }
            }
            for (content, container) in pairs {
                let ratio = scheme.contrast(content, container)
                #expect(ratio >= 4.5, "\(scheme.theme.label): \(content.rawValue) on \(container.rawValue) is \(ratio)")
            }
        }
    }

    @Test func theReadingPageIsReadableInEveryTheme() {
        for scheme in schemes {
            let theme = scheme.theme
            let page = value(theme.pageHex)
            #expect(AppColors.contrast(value(theme.inkHex), page) >= 7.0, "\(theme.label) ink on page")
            #expect(AppColors.contrast(value(theme.accentHex), page) >= 4.5, "\(theme.label) links on page")
            #expect(scheme.contrast(.onBackground, .background) >= 7.0, "\(theme.label) onBackground on background")
        }
    }

    @Test func pageAndInkAreTheSchemesBackgroundAndOnBackground() {
        for scheme in schemes {
            #expect(scheme.hex(.background) == value(scheme.theme.pageHex), "\(scheme.theme.label) page")
            #expect(scheme.hex(.onBackground) == value(scheme.theme.inkHex), "\(scheme.theme.label) ink")
        }
    }

    @Test func theOpenBarPlaceStandsOutWithoutRelyingOnHue() {
        // The bar draws the open place as a pill in `primary` with an `onPrimary` icon, on `surfaceContainerLow`.
        for scheme in schemes {
            #expect(scheme.contrast(.primary, .surfaceContainerLow) >= 3.0, "\(scheme.theme.label) pill on bar")
            #expect(scheme.contrast(.onPrimary, .primary) >= 4.5, "\(scheme.theme.label) icon on pill")
        }
    }

    @Test func offlineGreenMeetsSmallTextContrastAcrossThemedSurfaces() {
        let offlineSurfaces: [ColorRole] = [
            .background, .surface, .surfaceContainerLow, .surfaceContainer, .surfaceContainerHigh, .surfaceContainerHighest,
        ]
        for scheme in schemes {
            for surface in offlineSurfaces {
                #expect(scheme.contrast(.tertiary, surface) >= 4.5, "\(scheme.theme.label): offline on \(surface.rawValue)")
            }
            #expect(scheme.contrast(.onTertiary, .tertiary) >= 4.5, "\(scheme.theme.label): onTertiary on tertiary")
        }
    }

    @Test func readerPageColoursAreUnchangedForTheThreeReadingThemes() {
        #expect([ReaderTheme.paper.pageHex, ReaderTheme.paper.inkHex, ReaderTheme.paper.accentHex] == ["#F6F0E4", "#332F29", "#765A36"])
        #expect([ReaderTheme.eink.pageHex, ReaderTheme.eink.inkHex, ReaderTheme.eink.accentHex] == ["#F2F2EF", "#20201E", "#3A3A36"])
        #expect([ReaderTheme.night.pageHex, ReaderTheme.night.inkHex, ReaderTheme.night.accentHex] == ["#2B2926", "#E7DDC9", "#C9A66B"])
    }

    @Test func onlyEInkForcesStaticPageTurns() {
        #expect(schemes.filter(\.staticTurns).map(\.theme) == [.eink])
    }

    @Test func darkThemesAreMidnightAndNight() {
        #expect(schemes.filter(\.isDark).map(\.theme) == [.midnight, .night])
    }

    @Test func tableValuesMatchAndroid() {
        let daylight = AppColors(.daylight), midnight = AppColors(.midnight), paper = AppColors(.paper)
        let eink = AppColors(.eink), night = AppColors(.night)
        #expect(daylight.hex(.primary) == 0x0B57D0)
        #expect(daylight.hex(.tertiary) == 0x246B4F)
        #expect(daylight.hex(.surfaceContainerLow) == 0xF1F5FA)
        #expect(daylight.hex(.outlineVariant) == 0xC5CEDA)
        #expect(midnight.hex(.primary) == 0x8AB4FF)
        #expect(midnight.hex(.tertiary) == 0x71D3A7)
        #expect(midnight.hex(.surfaceContainerHigh) == 0x152237)
        #expect(midnight.hex(.onSurfaceVariant) == 0xBAC5D4)
        #expect(paper.hex(.primary) == 0x6B5030)
        #expect(paper.hex(.secondaryContainer) == 0xDCC59A)
        #expect(paper.hex(.surfaceContainerHighest) == 0xDCCFB7)
        #expect(paper.hex(.error) == 0xA8281E)
        // E-ink draws selected things as solid dark shapes with light content.
        #expect(eink.hex(.primary) == 0x20201E)
        #expect(eink.hex(.onPrimary) == 0xF2F2EF)
        #expect(eink.hex(.secondaryContainer) == 0x2E2E2B)
        #expect(eink.hex(.onSecondaryContainer) == 0xF2F2EF)
        #expect(eink.hex(.tertiary) == 0x2C4A3A)
        #expect(night.hex(.primary) == 0xD8B67C)
        #expect(night.hex(.inversePrimary) == 0x6B5030)
        #expect(night.hex(.outline) == 0x9C917F)
        #expect(night.hex(.onError) == 0x561E19)
        for scheme in schemes {
            #expect(scheme.hex(.scrim) == 0x000000)
        }
    }

    @Test func daylightAndMidnightTintWithTheirOwnPrimary() {
        // Compose defaults `surfaceTint` to the scheme's primary.
        for scheme in schemes {
            #expect(scheme.hex(.surfaceTint) == scheme.hex(.primary), "\(scheme.theme.label)")
        }
    }

    @Test func contrastIsTheWCAGRatio() {
        #expect(abs(AppColors.contrast(0x000000, 0xFFFFFF) - 21) < 0.0001)
        #expect(AppColors.contrast(0x123456, 0x123456) == 1)
        #expect(AppColors.contrast(0x0B57D0, 0xF7F9FD) == AppColors.contrast(0xF7F9FD, 0x0B57D0))
    }

    @Test func typeScaleMatchesAndroid() {
        let labelSmall = ShelfTextStyle.labelSmall
        #expect(labelSmall.size == 10)
        #expect(labelSmall.lineHeight == 13)
        #expect(labelSmall.tracking == 1.5)
        #expect(labelSmall.weight == .medium)
        #expect(!labelSmall.serif)

        let headlineSmall = ShelfTextStyle.headlineSmall
        #expect(headlineSmall.size == 19)
        #expect(headlineSmall.lineHeight == 23)
        #expect(headlineSmall.weight == .medium)
        #expect(headlineSmall.serif)

        #expect(ShelfTextStyle.displaySmall == ShelfTextStyle(size: 36, lineHeight: 39, weight: .regular, tracking: -0.3, serif: true, relativeTo: .largeTitle))
        #expect(ShelfTextStyle.headlineLarge.tracking == -0.15)
        #expect(ShelfTextStyle.titleLarge.weight == .semibold)
        #expect(ShelfTextStyle.bodyLarge.lineHeight == 21)
        #expect(ShelfTextStyle.labelMedium.tracking == 0.55)
        // Material 3 defaults.
        #expect(ShelfTextStyle.titleSmall == ShelfTextStyle(size: 14, lineHeight: 20, weight: .medium, tracking: 0.1, serif: false, relativeTo: .subheadline))
        #expect(ShelfTextStyle.bodySmall == ShelfTextStyle(size: 12, lineHeight: 16, weight: .regular, tracking: 0.4, serif: false, relativeTo: .caption))
    }

    @Test func shapesAndTokensMatchAndroid() {
        #expect([ShelfShape.extraSmall, ShelfShape.small, ShelfShape.medium, ShelfShape.large, ShelfShape.extraLarge] == [6, 8, 10, 14, 18])
        #expect(ShelfShape.card == ShelfTokens.cardRadius)
        #expect(ShelfShape.panel == ShelfTokens.panelRadius)
        #expect(ShelfTokens.controlHeight == 44)
        #expect(ShelfTokens.maxContentWidth == 1200)
        #expect(ShelfTokens.margin(width: 599) == 16)
        #expect(ShelfTokens.margin(width: 600) == 24)
        #expect(ShelfTokens.margin(width: 839) == 24)
        #expect(ShelfTokens.margin(width: 840) == 32)
        #expect(ShelfTokens.isCompact(width: 599))
        #expect(!ShelfTokens.isCompact(width: 600))
    }
}
