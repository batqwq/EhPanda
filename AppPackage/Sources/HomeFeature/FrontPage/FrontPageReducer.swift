import AnalyticsClient
public import AppModels
import AppTools
public import ClassificationClient
public import ComposableArchitecture
public import DateSeekFeature
public import DetailFeature
public import FiltersFeature
import Foundation
import GalleryClient
import HapticsClient
public import NetworkingFeature
public import Sharing

@Reducer
public struct FrontPageReducer: Sendable {
    public enum Delegate: Equatable, Sendable {
        case pushDetail(Gallery)
    }

    @Reducer
    public enum Destination {
        case filters(FiltersReducer)
        case dateSeek(DateSeekReducer)
    }

    private enum CancelID {
        case fetchGalleries, fetchMoreGalleries, fetchDateSeekGalleries, fullColorScan
    }

    @ObservableState
    public struct State: Equatable {
        @SharedReader(.globalFilter) public var globalFilter: Filter
        @SharedReader(.tagTranslator) public var tagTranslator: TagTranslator
        @Shared(.setting) public var setting: Setting
        public var reading = GalleryReadingReducer.State()
        @Presents public var destination: Destination.State?
        public var keyword = ""

        var titleMatchedGalleries: [Gallery] {
            guard !keyword.isEmpty else { return galleries }
            return galleries.filter({ $0.titleMatches(keyword) })
        }

        var contentFilterEvaluation: ContentFilterEvaluationResult {
            contentFilter.evaluate(
                galleries: galleries,
                keyword: keyword,
                setting: setting,
                inFavorites: false
            )
        }

        var filteredGalleries: [Gallery] {
            contentFilterEvaluation.visibleGalleries
        }
        public var galleries = [Gallery]()
        public var pageNumber = PageNumber()
        public var dateSeekNavigation: DateSeekNavigation?
        public var loadingState: LoadingState = .idle
        public var footerLoadingState: LoadingState = .idle
        public var contentFilter = ContentFilterListState()

        public init() {}

    }

    public enum Action: BindableAction {
        case binding(BindingAction<State>)
        case onPresented
        case delegate(Delegate)
        case reading(GalleryReadingReducer.Action)
        case filtersButtonTapped
        case dateSeekButtonTapped(DateSeekNavigation)
        case destination(PresentationAction<Destination.Action>)
        case contentFilter(ContentFilterAction)

        case fetchGalleries
        case fetchGalleriesDone(Result<GalleriesResult, AppError>)
        case fetchMoreGalleries
        case fetchMoreGalleriesDone(Result<GalleriesResult, AppError>)
        case performDateSeekDone(Result<GalleriesResult, AppError>)
    }

    @Dependency(\.analyticsClient) private var analyticsClient
    @Dependency(\.classificationClient) private var classificationClient
    @Dependency(\.continuousClock) private var clock
    @Dependency(\.date) private var date
    @Dependency(\.galleryClient) private var galleryClient
    @Dependency(\.hapticsClient) private var hapticsClient

    public init() {}

    public var body: some Reducer<State, Action> {
        BindingReducer()
        Scope(\.reading, action: \.reading, GalleryReadingReducer.init)

        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            // Presentation-driven lifecycle: the presenting reducer sends this as part of the
            // state transition that pushes this screen, replacing the former view `onAppear`.
            // The empty guard keeps it idempotent — re-presenting a populated list refetches nothing.
            case .onPresented:
                guard state.galleries.isEmpty else { return .none }
                return .send(.fetchGalleries)

            case .delegate(.pushDetail):
                state.reading.cancelOpening()
                return .none

            case .reading:
                return .none

            case .filtersButtonTapped:
                state.destination = .filters(FiltersReducer.State())
                // Presenting the sheet loads the persisted filters into it, replacing the form's
                // former `onAppear`. Every screen that presents Filters must send this.
                // Records that the filter panel was opened here (D-14). Applying a filter mutates a
                // persisted shared value with no distinct reducer action, so only the open is counted.
                return .merge(
                    .send(.destination(.presented(.filters(.fetchFilters)))),
                    .run(operation: { _ in analyticsClient.send(.filterPanelOpened(.frontPage)) })
                )

            case .dateSeekButtonTapped(let navigation):
                state.destination = .dateSeek(.init(navigation: navigation))
                return .none

            case .fetchGalleries:
                guard state.loadingState != .loading else { return .none }
                state.loadingState = .loading
                state.pageNumber.resetPages()
                if state.contentFilter.autoPagedThisCycle {
                    state.contentFilter.autoPagedThisCycle = false
                }
                let filter = state.globalFilter
                let host = state.setting.galleryHost
                let acceleration = SearchQueryAccelerator.accelerate(
                    keyword: "",
                    gayMode: state.setting.gayMode,
                    surface: .frontPage,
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
                        if acceleration.wasAccelerated {
                            return try await galleryClient.fetchSearchGalleries(
                                host, acceleration.effectiveKeyword, filter
                            )
                        }
                        return try await galleryClient.fetchFrontPageGalleries(host, filter)
                    }
                    await send(.fetchGalleriesDone(result))
                }
                .cancellable(id: CancelID.fetchGalleries)

            case .fetchGalleriesDone(let result):
                state.loadingState = .idle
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
                    guard !response.galleries.isEmpty else {
                        state.loadingState = .failed(.notFound)
                        return response.pageNumber.hasNextPage() ? .send(.fetchMoreGalleries) : .none
                    }
                    guard state.setting.hasActiveContentFilters else { return .none }
                    let scanEffect = refreshClassificationEffect(state: &state)
                    let autoPageEffect = autoPaginateIfNeeded(state: &state, cursorAdvanced: true)
                    return .merge(scanEffect, autoPageEffect)
                case .failure(let error):
                    state.loadingState = .failed(error)
                }
                return .none

            case .fetchMoreGalleries:
                guard state.footerLoadingState != .loading,
                      let cursor = state.pageNumber.nextCursor
                else { return .none }
                state.footerLoadingState = .loading
                let filter = state.globalFilter
                let host = state.setting.galleryHost
                let acceleration = SearchQueryAccelerator.accelerate(
                    keyword: "",
                    gayMode: state.setting.gayMode,
                    surface: .frontPage,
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
                        if acceleration.wasAccelerated {
                            return try await galleryClient.fetchMoreSearchGalleries(
                                host, acceleration.effectiveKeyword, filter, cursor
                            )
                        }
                        return try await galleryClient.fetchMoreFrontPageGalleries(host, filter, cursor)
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

            case .destination(.presented(.dateSeek(.delegate(.performSeek(let url))))):
                guard state.loadingState != .loading else { return .none }
                state.loadingState = .loading
                state.footerLoadingState = .idle
                state.pageNumber.resetPages()
                if state.contentFilter.autoPagedThisCycle {
                    state.contentFilter.autoPagedThisCycle = false
                }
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
            case: \.filters,
            hapticsClient: hapticsClient
        )
        .haptics(
            unwrapping: \.destination,
            case: \.dateSeek,
            hapticsClient: hapticsClient
        )
        .ifLet(\.$destination, action: \.destination)
        .signalsErrors(of: \.loadingState.failed, on: .frontPage)
        .signalsErrors(of: \.footerLoadingState.failed, on: .frontPage)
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

extension FrontPageReducer.Destination.State: Equatable, Sendable {}
