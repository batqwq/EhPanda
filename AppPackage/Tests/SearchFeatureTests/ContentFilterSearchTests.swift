import AnalyticsClient
import AppModels
import ClassificationClient
import ComposableArchitecture
import Foundation
import GalleryClient
import HapticsClient
import NetworkingFeature
@testable import SearchFeature
import Sharing
import Testing
import TestingSupport

@Suite(.isolatedAppStorage)
struct ContentFilterSearchTests {
    private static func makeGallery(gid: String, tags: [GalleryTag]) -> Gallery {
        Gallery(
            gid: gid,
            token: "tok",
            title: "Gallery \(gid)",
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

    private static func tag(_ namespace: String, _ text: String) -> GalleryTag {
        GalleryTag(
            rawNamespace: namespace,
            contents: [.init(rawNamespace: namespace, text: text, isVotedUp: false, isVotedDown: false)]
        )
    }

    @MainActor
    @Test
    func strictSearchAcceleratesQueryEnforcesSpacingAndLocallyReVerifiesResults() async {
        let fetchedKeywords = LockIsolated<[String]>([])
        let yaoiFalsePositive = Self.makeGallery(gid: "1", tags: [Self.tag("male", "yaoi")])
        let malesOnlyMatch = Self.makeGallery(gid: "2", tags: [Self.tag("male", "males only")])

        var client = GalleryClient.unimplemented
        client.fetchSearchGalleries = { _, keyword, _ in
            fetchedKeywords.withValue({ $0.append(keyword) })
            return GalleriesResult(
                pageNumber: PageNumber(nextCursor: "next-1"),
                galleries: [yaoiFalsePositive, malesOnlyMatch]
            )
        }
        client.fetchMoreSearchGalleries = { _, keyword, _, _ in
            fetchedKeywords.withValue({ $0.append(keyword) })
            return GalleriesResult(pageNumber: PageNumber(), galleries: [])
        }

        let clock = TestClock()
        let currentNow = LockIsolated(Date(timeIntervalSince1970: 1_000_000))
        var state = SearchReducer.State(keyword: "cat")
        state.$setting.withLock({ $0.gayMode = .strict })

        let store = TestStore(initialState: state, reducer: SearchReducer.init) {
            $0.analyticsClient = .noop
            $0.galleryClient = client
            $0.hapticsClient = .noop
            $0.classificationClient = .noop
            $0.continuousClock = clock
            $0.date = DateGenerator({ currentNow.value })
        }
        store.exhaustivity = .off

        await store.send(.fetchGalleries("cat"))
        await store.finish()
        await store.skipReceivedActions(strict: false)

        #expect(fetchedKeywords.value == [#"cat m:"males only$""#])
        // Local strict re-verification folds yaoi-only and keeps males-only.
        #expect(store.state.displayedGalleries.map(\.gid) == ["2"])
        #expect(store.state.contentFilterEvaluation.unknownGalleries.map(\.gid) == ["1"])

        // Second search within 3s must wait out the remaining interval before firing network request.
        currentNow.withValue({ $0 = $0.addingTimeInterval(1.0) })
        await store.send(.fetchMoreGalleries)
        await clock.advance(by: .milliseconds(1500))
        #expect(fetchedKeywords.value.count == 1)
        await clock.advance(by: .milliseconds(600))
        await store.finish()
        #expect(fetchedKeywords.value.count == 2)
    }
}
