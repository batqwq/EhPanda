import AppComponents
public import AppModels
import AppTools
import AutomationIdentifiers
import Resources
import SFSafeSymbols
import SFSafeSymbolsExt
public import SwiftUI

public struct GalleryContentFilterPresentation: Equatable, Sendable {
    public init(
        isActive: Bool,
        gayMode: GayMode,
        fullColorOnly: Bool,
        isMinimalDisplayMode: Bool = false,
        rawCount: Int,
        hiddenCount: Int,
        unknownGalleries: [Gallery],
        unknownReasons: [String: ContentUnknownReason],
        scanStatus: FullColorScanStatus = .idle,
        showsUnknown: Bool = false,
        canContinuePagination: Bool = false
    ) {
        self.isActive = isActive
        self.gayMode = gayMode
        self.fullColorOnly = fullColorOnly
        self.isMinimalDisplayMode = isMinimalDisplayMode
        self.rawCount = rawCount
        self.hiddenCount = hiddenCount
        self.unknownGalleries = unknownGalleries
        self.unknownReasons = unknownReasons
        self.scanStatus = scanStatus
        self.showsUnknown = showsUnknown
        self.canContinuePagination = canContinuePagination
    }

    public let isActive: Bool
    public let gayMode: GayMode
    public let fullColorOnly: Bool
    public let isMinimalDisplayMode: Bool
    public let rawCount: Int
    public let hiddenCount: Int
    public let unknownGalleries: [Gallery]
    public let unknownReasons: [String: ContentUnknownReason]
    public let scanStatus: FullColorScanStatus
    public let showsUnknown: Bool
    public let canContinuePagination: Bool
}

extension GalleryContentFilterPresentation {
    public init(
        listState: ContentFilterListState,
        rawGalleries: [Gallery],
        evaluation: ContentFilterEvaluationResult,
        setting: Setting,
        inFavorites: Bool,
        canContinuePagination: Bool
    ) {
        self.init(
            isActive: setting.contentFiltersActive(inFavorites: inFavorites),
            gayMode: setting.gayMode,
            fullColorOnly: setting.fullColorOnly,
            isMinimalDisplayMode: listState.resolvedIsMinimalDisplayMode(
                galleries: rawGalleries,
                setting: setting,
                inFavorites: inFavorites
            ),
            rawCount: rawGalleries.count,
            hiddenCount: evaluation.hiddenCount,
            unknownGalleries: evaluation.unknownGalleries,
            unknownReasons: evaluation.unknownReasons,
            scanStatus: listState.fullColorScanStatus,
            showsUnknown: listState.showsUnknownGalleries,
            canContinuePagination: canContinuePagination
        )
    }
}

public struct GalleryContentFilterActions: Sendable {
    public init(
        toggleUnknown: @escaping @MainActor () -> Void = {},
        continueSearch: @escaping @MainActor () -> Void = {},
        resumeScan: @escaping @MainActor () -> Void = {},
        disableFilters: @escaping @MainActor () -> Void = {}
    ) {
        self.toggleUnknown = toggleUnknown
        self.continueSearch = continueSearch
        self.resumeScan = resumeScan
        self.disableFilters = disableFilters
    }

    public let toggleUnknown: @MainActor () -> Void
    public let continueSearch: @MainActor () -> Void
    public let resumeScan: @MainActor () -> Void
    public let disableFilters: @MainActor () -> Void
}

public struct ContentFilterBanner: View {
    private let presentation: GalleryContentFilterPresentation
    private let actions: GalleryContentFilterActions?
    private let navigateAction: ((Gallery) -> Void)?

    public init(
        presentation: GalleryContentFilterPresentation,
        actions: GalleryContentFilterActions?,
        navigateAction: ((Gallery) -> Void)?
    ) {
        self.presentation = presentation
        self.actions = actions
        self.navigateAction = navigateAction
    }

    public var body: some View {
        if presentation.isActive {
            VStack(alignment: .leading, spacing: 8) {
                if presentation.isMinimalDisplayMode {
                    Label(.RLocalizable.contentFilterMinimalLayoutNotice, systemSymbol: .exclamationmarkTriangle)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if presentation.hiddenCount > 0 || !presentation.unknownGalleries.isEmpty {
                    HStack {
                        if presentation.hiddenCount > 0 {
                            Text(.RLocalizable.contentFilterSummaryHidden(count: presentation.hiddenCount))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !presentation.unknownGalleries.isEmpty {
                            Button {
                                actions?.toggleUnknown()
                            } label: {
                                let unknownCount = presentation.unknownGalleries.count
                                Label(
                                    .RLocalizable.contentFilterUnknownSection(count: unknownCount),
                                    systemSymbol: presentation.showsUnknown ? .chevronUp : .chevronDown
                                )
                                .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier(AccessibilityIdentifiers.contentFilterUnknownToggle)
                        }
                    }
                }

                scanStatusRow

                if presentation.showsUnknown && !presentation.unknownGalleries.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(presentation.unknownGalleries) { gallery in
                            Button {
                                navigateAction?(gallery)
                            } label: {
                                HStack(alignment: .center, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(gallery.title)
                                            .font(.caption)
                                            .lineLimit(1)
                                            .foregroundStyle(.primary)
                                        if let reason = presentation.unknownReasons[gallery.gid] {
                                            Text(reason.localizedDescription)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Image(systemSymbol: .chevronRight)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                            .interactiveHover(.highlight, in: HoverTextButtonShape())
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(10)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 10))
            .accessibilityIdentifier(AccessibilityIdentifiers.contentFilterBanner)
        }
    }

    @ViewBuilder private var scanStatusRow: some View {
        switch presentation.scanStatus {
        case .idle:
            EmptyView()
        case .scanning(let remaining):
            HStack(spacing: 6) {
                ProgressView()
                Text(.RLocalizable.contentFilterScanInProgress(count: remaining))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .pausedBudget:
            pausedRow(.RLocalizable.contentFilterScanPausedBudget)
        case .pausedRateLimited:
            pausedRow(.RLocalizable.contentFilterScanPausedRateLimit)
        case .pausedWiFiOnly:
            pausedRow(.RLocalizable.contentFilterScanPausedWifi)
        }
    }

    private func pausedRow(_ text: LocalizedStringResource) -> some View {
        HStack {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(.RLocalizable.contentFilterActionResumeScan) {
                actions?.resumeScan()
            }
            .font(.caption)
            .buttonStyle(.bordered)
        }
    }
}

public struct ContentFilterAllFilteredView: View {
    private let presentation: GalleryContentFilterPresentation
    private let actions: GalleryContentFilterActions?

    public init(
        presentation: GalleryContentFilterPresentation,
        actions: GalleryContentFilterActions?
    ) {
        self.presentation = presentation
        self.actions = actions
    }

    public var body: some View {
        ContentUnavailableView {
            Label(.RLocalizable.contentFilterAllFilteredTitle, systemSymbol: .line3HorizontalDecreaseCircle)
        } description: {
            Text(.RLocalizable.contentFilterAllFilteredDescription(count: presentation.rawCount))
        } actions: {
            if presentation.canContinuePagination {
                Button(.RLocalizable.contentFilterActionContinueSearch) {
                    actions?.continueSearch()
                }
                .buttonStyle(.borderedProminent)
            }
            if !presentation.unknownGalleries.isEmpty {
                let toggleTitle: LocalizedStringResource = presentation.showsUnknown
                    ? .RLocalizable.contentFilterActionHideUnknown
                    : .RLocalizable.contentFilterActionViewUnknown
                Button(toggleTitle) {
                    actions?.toggleUnknown()
                }
                .buttonStyle(.bordered)
            }
            Button(.RLocalizable.contentFilterActionDisableFilters) {
                actions?.disableFilters()
            }
            .buttonStyle(.bordered)
        }
    }
}
