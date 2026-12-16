import AppModels
import ClassificationClient
import ComposableArchitecture
import CustomDump
import Foundation
import GalleryClient
import HapticsClient
@testable import HomeFeature
import NetworkingFeature
import Sharing
import Testing
import TestingSupport

@Suite(.isolatedAppStorage)
struct ContentFilterHomeTests {
    private static func makeGallery(
        gid: String,
        title: String = "Gallery",
        tags: [GalleryTag] = []
    ) -> Gallery {
        Gallery(
            gid: gid,
            token: "tok",
            title: title,
            rating: 4.5,
            tags: tags,
            category: .doujinshi,
            uploader: "u",
            pageCount: 20,
            postedDate: .distantPast,
            coverURL: nil,
            galleryURL: nil
        )
    }

    private static func maleTag(_ text: String) -> GalleryTag {
        GalleryTag(
            rawNamespace: "male",
            contents: [.init(rawNamespace: "male", text: text, isVotedUp: false, isVotedDown: false)]
        )
    }

    private static func mixedTag(_ text: String) -> GalleryTag {
        GalleryTag(
            rawNamespace: "mixed",
            contents: [.init(rawNamespace: "mixed", text: text, isVotedUp: false, isVotedDown: false)]
        )
    }

    @Test
    func homeClientArrangedCarouselFiltersBeforeSlicingTopLongestTitles() {
        let heteroLong = (1...6).map({ idx in
            Self.makeGallery(
                gid: "h\(idx)",
                title: String(repeating: "H", count: 50 + idx),
                tags: [Self.mixedTag("group")]
            )
        })
        let gayShort = (1...6).map({ idx in
            Self.makeGallery(
                gid: "g\(idx)",
                title: String(repeating: "G", count: 10 + idx),
                tags: [Self.maleTag("yaoi")]
            )
        })
        var generator = SeededGenerator(seed: 11)
        let setting = Setting(gayMode: .standard)

        let carousel = HomeClient.arrangedCarousel(
            heteroLong + gayShort,
            setting: setting,
            using: &generator
        )

        #expect(carousel.count == 6)
        #expect(Set(carousel.map(\.gid)) == Set(gayShort.map(\.gid)))
    }

    @MainActor
    @Test
    func homeReducerPreservesCarouselOrderOnAsyncClassificationUpdates() async {
        let initialGalleries = (1...4).map({ idx in
            Self.makeGallery(
                gid: "\(idx)",
                title: "Item \(idx)",
                tags: [Self.maleTag("males only")]
            )
        })
        var state = HomeReducer.State()
        state.$setting.withLock({
            $0.gayMode = .standard
            $0.fullColorOnly = true
        })
        state.popularGalleries = initialGalleries
        state.currentCardID = "1"
        state.contentFilter.scanGeneration = 1

        let store = TestStore(initialState: state, reducer: HomeReducer.init) {
            $0.classificationClient = .noop
        }
        store.exhaustivity = .off

        let record1 = GalleryClassificationRecord(
            gid: "1",
            versionDigest: FullColorSamplingPlan.versionDigest(for: initialGalleries[0]),
            verdict: .blockedGrayscale,
            updatedDate: .now
        )
        let record2 = GalleryClassificationRecord(
            gid: "2",
            versionDigest: FullColorSamplingPlan.versionDigest(for: initialGalleries[1]),
            verdict: .passedByPixels,
            updatedDate: .now
        )
        let record3 = GalleryClassificationRecord(
            gid: "3",
            versionDigest: FullColorSamplingPlan.versionDigest(for: initialGalleries[2]),
            verdict: .passedByPixels,
            updatedDate: .now
        )

        await store.send(.contentFilter(.fullColorScanDone(
            generation: 1,
            result: ClassificationBatchResult(records: ["1": record1, "2": record2, "3": record3])
        )))
        await store.finish()

        #expect(store.state.popularGalleries.map(\.gid) == ["1", "2", "3", "4"])
        #expect(store.state.displayedPopularGalleries.map(\.gid) == ["2", "3"])
    }

    @MainActor
    @Test
    func nonDestructiveFilteringRestoresAllGalleriesAndStopsAutoPaginationAfterOnePage() async {
        let filteredOut = Self.makeGallery(gid: "10", tags: [Self.mixedTag("group")])
        let filteredOutNext = Self.makeGallery(gid: "11", tags: [Self.mixedTag("group")])
        let filteredOutThird = Self.makeGallery(gid: "12", tags: [Self.mixedTag("group")])

        var state = FrontPageReducer.State()
        state.$setting.withLock({ $0.gayMode = .standard })
        state.loadingState = .loading

        let requestedCursors = LockIsolated<[String]>([])
        var client = GalleryClient.unimplemented
        client.fetchMoreFrontPageGalleries = { _, _, cursor in
            requestedCursors.withValue({ $0.append(cursor) })
            return GalleriesResult(
                pageNumber: PageNumber(nextCursor: "cursor-2"),
                galleries: cursor == "cursor-1" ? [filteredOutNext] : [filteredOutThird]
            )
        }

        let store = TestStore(initialState: state, reducer: FrontPageReducer.init) {
            $0.galleryClient = client
            $0.hapticsClient = .noop
            $0.classificationClient = .noop
        }

        await store.send(.fetchGalleriesDone(.success(GalleriesResult(
            pageNumber: PageNumber(nextCursor: "cursor-1"),
            galleries: [filteredOut]
        )))) {
            $0.loadingState = .idle
            $0.pageNumber = PageNumber(nextCursor: "cursor-1")
            $0.galleries = [filteredOut]
            $0.contentFilter.autoPagedThisCycle = true
        }
        await store.receive(\.fetchMoreGalleries) {
            $0.footerLoadingState = .loading
        }
        await store.receive(\.fetchMoreGalleriesDone) {
            $0.footerLoadingState = .idle
            $0.pageNumber = PageNumber(nextCursor: "cursor-2")
            $0.galleries = [filteredOut, filteredOutNext]
        }
        await store.finish()

        #expect(requestedCursors.value == ["cursor-1"])
        #expect(store.state.filteredGalleries.isEmpty)

        await store.send(.contentFilter(.disableFilters)) {
            $0.$setting.withLock({
                $0.gayMode = .off
                $0.fullColorOnly = false
            })
        }
        await store.finish()

        expectNoDifference(store.state.filteredGalleries.map(\.gid), ["10", "11"])
    }

    @MainActor
    @Test
    func popularReducerNeverAutoPaginatesAndToplistsSwitchCancelsScan() async {
        let excluded = Self.makeGallery(gid: "20", tags: [Self.mixedTag("group")])
        var popState = PopularReducer.State()
        popState.$setting.withLock({ $0.gayMode = .standard })
        popState.loadingState = .loading
        let popStore = TestStore(initialState: popState, reducer: PopularReducer.init) {
            $0.classificationClient = .noop
        }

        await popStore.send(.fetchGalleriesDone(.success([excluded]))) {
            $0.loadingState = .idle
            $0.galleries = [excluded]
        }
        await popStore.finish()

        let topItem = Self.makeGallery(gid: "30", tags: [Self.maleTag("yaoi")])
        var topState = ToplistsReducer.State()
        topState.$setting.withLock({
            $0.gayMode = .standard
            $0.fullColorOnly = true
        })
        topState.type = .allTime
        topState.rawGalleries[.allTime] = [topItem]
        topState.rawGalleries[.yesterday] = [Self.makeGallery(gid: "31", tags: [Self.maleTag("yaoi")])]
        topState.contentFilter.scanGeneration = 1

        var classification = ClassificationClient.noop
        classification.cachedRecords = { _, _ in [:] }
        let clock = TestClock()

        let topStore = TestStore(initialState: topState, reducer: ToplistsReducer.init) {
            $0.classificationClient = classification
            $0.continuousClock = clock
            $0.galleryClient = .noop
        }
        topStore.exhaustivity = .off

        await topStore.send(.contentFilter(.settingsChanged))
        await topStore.send(.setToplistsType(.yesterday))
        await clock.advance(by: .milliseconds(500))
        await topStore.finish()

        #expect(topStore.state.contentFilter.scanGeneration >= 3)
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
