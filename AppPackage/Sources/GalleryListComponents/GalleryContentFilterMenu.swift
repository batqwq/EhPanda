public import AppModels
import AutomationIdentifiers
import Resources
import SFSafeSymbols
import SFSafeSymbolsExt
import Sharing
public import SwiftUI

/// A quick menu for Gay Mode and Smart Full-Color filtering anchored in gallery list toolbars.
public struct GalleryContentFilterMenu: View {
    @Shared(.setting) private var setting: Setting
    private let scope: GalleryListScope

    public init(scope: GalleryListScope) {
        self.scope = scope
    }

    private var isFavoritesScope: Bool {
        scope == .favorites
    }

    private var hasActiveFilters: Bool {
        setting.contentFiltersActive(inFavorites: isFavoritesScope)
    }

    public var body: some View {
        Menu {
            Button {
                $setting.withLock {
                    $0.gayMode = $0.gayMode.isActive ? .off : .standard
                }
            } label: {
                Label(
                    .RLocalizable.contentFilterQuickGayToggle,
                    systemSymbol: setting.gayMode.isActive ? .checkmarkCircleFill : .circle
                )
            }

            Picker(.RLocalizable.contentFilterGayMode, selection: Binding($setting).gayMode) {
                ForEach(GayMode.allCases) { mode in
                    Text(mode.value).tag(mode)
                }
            }

            Toggle(isOn: Binding($setting).fullColorOnly) {
                Label(.RLocalizable.contentFilterFullColorOnly, systemSymbol: .paintpalette)
            }

            if setting.fullColorOnly {
                Toggle(isOn: Binding($setting).fullColorAutoScanOnWiFiOnly) {
                    Label(.RLocalizable.contentFilterWifiOnlyScan, systemSymbol: .wifi)
                }
            }

            if isFavoritesScope {
                Toggle(isOn: Binding($setting).applyContentFiltersToFavorites) {
                    Label(.RLocalizable.contentFilterApplyToFavorites, systemSymbol: .heart)
                }
            }
        } label: {
            Label(
                .RLocalizable.contentFilter,
                systemSymbol: hasActiveFilters
                    ? .line3HorizontalDecreaseCircleFill
                    : .line3HorizontalDecreaseCircle
            )
        }
        .accessibilityLabel(.RLocalizable.contentFilter)
        .accessibilityIdentifier(AccessibilityIdentifiers.galleryContentFilter(scope: scope.rawValue))
    }
}
