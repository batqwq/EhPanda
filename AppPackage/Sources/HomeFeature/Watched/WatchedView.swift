import AppComponents
import AppModels
import AppTools
import ClassificationClient
import ComposableArchitecture
import CookieClient
import DateSeekFeature
import DetailFeature
import FiltersFeature
import GalleryListComponents
import QuickSearchFeature
import Resources
import SwiftUI
import TagTranslationFeature

struct WatchedView: View {
    @SharedReader(.didLogin) private var didLogin: Bool
    @Bindable private var store: StoreOf<WatchedReducer>

    init(store: StoreOf<WatchedReducer>) {
        self.store = store
    }

    var body: some View {
        content
        .animation(.default, value: didLogin)
        .sheet(
            item: $store.scope(\.$destination, action: \.destination).quickSearch
        ) { store in
            QuickSearchView(store: store) { keyword in
                self.store.send(.destination(.dismiss))
                self.store.send(.fetchGalleries(keyword))
            }
            .privacyMask()
        }
        .sheet(
            item: $store.scope(\.$destination, action: \.destination).filters
        ) { store in
            FiltersView(store: store)
                .privacyMask()
        }
        .sheet(
            item: $store.scope(\.$destination, action: \.destination).dateSeek
        ) { store in
            @Bindable var store = store
            DateSeekPickerView(
                selectedDate: $store.date,
                navigation: store.navigation,
                seekAction: { store.send(.performSeek($0)) }
            )
            .privacyMask()
        }
        .searchable(text: $store.keyword, placement: .navigationBarDrawer)
        .searchSuggestions {
            TagSuggestionView(
                keyword: $store.keyword, translations: store.tagTranslator.translations,
                showsImages: store.setting.showImagesInTags, isEnabled: store.setting.showTagsSearchSuggestion
            )
        }
        .onSubmit(of: .search) {
            store.send(.fetchGalleries())
        }
        .onChange(of: store.setting.contentFilterSignature) { _, _ in
            store.send(.contentFilter(.settingsChanged))
        }
        .onChange(of: store.setting.galleryHost) { _, _ in
            store.send(.contentFilter(.hostChanged))
        }
        .toolbar(content: toolbar)
        .navigationTitle(.watched)
    }

    @ContentBuilder private var content: some View {
        if didLogin {
            GalleryList(
                displayMode: store.setting.galleryListPresentation[.watched],
                galleries: store.displayedGalleries,
                pageNumber: store.pageNumber,
                loadingState: store.reading.isOpening ? .loading : store.loadingState,
                footerLoadingState: store.footerLoadingState,
                fetchAction: { store.send(.fetchGalleries()) },
                fetchMoreAction: { store.send(.fetchMoreGalleries) },
                navigateAction: { store.send(.delegate(.pushDetail($0))) },
                readAction: { store.send(.reading(.open($0))) },
                translateAction: {
                    store.tagTranslator.lookup(word: $0, returnOriginal: !store.setting.translateTags)
                },
                downloadBadges: store.downloadBadges,
                contentFilter: GalleryContentFilterPresentation(
                    listState: store.contentFilter,
                    rawGalleries: store.galleries,
                    evaluation: store.contentFilterEvaluation,
                    setting: store.setting,
                    inFavorites: false,
                    canContinuePagination: store.pageNumber.hasNextPage()
                ),
                contentFilterActions: GalleryContentFilterActions(
                    toggleUnknown: { store.send(.contentFilter(.toggleUnknown)) },
                    continueSearch: { store.send(.contentFilter(.continueSearch)) },
                    resumeScan: { store.send(.contentFilter(.resumeScan)) },
                    disableFilters: { store.send(.contentFilter(.disableFilters)) }
                )
            )
            .galleryReading(store.scope(\.reading, action: \.reading))
            .transition(.opacity)
        } else {
            NotLoginView(action: { store.send(.onNotLoginViewButtonTapped) })
                .transition(.opacity)
                .scrollEdgeEffectStyle(.soft, for: .top)
        }
    }

    @ContentBuilder private func toolbar() -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            GalleryContentFilterMenu(scope: .watched)
        }
        ToolbarItem(placement: .topBarTrailing) {
            GalleryLayoutPicker(scope: .watched)
        }
        ToolbarItem(placement: .topBarTrailing) {
            FiltersButton {
                store.send(.filtersButtonTapped)
            }
        }
        ToolbarOverflowMenu {
            DateSeekButton(navigation: store.dateSeekNavigation) { navigation in
                store.send(.dateSeekButtonTapped(navigation))
            }
            QuickSearchButton {
                store.send(.quickSearchButtonTapped)
            }
        }
    }
}

#Preview("Initial") {
    withDependencies {
        $0.cookieClient = .previewLoggedIn
    } operation: {
        NavigationStack {
            WatchedView(
                store: .init(
                    initialState: {
                        var state = WatchedReducer.State()
                        state.galleries = Gallery.previews(count: 10)
                        return state
                    }(),
                    reducer: WatchedReducer.init
                )
            )
        }
    }
}
