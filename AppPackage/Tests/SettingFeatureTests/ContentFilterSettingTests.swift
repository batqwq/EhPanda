import AnalyticsClient
import AppModels
import ClassificationClient
import ComposableArchitecture
import CookieClient
import Foundation
import LibraryClient
@testable import SettingFeature
import Sharing
import Testing
import TestingSupport

@Suite(.isolatedAppStorage)
struct ContentFilterSettingTests {
    @MainActor
    @Test
    func logoutClearsClassificationDiskCache() async throws {
        let clearedCount = LockIsolated(0)
        var classification = ClassificationClient.noop
        classification.clearCache = {
            clearedCount.withValue({ $0 += 1 })
        }

        var state = SettingReducer.State()
        state.path.append(.account(.init()))
        let accountID = try #require(state.path.ids.first)

        let store = TestStore(initialState: state, reducer: SettingReducer.init) {
            $0.analyticsClient = .noop
            $0.classificationClient = classification
            $0.cookieClient = .noop
            $0.libraryClient = .noop
        }
        store.exhaustivity = .off

        await store.send(.path(.element(id: accountID, action: .account(.onLogoutConfirmButtonTapped))))
        await store.finish()

        #expect(clearedCount.value == 1)
    }
}
