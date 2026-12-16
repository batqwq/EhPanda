import AnalyticsClient
public import AppModels
import AppTools
public import ClassificationClient
public import ComposableArchitecture
public import FiltersFeature
import Foundation
import GalleryClient
import HapticsClient
import NetworkingFeature
public import QuickSearchFeature
public import Sharing

@Reducer
public struct DetailSearchReducer: Sendable {
    @Reducer
    public enum Destination {
        case filters(FiltersReducer)
        case quickSearch(QuickSearchReducer)
        case newSavedSearch(NewSavedSearchReducer)
    }

    public enum Delegate: Equatable, Sendable {
        case pushDetail(Gallery)
    }

    private enum CancelID {
        case fetchGalleries, fetchMoreGalleries, fullColorScan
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
        public var contentFilter = ContentFilterListState()
        public var pageNumber = PageNumber()
        public var loadingState: LoadingState = .idle
        public var footerLoadingState: LoadingState = .idle

        public init(keyword: String = "") {
            self.keyword = keyword
            self.lastKeyword = keyword
        }

        public var contentFilterEvaluation: ContentFilterEvaluationResult {
            contentFilter.evaluate(
                galleries: galleries,
                setting: setting,
                inFavorites: false
            )
        }

        public var displayedGalleries: [Gallery] {
            contentFilterEvaluation.visibleGalleries
        }

        /// Whether Save Search is enabled for the keyword this page shows.
        public var canSaveSearch: Bool {
            NewSavedSearchReducer.canSave(keyword: lastKeyword, into: savedSearches)
        }
    }

    public enum Action: BindableAction {
        case binding(BindingAction<State>)
        case delegate(Delegate)
        case reading(GalleryReadingReducer.Action)
        case contentFilter(ContentFilterAction)
        case filtersButtonTapped
        case quickSearchButtonTapped
        case saveSearchButtonTapped
        case destination(PresentationAction<Destination.Action>)

        case onPresented
        case fetchGalleries(String? = nil)
        case fetchGalleriesDone(Result<(pageNumber: PageNumber, galleries: [Gallery]), AppError>)
        case fetchMoreGalleries
        case fetchMoreGalleriesDone(Result<(pageNumber: PageNumber, galleries: [Gallery]), AppError>)
    }

    @Dependency(\.analyticsClient) private var analyticsClient
    @Dependency(\.classificationClient) private var classificationClient
    @Dependency(\.continuousClock) private var clock
    @Dependency(\.date) private var date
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

            case .delegate(.pushDetail):
                state.reading.cancelOpening()
                return .none

            case .reading:
                return .none

            case .contentFilter(let filterAction):
                let outcome = ContentFilterListEffectHelper.reduce(
                    filterAction,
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
                    return .merge(outcome.effect, autoPaginationEffectIfNeeded(&state))
                }

            case .filtersButtonTapped:
                state.destination = .filters(FiltersReducer.State())
                // Presenting the sheet loads the persisted filters into it, replacing the form's
                // former `onAppear`. Every screen that presents Filters must send this.
                return .merge(
                    .run(operation: { _ in analyticsClient.send(.filterPanelOpened(.detailSearch)) }),
                    .send(.destination(.presented(.filters(.fetchFilters))))
                )

            case .quickSearchButtonTapped:
                state.destination = .quickSearch(QuickSearchReducer.State())
                return .run(operation: { _ in analyticsClient.send(.quickSearchPanelOpened(.detailSearch)) })

            case .saveSearchButtonTapped:
                guard state.canSaveSearch else { return .none }
                state.destination = .newSavedSearch(NewSavedSearchReducer.State(id: uuid(), keyword: state.lastKeyword))
                return .none

            case .destination:
                return .none

            // Presentation-driven lifecycle: the host sends this in the state transition that pushes
            // this screen, replacing the former view `onAppear`. The empty guard keeps it idempotent.
            case .onPresented:
                guard state.galleries.isEmpty else { return .none }
                return .send(.fetchGalleries(state.keyword))

            case .fetchGalleries(let keyword):
                guard state.loadingState != .loading else { return .none }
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
                    surface: .detailSearch,
                    isVerifiedList: !state.contentFilter.isMinimalDisplayMode
                )
                let lastRequestDate = state.contentFilter.lastSearchRequestDate
                let requestNow: Date?
                if acceleration.wasAccelerated {
                    let currentNow = date.now
                    state.contentFilter.lastSearchRequestDate = currentNow
                    requestNow = currentNow
                } else {
                    requestNow = nil
                }
                return .run { send in
                    let shouldProceed = await ContentFilterListEffectHelper.waitForAcceleratedSearchSpacingIfNeeded(
                        wasAccelerated: acceleration.wasAccelerated,
                        lastRequestDate: lastRequestDate,
                        now: requestNow,
                        clock: clock
                    )
                    guard shouldProceed else { return }
                    do throws(AppError) {
                        let response = try await galleryClient.fetchSearchGalleries(
                            host, acceleration.effectiveKeyword, filter
                        )
                        if response.isMinimalDisplayMode {
                            await send(.contentFilter(.setMinimalDisplayMode(true)))
                        }
                        await send(
                            .fetchGalleriesDone(.success((response.pageNumber, response.galleries)))
                        )
                    } catch {
                        await send(.fetchGalleriesDone(.failure(error)))
                    }
                }
                .cancellable(id: CancelID.fetchGalleries)

            case .fetchGalleriesDone(let result):
                state.loadingState = .idle
                switch result {
                case .success(let (pageNumber, galleries)):
                    // The page's cursor is kept even when the page is empty, since the next page is fetched from it.
                    state.pageNumber = pageNumber
                    state.galleries = galleries
                    let scanEffect = refreshClassification(&state)
                    if galleries.isEmpty {
                        state.loadingState = .failed(.notFound)
                        return pageNumber.hasNextPage()
                            ? .merge(scanEffect, .send(.fetchMoreGalleries))
                            : scanEffect
                    }
                    let autoPage = autoPaginationEffectIfNeeded(&state)
                    return .merge(scanEffect, autoPage)
                case .failure(let error):
                    state.loadingState = .failed(error)
                }
                return .none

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
                    surface: .detailSearch,
                    isVerifiedList: !state.contentFilter.isMinimalDisplayMode
                )
                let lastRequestDate = state.contentFilter.lastSearchRequestDate
                let requestNow: Date?
                if acceleration.wasAccelerated {
                    let currentNow = date.now
                    state.contentFilter.lastSearchRequestDate = currentNow
                    requestNow = currentNow
                } else {
                    requestNow = nil
                }
                return .run { send in
                    let shouldProceed = await ContentFilterListEffectHelper.waitForAcceleratedSearchSpacingIfNeeded(
                        wasAccelerated: acceleration.wasAccelerated,
                        lastRequestDate: lastRequestDate,
                        now: requestNow,
                        clock: clock
                    )
                    guard shouldProceed else { return }
                    do throws(AppError) {
                        let response = try await galleryClient.fetchMoreSearchGalleries(
                            host, acceleration.effectiveKeyword, filter, cursor
                        )
                        if response.isMinimalDisplayMode {
                            await send(.contentFilter(.setMinimalDisplayMode(true)))
                        }
                        await send(
                            .fetchMoreGalleriesDone(
                                .success((response.pageNumber, response.galleries))
                            )
                        )
                    } catch {
                        await send(.fetchMoreGalleriesDone(.failure(error)))
                    }
                }
                .cancellable(id: CancelID.fetchMoreGalleries)

            case .fetchMoreGalleriesDone(let result):
                state.footerLoadingState = .idle
                switch result {
                case .success(let (pageNumber, galleries)):
                    let previous = state.pageNumber
                    state.pageNumber = pageNumber
                    let appended = state.galleries.appendNew(galleries)
                    let scanEffect = refreshClassification(&state)
                    if appended > 0 {
                        state.loadingState = .idle
                        return .merge(scanEffect, autoPaginationEffectIfNeeded(&state))
                    }
                    // Nothing new leaves the last gallery where it was, so no scroll will ask again: go on from here.
                    return pageNumber.advances(from: previous)
                        ? .merge(scanEffect, .send(.fetchMoreGalleries))
                        : scanEffect

                case .failure(let error):
                    state.footerLoadingState = .failed(error)
                }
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
        .ifLet(\.$destination, action: \.destination)
        .signalsErrors(of: \.loadingState.failed, on: .detailSearch)
        .signalsErrors(of: \.footerLoadingState.failed, on: .detailSearch)
    }

    private func refreshClassification(_ state: inout State) -> Effect<Action> {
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

    private func autoPaginationEffectIfNeeded(_ state: inout State) -> Effect<Action> {
        guard state.setting.hasActiveContentFilters,
              !state.contentFilter.autoPagedThisCycle,
              state.pageNumber.hasNextPage(),
              !state.galleries.isEmpty,
              state.footerLoadingState != .loading
        else { return .none }
        let evaluation = state.contentFilterEvaluation
        guard evaluation.visibleGalleries.isEmpty,
              evaluation.pendingFullColorCount == 0
        else { return .none }
        state.contentFilter.autoPagedThisCycle = true
        return .send(.fetchMoreGalleries)
    }
}

extension DetailSearchReducer.Destination.State: Equatable, Sendable {}
