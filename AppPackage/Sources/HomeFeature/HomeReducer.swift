import AnalyticsClient
public import AppComponents
public import AppModels
import AppTools
public import ClassificationClient
public import ComposableArchitecture
public import Kingfisher
import LibraryClient
public import Sharing
public import SwiftUI

@Reducer
public struct HomeReducer: Sendable {
    private enum CancelID {
        case fullColorScan
    }

    @CasePathable
    public enum Delegate: Equatable, Sendable {
        /// Asks the app root to open a gallery's detail. The root knows the window's size classes,
        /// so it decides between a modal and `pushGalleryDetail` back to this host.
        case openGalleryDetail(Gallery)
        case openAccount
    }

    @ObservableState
    public struct State: Equatable {
        /// The carousel card Home first shows: the second, so a neighbor shows on each side.
        public static let initialCardPageIndex = 1

        @SharedReader(.globalFilter) public var globalFilter: AppModels.Filter
        @Shared(.setting) public var setting: Setting
        public var path = StackState<HomePath.State>()
        public var contentFilter = ContentFilterListState()
        public var device: WindowDevice = .other
        public var viewportSize: CGSize = .zero

        public var usesSplitLayout: Bool {
            guard case .duo = device else { return false }
            return device.supportsLandscapePanes(in: viewportSize)
        }
        @Presents public var sheet: HomeSheetReducer.State?
        var opensAccountAfterSheetDismissal = false
        public var cardPageIndex = Self.initialCardPageIndex
        public var currentCardID = ""
        public var allowsCardHitTesting = true
        public var rawCardColors = [String: [Color]]()
        var cardColors: [Color] {
            rawCardColors[currentCardID] ?? [.clear]
        }

        public var popularGalleries = [Gallery]()
        public var popularLoadingState: LoadingState = .idle
        public var frontPageGalleries = [Gallery]()
        public var frontPageLoadingState: LoadingState = .idle
        public var toplistsGalleries = [Int: [Gallery]]()
        public var toplistsLoadingState = [Int: LoadingState]()

        public init() {}

        public var displayedPopularGalleries: [Gallery] {
            guard setting.hasActiveContentFilters else { return popularGalleries }
            return contentFilter.evaluate(
                galleries: popularGalleries,
                setting: setting,
                inFavorites: false
            )
            .visibleGalleries
        }

        public var displayedFrontPageGalleries: [Gallery] {
            guard setting.hasActiveContentFilters else { return frontPageGalleries }
            return contentFilter.evaluate(
                galleries: frontPageGalleries,
                setting: setting,
                inFavorites: false
            )
            .visibleGalleries
        }

        public var displayedToplistsGalleries: [Int: [Gallery]] {
            guard setting.hasActiveContentFilters else { return toplistsGalleries }
            return toplistsGalleries.mapValues({ galleries in
                contentFilter.evaluate(
                    galleries: galleries,
                    setting: setting,
                    inFavorites: false
                )
                .visibleGalleries
            })
        }

        var allHomeGalleries: [Gallery] {
            var seen = Set<String>()
            var combined = [Gallery]()
            for gallery in popularGalleries + frontPageGalleries + toplistsGalleries.values.flatMap({ $0 }) {
                if seen.insert(gallery.gid).inserted {
                    combined.append(gallery)
                }
            }
            return combined
        }

        /// Shows `galleries` in the order received: ``HomeClient`` arranges the carousel, so the
        /// order is the client's to decide.
        mutating func setPopularGalleries(_ galleries: [Gallery]) {
            popularGalleries = galleries
            reconcileCarouselSelection(preserveCurrentCardID: false)
        }

        mutating func reconcileCarouselSelection(preserveCurrentCardID: Bool = true) {
            let displayed = displayedPopularGalleries
            guard !displayed.isEmpty else {
                cardPageIndex = 0
                if preserveCurrentCardID {
                    currentCardID = ""
                }
                return
            }
            if preserveCurrentCardID,
               !currentCardID.isEmpty,
               let matchingIndex = displayed.firstIndex(where: { $0.gid == currentCardID }) {
                cardPageIndex = matchingIndex
                return
            }
            let clampedIndex = min(max(0, cardPageIndex), displayed.count - 1)
            cardPageIndex = clampedIndex
            if let element = displayed.dropFirst(clampedIndex).first {
                currentCardID = element.gid
            }
        }

        mutating func setFrontPageGalleries(_ galleries: [Gallery]) {
            frontPageGalleries = Array(galleries.prefix(min(galleries.count, 25)))
                .removeDuplicates(by: \.trimmedTitle)
        }

    }

    public enum Action: BindableAction {
        case binding(BindingAction<State>)
        case onPresented
        case deviceChanged(WindowDevice)
        case viewportChanged(CGSize)
        case delegate(Delegate)
        case contentFilter(ContentFilterAction)
        case galleryTapped(Gallery, from: HomePane = .left)
        case pushGalleryDetail(Gallery)
        case sectionTapped(HomeSectionType)
        case miscTapped(HomeMiscGridType)
        case path(StackActionOf<HomePath>)
        case sheet(PresentationAction<HomeSheetReducer.Action>)
        case sheetDismissed
        case setAllowsCardHitTesting(Bool)
        case analyzeImageColors(gid: String, result: RetrieveImageResult)
        case analyzeImageColorsDone(gid: String, colors: [Color]?)

        case fetchAllGalleries
        case fetchAllToplistsGalleries
        case fetchPopularGalleries
        case fetchPopularGalleriesDone(Result<[Gallery], AppError>)
        case fetchFrontPageGalleries
        case fetchFrontPageGalleriesDone(Result<(pageNumber: PageNumber, galleries: [Gallery]), AppError>)
        case fetchToplistsGalleries(index: Int, pageNum: Int? = nil)
        case fetchToplistsGalleriesDone(
            index: Int, result: Result<(pageNumber: PageNumber, galleries: [Gallery]), AppError>
        )
    }

    // Not `private`: this reducer's body lives in `HomeReducer+Body.swift`, so its dependencies
    // are file-crossing `internal`.
    @Dependency(\.analyticsClient) var analyticsClient
    @Dependency(\.classificationClient) var classificationClient
    @Dependency(\.continuousClock) var clock
    @Dependency(\.homeClient) var homeClient
    @Dependency(\.libraryClient) var libraryClient

    static var cancelIDForFullColorScan: some Hashable & Sendable {
        CancelID.fullColorScan
    }

    public init() {}

    public var body: some Reducer<State, Action> { reducerBody }
}
