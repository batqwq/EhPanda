public import AppModels
public import ComposableArchitecture
public import Foundation

@CasePathable
public enum ContentFilterAction: Equatable, Sendable {
    case toggleUnknown
    case continueSearch
    case resumeScan
    case disableFilters
    case settingsChanged
    case hostChanged
    case cacheDetailTags(gid: String, tags: [GalleryTag])
    case setMinimalDisplayMode(Bool)
    case loadCachedRecordsDone([String: GalleryClassificationRecord])
    case fullColorScanBegan(generation: Int, candidateCount: Int)
    case fullColorScanDone(generation: Int, result: ClassificationBatchResult)
}

public struct ContentFilterContext: Sendable {
    public let rawGalleries: [Gallery]
    public let setting: Setting
    public let inFavorites: Bool

    public init(rawGalleries: [Gallery], setting: Setting, inFavorites: Bool) {
        self.rawGalleries = rawGalleries
        self.setting = setting
        self.inFavorites = inFavorites
    }
}

public struct ContentFilterRuntime<Action, CancelID: Hashable & Sendable>: Sendable {
    public let cancelID: CancelID
    public let classificationClient: ClassificationClient
    public let clock: any Clock<Duration>
    public let embed: @Sendable (ContentFilterAction) -> Action

    public init(
        cancelID: CancelID,
        classificationClient: ClassificationClient,
        clock: any Clock<Duration>,
        embed: @escaping @Sendable (ContentFilterAction) -> Action
    ) {
        self.cancelID = cancelID
        self.classificationClient = classificationClient
        self.clock = clock
        self.embed = embed
    }
}

public struct ContentFilterCallbacks<Action> {
    public let onDisableFilters: () -> Void
    public let onContinueSearch: () -> Effect<Action>
    public let onAutoPaginateIfNeeded: () -> Effect<Action>

    public init(
        onDisableFilters: @escaping () -> Void,
        onContinueSearch: @escaping () -> Effect<Action>,
        onAutoPaginateIfNeeded: @escaping () -> Effect<Action>
    ) {
        self.onDisableFilters = onDisableFilters
        self.onContinueSearch = onContinueSearch
        self.onAutoPaginateIfNeeded = onAutoPaginateIfNeeded
    }
}

public enum ContentFilterScanMode: Equatable, Sendable {
    case automatic
    case manualResume
}

public enum ContentFilterListEffectHelper {
    public static func refreshClassification<Action, ID: Hashable & Sendable>(
        context: ContentFilterContext,
        state: inout ContentFilterListState,
        runtime: ContentFilterRuntime<Action, ID>,
        scanMode: ContentFilterScanMode = .automatic
    ) -> Effect<Action> {
        let shouldScan = context.setting.contentFiltersActive(inFavorites: context.inFavorites)
            && context.setting.fullColorOnly
            && !context.rawGalleries.isEmpty
        guard shouldScan else {
            if state.scanGeneration > 0 || state.fullColorScanStatus != .idle {
                state.scanGeneration += 1
                state.fullColorScanStatus = .idle
                return .cancel(id: runtime.cancelID)
            }
            return .none
        }

        state.scanGeneration += 1
        let generation = state.scanGeneration
        state.fullColorScanStatus = .idle

        let host = context.setting.galleryHost
        let gids = context.rawGalleries.map(\.gid)
        let loadCacheEffect: Effect<Action> = .run { send in
            let cached = await runtime.classificationClient.cachedRecords(host, gids)
            await send(runtime.embed(.loadCachedRecordsDone(cached)))
        }

        let candidates = ContentFilterEngine.fullColorScanCandidates(
            from: context.rawGalleries,
            setting: context.setting,
            inFavorites: context.inFavorites,
            cachedDetailTags: state.cachedDetailTags,
            classificationRecords: state.classificationRecords
        )
        guard !candidates.isEmpty else {
            return .merge(.cancel(id: runtime.cancelID), loadCacheEffect)
        }

        let detailTags = state.cachedDetailTags
        let wifiOnly = context.setting.fullColorAutoScanOnWiFiOnly
        let bypassDwell = scanMode == .manualResume
        let bypassBudget = scanMode == .manualResume
        let scanEffect: Effect<Action> = .run { send in
            if !bypassDwell {
                try await runtime.clock.sleep(for: .milliseconds(400))
            }
            await send(runtime.embed(.fullColorScanBegan(generation: generation, candidateCount: candidates.count)))
            let result = await runtime.classificationClient.classifyFullColor(
                candidates,
                detailTags,
                host,
                wifiOnly,
                bypassBudget
            )
            await send(runtime.embed(.fullColorScanDone(generation: generation, result: result)))
        }
        .cancellable(id: runtime.cancelID, cancelInFlight: true)

        return .merge(loadCacheEffect, scanEffect)
    }

    public static func reduce<Action, ID: Hashable & Sendable>(
        _ action: ContentFilterAction,
        context: ContentFilterContext,
        state: inout ContentFilterListState,
        runtime: ContentFilterRuntime<Action, ID>,
        callbacks: ContentFilterCallbacks<Action>
    ) -> Effect<Action> {
        switch action {
        case .toggleUnknown:
            state.showsUnknownGalleries.toggle()
            return .none

        case .continueSearch:
            return callbacks.onContinueSearch()

        case .resumeScan:
            return refreshClassification(
                context: context,
                state: &state,
                runtime: runtime,
                scanMode: .manualResume
            )

        case .disableFilters:
            if state.scanGeneration > 0 || state.fullColorScanStatus != .idle {
                state.scanGeneration += 1
                state.fullColorScanStatus = .idle
            }
            state.showsUnknownGalleries = false
            callbacks.onDisableFilters()
            return .cancel(id: runtime.cancelID)

        case .settingsChanged:
            state.autoPagedThisCycle = false
            if !context.setting.contentFiltersActive(inFavorites: context.inFavorites) {
                state.showsUnknownGalleries = false
            }
            return refreshClassification(
                context: context,
                state: &state,
                runtime: runtime
            )

        case .hostChanged:
            state.classificationRecords.removeAll()
            state.autoPagedThisCycle = false
            return refreshClassification(
                context: context,
                state: &state,
                runtime: runtime
            )

        case let .cacheDetailTags(gid, tags):
            guard !tags.isEmpty, state.cachedDetailTags[gid] != tags else { return .none }
            state.cachedDetailTags[gid] = tags
            return refreshClassification(
                context: context,
                state: &state,
                runtime: runtime
            )

        case .setMinimalDisplayMode(let isMinimal):
            state.isMinimalDisplayMode = isMinimal
            return .none

        case .loadCachedRecordsDone(let records):
            guard !records.isEmpty else { return .none }
            state.classificationRecords.merge(records, uniquingKeysWith: { _, latest in latest })
            return .none

        case let .fullColorScanBegan(generation, candidateCount):
            guard generation == state.scanGeneration else { return .none }
            state.fullColorScanStatus = .scanning(remainingCount: candidateCount)
            return .none

        case let .fullColorScanDone(generation, result):
            guard generation == state.scanGeneration else { return .none }
            state.classificationRecords.merge(result.records, uniquingKeysWith: { _, latest in latest })
            state.fullColorScanStatus = result.scanStatus
            return callbacks.onAutoPaginateIfNeeded()
        }
    }

    public static func waitForAcceleratedSearchSpacingIfNeeded(
        wasAccelerated: Bool,
        lastRequestDate: Date?,
        now: Date?,
        clock: any Clock<Duration>
    ) async -> Bool {
        guard wasAccelerated, let lastRequestDate, let now else { return true }
        let elapsed = now.timeIntervalSince(lastRequestDate)
        let remaining = SearchQueryAccelerator.minimumSearchSpacingSeconds - elapsed
        guard remaining > 0 else { return true }
        do {
            try await clock.sleep(for: .milliseconds(Int(ceil(remaining * 1000))))
            return !Task.isCancelled
        } catch {
            return false
        }
    }
}
