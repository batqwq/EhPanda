import AppModels
import ClassificationClient
import ComposableArchitecture
import CustomDump
@testable import FavoritesFeature
import Foundation
import Sharing
import Testing
import TestingSupport

@Suite(.isolatedAppStorage)
struct ContentFilterFavoritesTests {
    private static func makeGallery(gid: String, tags: [GalleryTag]) -> Gallery {
        Gallery(
            gid: gid,
            token: "tok",
            title: "Favorite \(gid)",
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
    func favoritesExemptByDefaultAndFiltersOnlyWhenOptedIn() async {
        let hetero = Self.makeGallery(gid: "1", tags: [Self.tag("mixed", "group")])
        let gay = Self.makeGallery(gid: "2", tags: [Self.tag("male", "yaoi")])

        var state = FavoritesReducer.State()
        state.$setting.withLock({
            $0.gayMode = .standard
            $0.applyContentFiltersToFavorites = false
        })
        state.rawGalleries[-1] = [hetero, gay]

        let store = TestStore(initialState: state, reducer: FavoritesReducer.init) {
            $0.classificationClient = .noop
        }

        expectNoDifference(store.state.galleries?.map(\.gid), ["1", "2"])

        store.state.$setting.withLock({ $0.applyContentFiltersToFavorites = true })
        await store.send(.contentFilter(.settingsChanged)) {
            $0.contentFilter.scanGeneration = 1
        }
        await store.finish()

        expectNoDifference(store.state.galleries?.map(\.gid), ["2"])
    }
}
