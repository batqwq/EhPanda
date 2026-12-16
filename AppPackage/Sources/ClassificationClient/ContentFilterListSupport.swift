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

public enum ContentFilterListEffectHelper {
    public static func refreshClassification<Action, ID: Hashable & Sendable>(
        rawGalleries: [Gallery],
        state: inout ContentFilterListState,
        setting: Setting,
        inFavorites: Bool,
        bypassDwell: Bool = false,
        bypassBudget: Bool = false,
        cancelID: ID,
        classificationClient: ClassificationClient,
        clock: any Clock<Duration>,
        embed: @escaping @Sendable (ContentFilterAction) -> Action
    ) -> Effect<Action> {
        state.scanGeneration += 1
        let generation = state.scanGeneration
        state.fullColorScanStatus = .idle

        guard setting.contentFiltersActive(inFavorites: inFavorites),
              setting.fullColorOnly,
              !rawGalleries.isEmpty
        else {
            return .cancel(id: cancelID)
        }

        let host = setting.galleryHost
        let gids = rawGalleries.map(\.gid)
        let loadCacheEffect: Effect<Action> = .run { send in
            let cached = await classificationClient.cachedRecords(host, gids)
            await send(embed(.loadCachedRecordsDone(cached)))
        }

        let candidates = ContentFilterEngine.fullColorScanCandidates(
            from: rawGalleries,
            setting: setting,
            inFavorites: inFavorites,
            cachedDetailTags: state.cachedDetailTags,
            classificationRecords: state.classificationRecords
        )
        guard !candidates.isEmpty else {
            return .merge(.cancel(id: cancelID), loadCacheEffect)
        }

        let detailTags = state.cachedDetailTags
        let wifiOnly = setting.fullColorAutoScanOnWiFiOnly
        let scanEffect: Effect<Action> = .run { send in
            if !bypassDwell {
                try await clock.sleep(for: .milliseconds(400))
            }
            await send(embed(.fullColorScanBegan(generation: generation, candidateCount: candidates.count)))
            let result = await classificationClient.classifyFullColor(
                candidates,
                detailTags,
                host,
                wifiOnly,
                bypassBudget
            )
            await send(embed(.fullColorScanDone(generation: generation, result: result)))
        }
        .cancellable(id: cancelID, cancelInFlight: true)

        return .merge(loadCacheEffect, scanEffect)
    }

    public static func reduce<Action, ID: Hashable & Sendable>(
        _ action: ContentFilterAction,
        rawGalleries: [Gallery],
        state: inout ContentFilterListState,
        setting: Setting,
        inFavorites: Bool,
        cancelID: ID,
        classificationClient: ClassificationClient,
        clock: any Clock<Duration>,
        onDisableFilters: () -> Void,
        onContinueSearch: () -> Effect<Action>,
        onAutoPaginateIfNeeded: () -> Effect<Action>,
        embed: @escaping @Sendable (ContentFilterAction) -> Action
    ) -> Effect<Action> {
        switch action {
        case .toggleUnknown:
            state.showsUnknownGalleries.toggle()
            return .none

        case .continueSearch:
            return onContinueSearch()

        case .resumeScan:
            return refreshClassification(
                rawGalleries: rawGalleries,
                state: &state,
                setting: setting,
                inFavorites: inFavorites,
                bypassDwell: true,
                bypassBudget: true,
                cancelID: cancelID,
                classificationClient: classificationClient,
                clock: clock,
                embed: embed
            )

        case .disableFilters:
            state.scanGeneration += 1
            state.fullColorScanStatus = .idle
            state.showsUnknownGalleries = false
            onDisableFilters()
            return .cancel(id: cancelID)

        case .settingsChanged:
            state.autoPagedThisCycle = false
            if !setting.contentFiltersActive(inFavorites: inFavorites) {
                state.showsUnknownGalleries = false
            }
            return refreshClassification(
                rawGalleries: rawGalleries,
                state: &state,
                setting: setting,
                inFavorites: inFavorites,
                cancelID: cancelID,
                classificationClient: classificationClient,
                clock: clock,
                embed: embed
            )

        case .hostChanged:
            state.classificationRecords.removeAll()
            state.autoPagedThisCycle = false
            return refreshClassification(
                rawGalleries: rawGalleries,
                state: &state,
                setting: setting,
                inFavorites: inFavorites,
                cancelID: cancelID,
                classificationClient: classificationClient,
                clock: clock,
                embed: embed
            )

        case let .cacheDetailTags(gid, tags):
            guard !tags.isEmpty, state.cachedDetailTags[gid] != tags else { return .none }
            state.cachedDetailTags[gid] = tags
            return refreshClassification(
                rawGalleries: rawGalleries,
                state: &state,
                setting: setting,
                inFavorites: inFavorites,
                cancelID: cancelID,
                classificationClient: classificationClient,
                clock: clock,
                embed: embed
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
            return onAutoPaginateIfNeeded()
        }
    }

    public static func waitForAcceleratedSearchSpacingIfNeeded(
        wasAccelerated: Bool,
        lastRequestDate: Date?,
        now: Date,
        clock: any Clock<Duration>
    ) async -> Bool {
        guard wasAccelerated, let lastRequestDate else { return true }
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
