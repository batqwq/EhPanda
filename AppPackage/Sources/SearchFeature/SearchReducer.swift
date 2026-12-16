import AnalyticsClient
public import AppModels
import AppTools
public import ClassificationClient
public import ComposableArchitecture
public import DateSeekFeature
public import DetailFeature
import DownloadClient
public import FiltersFeature
import Foundation
import GalleryClient
import HapticsClient
public import NetworkingFeature
public import QuickSearchFeature
public import Sharing

@Reducer
public struct SearchReducer: Sendable {
    public enum Delegate: Equatable, Sendable {
        case pushDetail(Gallery)
        case searchPerformed(String)
    }

    @Reducer
    public enum Destination {
        case filters(FiltersReducer)
        case quickSearch(QuickSearchReducer)
        case newSavedSearch(NewSavedSearchReducer)
        case dateSeek(DateSeekReducer)
    }

    private enum CancelID {
        case fetchGalleries, fetchMoreGalleries, observeDownloads, fetchDateSeekGalleries, fullColorScan
    }

    @ObservableState
    public struct State: Equatable {
        @SharedReader(.searchFilter) public var searchFilter: Filter
        @SharedReader(.tagTranslator) public var tagTranslator: TagTranslator
        @Shared(.setting) public var setting: Setting
        @SharedReader(.savedSearches) public var savedSearches: [SavedSearch]
        public var reading = GalleryReadingReducer.State()
        @Presents public var destination: Destination.State?
        public var keyword = ""
        public var lastKeyword = ""

        public var galleries = [Gallery]()
        public var pageNumber = PageNumber()
        public var dateSeekNavigation: DateSeekNavigation?
        public var loadingState: LoadingState = .idle
        public var footerLoadingState: LoadingState = .idle
        public var downloadBadges = [String: DownloadBadge]()
        public var contentFilter = ContentFilterListState()

        public init(keyword: String = "") {
            self.keyword = keyword
            lastKeyword = keyword
        }

        /// Whether Save Search is enabled for the keyword this page shows.
        public var canSaveSearch: Bool {
            NewSavedSearchReducer.canSave(keyword: lastKeyword, into: savedSearches)
        }

        var contentFilterEvaluation: ContentFilterEvaluationResult {
            contentFilter.evaluate(
                galleries: galleries,
                setting: setting,
                inFavorites: false
            )
        }

        var displayedGalleries: [Gallery] {
            contentFilterEvaluation.visibleGalleries
        }
    }

    public enum Action: BindableAction {
        case binding(BindingAction<State>)
        case onPresented
        case delegate(Delegate)
        case reading(GalleryReadingReducer.Action)
        case filtersButtonTapped
        case quickSearchButtonTapped
        case saveSearchButtonTapped
        case dateSeekButtonTapped(DateSeekNavigation)
        case destination(PresentationAction<Destination.Action>)
        case contentFilter(ContentFilterAction)

        case fetchGalleries(String? = nil)
        case fetchGalleriesDone(Result<GalleriesResult, AppError>)
        case fetchMoreGalleries
        case fetchMoreGalleriesDone(Result<GalleriesResult, AppError>)
        case observeDownloads
        case observeDownloadsDone([DownloadedGallery])
        case performDateSeekDone(Result<GalleriesResult, AppError>)
    }

    @Dependency(\.analyticsClient) private var analyticsClient
    @Dependency(\.classificationClient) private var classificationClient
    @Dependency(\.continuousClock) private var clock
    @Dependency(\.date) private var date
    @Dependency(\.downloadClient) private var downloadClient
    @Dependency(\.galleryClient) private var galleryClient
    @Dependency(\.hapticsClient) private var hapticsClient
    @Dependency(\.uuid) private var uuid

    public init() {}

    public var body: some Reducer<State, Action> {
        BindingReducer()
        Scope(\.reading, action: \.reading, GalleryReadingReducer.init)
            .onChange(of: \.keyword) { _, state in
                if !state.keyword.isEmpty {
                    state.lastKeyword = state.keyword
                }
                return .none
            }

        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            // Presentation-driven lifecycle: the presenting reducer sends this as part of the
            // state transition that pushes this screen, replacing the former view `onAppear`.
            // The empty guard keeps it idempotent — re-presenting a populated list refetches nothing.
            case .onPresented:
                guard state.galleries.isEmpty else { return .send(.observeDownloads) }
                return .merge(
                    .send(.observeDownloads),
                    .send(.fetchGalleries())
                )

            case .delegate(.pushDetail):
                state.reading.cancelOpening()
                return .none

            case .delegate:
                return .none

            case .reading:
                return .none

            case .filtersButtonTapped:
                state.destination = .filters(FiltersReducer.State())
                // Presenting the sheet loads the persisted filters into it, replacing the form's
                // former `onAppear`. Every screen that presents Filters must send this.
                // Records that the filter panel was opened from the Search surface (D-14).
                return .merge(
                    .send(.destination(.presented(.filters(.fetchFilters)))),
                    .run(operation: { _ in analyticsClient.send(.filterPanelOpened(.search)) })
                )

            case .quickSearchButtonTapped:
                state.destination = .quickSearch(QuickSearchReducer.State())
                // Records that the quick-search panel was opened from the Search surface (D-14).
                return .run(operation: { _ in analyticsClient.send(.quickSearchPanelOpened(.search)) })

            case .saveSearchButtonTapped:
                guard state.canSaveSearch else { return .none }
                state.destination = .newSavedSearch(NewSavedSearchReducer.State(id: uuid(), keyword: state.lastKeyword))
                return .none

            case .dateSeekButtonTapped(let navigation):
                state.destination = .dateSeek(.init(navigation: navigation))
                return .none

            case .fetchGalleries(let keyword):
                // The performed keyword is what the host records into search history: an explicit
                // keyword when provided, otherwise the current `lastKeyword`. Emit it even when a
                // fetch is already in flight, matching the previous host-observes-every-fetch behavior.
                let historyEffect: Effect<Action> = .send(.delegate(.searchPerformed(keyword ?? state.lastKeyword)))
                guard state.loadingState != .loading else { return historyEffect }
                if let keyword = keyword {
                    state.keyword = keyword
                    state.lastKeyword = keyword
                }
                state.loadingState = .loading
                state.pageNumber.resetPages()
                if state.contentFilter.autoPagedThisCycle {
                    state.contentFilter.autoPagedThisCycle = false
                }
                let filter = state.searchFilter
                let host = state.setting.galleryHost
                let acceleration = SearchQueryAccelerator.accelerate(
                    keyword: state.lastKeyword,
                    gayMode: state.setting.gayMode,
                    surface: .search,
                    isVerifiedList: !state.contentFilter.isMinimalDisplayMode
                )
                let previousDate = state.contentFilter.lastSearchRequestDate
                let requestNow: Date?
                if acceleration.wasAccelerated {
                    let currentNow = date.now
                    state.contentFilter.lastSearchRequestDate = currentNow
                    requestNow = currentNow
                } else {
                    requestNow = nil
                }
                return .merge(
                    historyEffect,
                    .run { send in
                        let canProceed = await ContentFilterListEffectHelper.waitForAcceleratedSearchSpacingIfNeeded(
                            wasAccelerated: acceleration.wasAccelerated,
                            lastRequestDate: previousDate,
                            now: requestNow,
                            clock: clock
                        )
                        guard canProceed else { return }
                        let result = await Result.Swift::init { () async throws(AppError) in
                            try await galleryClient.fetchSearchGalleries(host, acceleration.effectiveKeyword, filter)
                        }
                        await send(.fetchGalleriesDone(result))
                    }
                    .cancellable(id: CancelID.fetchGalleries)
                )

            case .fetchGalleriesDone(let result):
                state.loadingState = .idle
                // The performed-search signal is emitted here, at fetch completion — the only point
                // the result count is known. The fetch-request case emits nothing, so a search is
                // counted exactly once and retries never double-count (T-14-13). The keyword is
                // reduced to a SearchShape at the call site and never forwarded; only its word-count
                // bucket, tag-syntax flag and exact length cross the boundary (D-06/D-07/D-08).
                let resultCount: Int = switch result {
                case .success(let response): response.galleries.count
                case .failure: 0
                }
                let searchPerformed = Effect<Action>.run(operation: { [keyword = state.lastKeyword] _ in
                    analyticsClient.send(.searchPerformed(
                        shape: SearchShape(keyword: keyword),
                        resultCount: CountBucket(count: resultCount)
                    ))
                })
                switch result {
                case .success(let response):
                    // The page's cursor is kept even when the page is empty, since the next page is fetched from it.
                    state.pageNumber = response.pageNumber
                    state.dateSeekNavigation = response.dateSeekNavigation
                    state.galleries = response.galleries
                    if state.contentFilter.isMinimalDisplayMode != response.isMinimalDisplayMode {
                        state.contentFilter.isMinimalDisplayMode = response.isMinimalDisplayMode
                    }
                    if state.contentFilter.autoPagedThisCycle {
                        state.contentFilter.autoPagedThisCycle = false
                    }
                    if response.galleries.isEmpty {
                        state.loadingState = .failed(.notFound)
                        guard response.pageNumber.hasNextPage() else { return searchPerformed }
                        return .merge(searchPerformed, .send(.fetchMoreGalleries))
                    }
                    guard state.setting.hasActiveContentFilters else { return searchPerformed }
                    return .merge(
                        searchPerformed,
                        refreshClassificationEffect(state: &state),
                        autoPaginateIfNeeded(state: &state, cursorAdvanced: true)
                    )
                case .failure(let error):
                    state.loadingState = .failed(error)
                }
                return searchPerformed

            case .fetchMoreGalleries:
                guard state.footerLoadingState != .loading,
                      let cursor = state.pageNumber.nextCursor
                else { return .none }
                state.footerLoadingState = .loading
                let filter = state.searchFilter
                let host = state.setting.galleryHost
                let acceleration = SearchQueryAccelerator.accelerate(
                    keyword: state.lastKeyword,
                    gayMode: state.setting.gayMode,
                    surface: .search,
                    isVerifiedList: !state.contentFilter.isMinimalDisplayMode
                )
                let previousDate = state.contentFilter.lastSearchRequestDate
                let requestNow: Date?
                if acceleration.wasAccelerated {
                    let currentNow = date.now
                    state.contentFilter.lastSearchRequestDate = currentNow
                    requestNow = currentNow
                } else {
                    requestNow = nil
                }
                return .run { send in
                    let canProceed = await ContentFilterListEffectHelper.waitForAcceleratedSearchSpacingIfNeeded(
                        wasAccelerated: acceleration.wasAccelerated,
                        lastRequestDate: previousDate,
                        now: requestNow,
                        clock: clock
                    )
                    guard canProceed else { return }
                    let result = await Result.Swift::init { () async throws(AppError) in
                        try await galleryClient.fetchMoreSearchGalleries(
                            host, acceleration.effectiveKeyword, filter, cursor
                        )
                    }
                    await send(.fetchMoreGalleriesDone(result))
                }
                .cancellable(id: CancelID.fetchMoreGalleries)

            case .fetchMoreGalleriesDone(let result):
                state.footerLoadingState = .idle
                switch result {
                case .success(let response):
                    let previous = state.pageNumber
                    state.pageNumber = response.pageNumber
                    state.dateSeekNavigation = response.dateSeekNavigation
                    if state.contentFilter.isMinimalDisplayMode != response.isMinimalDisplayMode {
                        state.contentFilter.isMinimalDisplayMode = response.isMinimalDisplayMode
                    }
                    let cursorAdvanced = response.pageNumber.advances(from: previous)
                    if state.galleries.appendNew(response.galleries) > 0 {
                        state.loadingState = .idle
                        guard state.setting.hasActiveContentFilters else { return .none }
                        return .merge(
                            refreshClassificationEffect(state: &state),
                            autoPaginateIfNeeded(state: &state, cursorAdvanced: cursorAdvanced)
                        )
                    }
                    if state.setting.hasActiveContentFilters, state.contentFilter.autoPagedThisCycle {
                        return .none
                    }
                    // Nothing new leaves the last gallery where it was, so no scroll will ask again: go on from here.
                    guard cursorAdvanced else { return .none }
                    if state.setting.hasActiveContentFilters {
                        state.contentFilter.autoPagedThisCycle = true
                    }
                    return .send(.fetchMoreGalleries)

                case .failure(let error):
                    state.footerLoadingState = .failed(error)
                }
                return .none

            case .observeDownloads:
                return .run { send in
                    for await downloads in downloadClient.observeDownloads() {
                        await send(.observeDownloadsDone(downloads))
                    }
                }
                .cancellable(id: CancelID.observeDownloads, cancelInFlight: true)

            case .observeDownloadsDone(let downloads):
                state.downloadBadges = Dictionary(
                    uniqueKeysWithValues: downloads.map({ ($0.gid, $0.badge) })
                )
                return .none

            case .destination(.presented(.dateSeek(.delegate(.performSeek(let url))))):
                guard state.loadingState != .loading else { return .none }
                state.loadingState = .loading
                state.footerLoadingState = .idle
                state.pageNumber.resetPages()
                let host = state.setting.galleryHost
                return .run { send in
                    let result = await Result.Swift::init { () async throws(AppError) in
                        try await galleryClient.fetchDateSeekGalleries(host, url)
                    }
                    await send(.performDateSeekDone(result))
                }
                .cancellable(id: CancelID.fetchDateSeekGalleries)

            case .performDateSeekDone(let result):
                state.loadingState = .idle
                switch result {
                case .success(let response):
                    let galleries = response.galleries
                    if state.contentFilter.isMinimalDisplayMode != response.isMinimalDisplayMode {
                        state.contentFilter.isMinimalDisplayMode = response.isMinimalDisplayMode
                    }
                    guard !galleries.isEmpty else {
                        state.loadingState = .failed(.notFound)
                        return .none
                    }
                    state.pageNumber = response.pageNumber
                    state.dateSeekNavigation = response.dateSeekNavigation
                    state.galleries = galleries
                    guard state.setting.hasActiveContentFilters else { return .none }
                    return .merge(
                        refreshClassificationEffect(state: &state),
                        autoPaginateIfNeeded(state: &state, cursorAdvanced: true)
                    )
                case .failure(let error):
                    state.loadingState = .failed(error)
                }
                return .none

            case .contentFilter(let action):
                let outcome = ContentFilterListEffectHelper.reduce(
                    action,
                    context: ContentFilterContext(
                        rawGalleries: state.galleries,
                        setting: state.setting,
                        inFavorites: false
                    ),
                    state: &state.contentFilter,
                    runtime: ContentFilterRuntime(
                        cancelID: CancelID.fullColorScan,
                        classificationClient: classificationClient,
                        clock: clock,
                        embed: Action.contentFilter
                    )
                )
                switch outcome.followUp {
                case .none:
                    return outcome.effect
                case .disableFilters:
                    state.$setting.withLock {
                        $0.gayMode = .off
                        $0.fullColorOnly = false
                    }
                    return outcome.effect
                case .continueSearch:
                    return state.pageNumber.hasNextPage()
                        ? .merge(outcome.effect, .send(.fetchMoreGalleries))
                        : outcome.effect
                case .checkAutoPagination:
                    return .merge(outcome.effect, autoPaginateIfNeeded(state: &state, cursorAdvanced: true))
                }

            case .destination:
                return .none
            }
        }
        .haptics(
            unwrapping: \.destination,
            case: \.quickSearch,
            hapticsClient: hapticsClient
        )
        .haptics(
            unwrapping: \.destination,
            case: \.newSavedSearch,
            hapticsClient: hapticsClient
        )
        .haptics(
            unwrapping: \.destination,
            case: \.filters,
            hapticsClient: hapticsClient
        )
        .haptics(
            unwrapping: \.destination,
            case: \.dateSeek,
            hapticsClient: hapticsClient
        )
        .ifLet(\.$destination, action: \.destination)
        .signalsErrors(of: \.loadingState.failed, on: .search)
        .signalsErrors(of: \.footerLoadingState.failed, on: .search)
    }

    private func refreshClassificationEffect(state: inout State) -> Effect<Action> {
        ContentFilterListEffectHelper.refreshClassification(
            context: ContentFilterContext(
                rawGalleries: state.galleries,
                setting: state.setting,
                inFavorites: false
            ),
            state: &state.contentFilter,
            runtime: ContentFilterRuntime(
                cancelID: CancelID.fullColorScan,
                classificationClient: classificationClient,
                clock: clock,
                embed: Action.contentFilter
            )
        )
    }

    private func autoPaginateIfNeeded(state: inout State, cursorAdvanced: Bool) -> Effect<Action> {
        guard state.setting.hasActiveContentFilters,
              cursorAdvanced,
              !state.contentFilter.autoPagedThisCycle,
              state.pageNumber.hasNextPage(),
              !state.galleries.isEmpty
        else { return .none }
        let evaluation = state.contentFilterEvaluation
        guard evaluation.visibleGalleries.isEmpty,
              evaluation.pendingFullColorCount == 0
        else { return .none }
        state.contentFilter.autoPagedThisCycle = true
        return .send(.fetchMoreGalleries)
    }
}

extension SearchReducer.Destination.State: Equatable, Sendable {}
