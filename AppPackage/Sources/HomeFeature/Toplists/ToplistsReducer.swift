import AnalyticsClient
public import AppComponents
public import AppModels
import AppTools
public import ClassificationClient
public import ComposableArchitecture
public import DetailFeature
import GalleryClient
import HapticsClient
import Resources
public import Sharing
import UIKit

@Reducer
public struct ToplistsReducer: Sendable {
    public enum Delegate: Equatable, Sendable {
        case pushDetail(Gallery)
    }

    public enum Alert: Equatable, Sendable {
        case performJumpPage
    }

    private enum CancelID {
        case fetchGalleries, fetchMoreGalleries, fullColorScan
    }

    @ObservableState
    public struct State: Equatable {
        @SharedReader(.tagTranslator) public var tagTranslator: TagTranslator
        @Shared(.setting) public var setting: Setting
        public var reading = GalleryReadingReducer.State()
        public var keyword = ""
        public var jumpPageIndex = ""
        @Presents public var alert: AppAlertState<Alert>?

        public var type: ToplistsType = .yesterday

        var titleMatchedGalleries: [Gallery] {
            let current = galleries ?? []
            guard !keyword.isEmpty else { return current }
            return current.filter({ $0.titleMatches(keyword) })
        }

        var contentFilterEvaluation: ContentFilterEvaluationResult {
            contentFilter.evaluate(
                galleries: galleries ?? [],
                keyword: keyword,
                setting: setting,
                inFavorites: false
            )
        }

        var filteredGalleries: [Gallery]? {
            guard galleries != nil else { return nil }
            return contentFilterEvaluation.visibleGalleries
        }

        public var rawGalleries = [ToplistsType: [Gallery]]()
        public var rawPageNumber = [ToplistsType: PageNumber]()
        public var rawLoadingState = [ToplistsType: LoadingState]()
        public var rawFooterLoadingState = [ToplistsType: LoadingState]()
        public var contentFilter = ContentFilterListState()

        var galleries: [Gallery]? {
            rawGalleries[type]
        }
        var pageNumber: PageNumber? {
            rawPageNumber[type]
        }
        var loadingState: LoadingState? {
            rawLoadingState[type]
        }
        var footerLoadingState: LoadingState? {
            rawFooterLoadingState[type]
        }

        public init() {}
    }

    public enum Action: BindableAction {
        case binding(BindingAction<State>)
        case onPresented
        case delegate(Delegate)
        case reading(GalleryReadingReducer.Action)
        case setToplistsType(ToplistsType)
        case contentFilter(ContentFilterAction)

        case alert(PresentationAction<Alert>)
        case presentJumpPageAlert

        case fetchGalleries(pageNum: Int? = nil)
        case fetchGalleriesDone(
            type: ToplistsType, result: Result<(pageNumber: PageNumber, galleries: [Gallery]), AppError>
        )
        case fetchMoreGalleries
        case fetchMoreGalleriesDone(
            type: ToplistsType, result: Result<(pageNumber: PageNumber, galleries: [Gallery]), AppError>
        )
    }

    @Dependency(\.classificationClient) private var classificationClient
    @Dependency(\.continuousClock) private var clock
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
                guard state.galleries?.isEmpty != false else { return .none }
                return .send(.fetchGalleries())

            case .delegate(.pushDetail):
                state.reading.cancelOpening()
                return .none

            case .reading:
                return .none

            case .setToplistsType(let type):
                guard type != state.type else { return .none }
                state.type = type
                state.reading.cancelOpening()
                if state.contentFilter.autoPagedThisCycle {
                    state.contentFilter.autoPagedThisCycle = false
                }
                let scanEffect = refreshClassificationEffect(state: &state)
                guard state.galleries?.isEmpty != false else { return scanEffect }
                return .merge(scanEffect, .send(.fetchGalleries()))

            case .alert(.presented(.performJumpPage)):
                guard let index = Int(state.jumpPageIndex),
                      let pageNumber = state.pageNumber,
                      index > 0, index <= pageNumber.maximum + 1 else {
                    return .run(operation: { _ in await hapticsClient.generateNotificationFeedback(.error) })
                }
                return .send(.fetchGalleries(pageNum: index - 1))

            case .alert:
                return .none

            case .presentJumpPageAlert:
                let maximumPage = (state.pageNumber?.maximum ?? 0) + 1
                state.alert = AppAlertState(
                    title: {
                        TextState(localized: .RLocalizable.jumpPage)
                    },
                    textField: .init(
                        placeholder: TextState(localized: .pageNumber),
                        keyboard: .numberPad
                    ),
                    actions: {
                        ButtonState(action: .performJumpPage) {
                            TextState(localized: .go)
                        }
                        ButtonState(role: .cancel) {
                            TextState(localized: .RLocalizable.cancel)
                        }
                    },
                    message: {
                        TextState(localized: .jumpPageDescription(max: maximumPage))
                    }
                )
                return .run(operation: { _ in await hapticsClient.generateFeedback(.light) })

            case .fetchGalleries(let pageNum):
                guard state.loadingState != .loading else { return .none }
                state.rawLoadingState[state.type] = .loading
                if state.pageNumber == nil {
                    state.rawPageNumber[state.type] = PageNumber()
                } else {
                    state.rawPageNumber[state.type]?.resetPages()
                }
                if state.contentFilter.autoPagedThisCycle {
                    state.contentFilter.autoPagedThisCycle = false
                }
                let host = state.setting.galleryHost
                return .run { [type = state.type] send in
                    let result = await Result.Swift::init { () async throws(AppError) in
                        try await galleryClient.fetchToplistsGalleries(host, type.categoryIndex, pageNum)
                    }
                    await send(.fetchGalleriesDone(type: type, result: result))
                }
                .cancellable(id: CancelID.fetchGalleries)

            case .fetchGalleriesDone(let type, let result):
                state.rawLoadingState[type] = .idle
                switch result {
                case .success(let (pageNumber, galleries)):
                    // The page's index is kept even when the page is empty, since the next page is fetched from it.
                    state.rawPageNumber[type] = pageNumber
                    state.rawGalleries[type] = galleries
                    if type == state.type, state.contentFilter.autoPagedThisCycle {
                        state.contentFilter.autoPagedThisCycle = false
                    }
                    guard !galleries.isEmpty else {
                        state.rawLoadingState[type] = .failed(.notFound)
                        return pageNumber.hasNextPage() ? .send(.fetchMoreGalleries) : .none
                    }
                    guard type == state.type, state.setting.hasActiveContentFilters else { return .none }
                    return .merge(
                        refreshClassificationEffect(state: &state),
                        autoPaginateIfNeeded(state: &state, cursorAdvanced: true)
                    )
                case .failure(let error):
                    state.rawLoadingState[type] = .failed(error)
                }
                return .none

            case .fetchMoreGalleries:
                let pageNumber = state.pageNumber ?? .init()
                guard pageNumber.hasNextPage(),
                      state.footerLoadingState != .loading
                else { return .none }
                state.rawFooterLoadingState[state.type] = .loading
                let pageNum = pageNumber.current + 1
                let host = state.setting.galleryHost
                return .run { [type = state.type] send in
                    let result = await Result.Swift::init { () async throws(AppError) in
                        try await galleryClient.fetchMoreToplistsGalleries(host, type.categoryIndex, pageNum)
                    }
                    await send(.fetchMoreGalleriesDone(type: type, result: result))
                }
                .cancellable(id: CancelID.fetchMoreGalleries)

            case .fetchMoreGalleriesDone(let type, let result):
                state.rawFooterLoadingState[type] = .idle
                switch result {
                case .success(let (pageNumber, galleries)):
                    let previous = state.rawPageNumber[type] ?? .init()
                    state.rawPageNumber[type] = pageNumber
                    let cursorAdvanced = pageNumber.advances(from: previous)
                    if state.rawGalleries[type, default: []].appendNew(galleries) > 0 {
                        state.rawLoadingState[type] = .idle
                        guard type == state.type, state.setting.hasActiveContentFilters else { return .none }
                        return .merge(
                            refreshClassificationEffect(state: &state),
                            autoPaginateIfNeeded(state: &state, cursorAdvanced: cursorAdvanced)
                        )
                    }
                    if type == state.type, state.setting.hasActiveContentFilters,
                       state.contentFilter.autoPagedThisCycle {
                        return .none
                    }
                    // A ranking shifts while it is read, so a page can hold only galleries already listed. Nothing new
                    // leaves the last gallery where it was, so no scroll will ask again: go on from here.
                    guard cursorAdvanced else { return .none }
                    if type == state.type, state.setting.hasActiveContentFilters {
                        state.contentFilter.autoPagedThisCycle = true
                    }
                    return .send(.fetchMoreGalleries)

                case .failure(let error):
                    state.rawFooterLoadingState[type] = .failed(error)
                }
                return .none

            case .contentFilter(let action):
                let outcome = ContentFilterListEffectHelper.reduce(
                    action,
                    context: ContentFilterContext(
                        rawGalleries: state.galleries ?? [],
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
                    return (state.pageNumber ?? .init()).hasNextPage()
                        ? .merge(outcome.effect, .send(.fetchMoreGalleries))
                        : outcome.effect
                case .checkAutoPagination:
                    return .merge(outcome.effect, autoPaginateIfNeeded(state: &state, cursorAdvanced: true))
                }
            }
        }
        .ifLet(\.$alert, action: \.alert)
        .signalsErrors(of: \.rawLoadingState, on: .toplists)
        .signalsErrors(of: \.rawFooterLoadingState, on: .toplists)
    }

    private func refreshClassificationEffect(state: inout State) -> Effect<Action> {
        ContentFilterListEffectHelper.refreshClassification(
            context: ContentFilterContext(
                rawGalleries: state.galleries ?? [],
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
              (state.pageNumber ?? .init()).hasNextPage(),
              !(state.galleries ?? []).isEmpty
        else { return .none }
        let evaluation = state.contentFilterEvaluation
        guard evaluation.visibleGalleries.isEmpty,
              evaluation.pendingFullColorCount == 0
        else { return .none }
        state.contentFilter.autoPagedThisCycle = true
        return .send(.fetchMoreGalleries)
    }
}
