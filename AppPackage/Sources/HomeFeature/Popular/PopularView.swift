import AppComponents
import AppModels
import AppTools
import ClassificationClient
import ComposableArchitecture
import DetailFeature
import FiltersFeature
import GalleryListComponents
import Resources
import SwiftUI
import TagTranslationFeature

struct PopularView: View {
    @Bindable private var store: StoreOf<PopularReducer>

    init(store: StoreOf<PopularReducer>) {
        self.store = store
    }

    var body: some View {
        GalleryList(
            displayMode: store.setting.galleryListPresentation[.popular],
            galleries: store.filteredGalleries,
            pageNumber: nil,
            loadingState: store.reading.isOpening ? .loading : store.loadingState,
            footerLoadingState: .idle,
            fetchAction: { store.send(.fetchGalleries) },
            navigateAction: { store.send(.delegate(.pushDetail($0))) },
            readAction: { store.send(.reading(.open($0))) },
            translateAction: {
                store.tagTranslator.lookup(word: $0, returnOriginal: !store.setting.translateTags)
            },
            contentFilter: GalleryContentFilterPresentation(
                listState: store.contentFilter,
                rawGalleries: store.titleMatchedGalleries,
                evaluation: store.contentFilterEvaluation,
                setting: store.setting,
                inFavorites: false,
                canContinuePagination: false
            ),
            contentFilterActions: GalleryContentFilterActions(
                toggleUnknown: { store.send(.contentFilter(.toggleUnknown)) },
                resumeScan: { store.send(.contentFilter(.resumeScan)) },
                disableFilters: { store.send(.contentFilter(.disableFilters)) }
            )
        )
        .galleryReading(store.scope(\.reading, action: \.reading))
        .sheet(
            item: $store.scope(\.$destination, action: \.destination).filters
        ) { store in
            FiltersView(store: store)
                .privacyMask()
        }
        .searchable(text: $store.keyword, placement: .navigationBarDrawer, prompt: .filter)
        .onChange(of: store.setting.contentFilterSignature) { _, _ in
            store.send(.contentFilter(.settingsChanged))
        }
        .onChange(of: store.setting.galleryHost) { _, _ in
            store.send(.contentFilter(.hostChanged))
        }
        .toolbar(content: toolbar)
        .navigationTitle(.popular)
    }

    private func toolbar() -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            GalleryContentFilterMenu(scope: .popular)
            GalleryLayoutPicker(scope: .popular)
            FiltersButton {
                store.send(.filtersButtonTapped)
            }
        }
    }
}

#Preview("Initial") {
    NavigationStack {
        PopularView(
            store: .init(
                initialState: {
                    var state = PopularReducer.State()
                    state.galleries = Gallery.previews(count: 10)
                    return state
                }(),
                reducer: PopularReducer.init
            )
        )
    }
}
