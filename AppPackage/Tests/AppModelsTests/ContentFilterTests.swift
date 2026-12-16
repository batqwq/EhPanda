@testable import AppModels
import Foundation
import Testing

struct ContentFilterTests {
    private static func makeTag(namespace: String, texts: [String]) -> GalleryTag {
        GalleryTag(
            rawNamespace: namespace,
            contents: texts.map({
                GalleryTag.Content(
                    rawNamespace: namespace,
                    text: $0,
                    isVotedUp: false,
                    isVotedDown: false
                )
            })
        )
    }

    private static func makeGallery(
        gid: String = "100",
        token: String = "abc",
        pageCount: Int = 24,
        tags: [GalleryTag] = []
    ) -> Gallery {
        Gallery(
            gid: gid,
            token: token,
            title: "Gallery \(gid)",
            rating: 4.5,
            tags: tags,
            category: .doujinshi,
            uploader: "uploader",
            pageCount: pageCount,
            postedDate: .distantPast,
            coverURL: nil,
            galleryURL: nil
        )
    }

    // MARK: Setting Decoding & Migration

    @Test
    func legacyV2PayloadDecodesContentFilterDefaultsCleanly() throws {
        var payload = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(Setting())) as? [String: Any]
        )
        payload.removeValue(forKey: "gayMode")
        payload.removeValue(forKey: "fullColorOnly")
        payload.removeValue(forKey: "fullColorAutoScanOnWiFiOnly")
        payload.removeValue(forKey: "applyContentFiltersToFavorites")
        let data = try JSONSerialization.data(withJSONObject: payload)

        let decoded = try JSONDecoder().decode(Setting.self, from: data)

        #expect(decoded.gayMode == .off)
        #expect(decoded.fullColorOnly == false)
        #expect(decoded.fullColorAutoScanOnWiFiOnly == true)
        #expect(decoded.applyContentFiltersToFavorites == false)
    }

    @Test
    func settingRoundTripsContentFilterPreferences() throws {
        let original = Setting(
            gayMode: .strict,
            fullColorOnly: true,
            fullColorAutoScanOnWiFiOnly: false,
            applyContentFiltersToFavorites: true
        )
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(Setting.self, from: encoded)

        #expect(decoded.gayMode == .strict)
        #expect(decoded.fullColorOnly == true)
        #expect(decoded.fullColorAutoScanOnWiFiOnly == false)
        #expect(decoded.applyContentFiltersToFavorites == true)
    }

    @Test
    func quickToggleTurnsOnStandardModeFromOff() {
        var setting = Setting()
        #expect(setting.gayMode == .off)

        setting.toggleGayModeFromQuickControl()
        #expect(setting.gayMode == .standard)

        setting.toggleGayModeFromQuickControl()
        #expect(setting.gayMode == .off)
    }

    // MARK: Gay Mode Classifier

    @Test
    func standardModeAcceptsYaoiBaraAndMalesOnly() {
        let yaoi = [Self.makeTag(namespace: "male", texts: ["yaoi"])]
        let bara = [Self.makeTag(namespace: "male", texts: ["bara"])]
        let malesOnly = [Self.makeTag(namespace: "male", texts: ["males_only"])]

        #expect(GayModeClassifier.classify(tags: yaoi, mode: .standard) == .passed)
        #expect(GayModeClassifier.classify(tags: bara, mode: .standard) == .passed)
        #expect(GayModeClassifier.classify(tags: malesOnly, mode: .standard) == .passed)
    }

    @Test
    func strictModeRequiresMalesOnly() {
        let yaoi = [Self.makeTag(namespace: "male", texts: ["yaoi"])]
        let malesOnly = [Self.makeTag(namespace: "male", texts: ["males only"])]

        #expect(GayModeClassifier.classify(tags: yaoi, mode: .strict) == .unknown(.insufficientEvidence))
        #expect(GayModeClassifier.classify(tags: malesOnly, mode: .strict) == .passed)
    }

    @Test
    func excludesExplicitMixedAndHeteroTagsInBothModes() {
        let hetero = [
            Self.makeTag(namespace: "male", texts: ["anal"]),
            Self.makeTag(namespace: "mixed", texts: ["group"])
        ]
        let bisexual = [Self.makeTag(namespace: "female", texts: ["bisexual"])]

        #expect(GayModeClassifier.classify(tags: hetero, mode: .standard) == .excluded)
        #expect(GayModeClassifier.classify(tags: hetero, mode: .strict) == .excluded)
        #expect(GayModeClassifier.classify(tags: bisexual, mode: .standard) == .excluded)
        #expect(GayModeClassifier.classify(tags: bisexual, mode: .strict) == .excluded)
    }

    @Test
    func conflictingPositiveAndExcludedTagsFoldAsUnknownConflict() {
        let conflict = [
            Self.makeTag(namespace: "male", texts: ["males only"]),
            Self.makeTag(namespace: "mixed", texts: ["group"])
        ]

        #expect(GayModeClassifier.classify(tags: conflict, mode: .standard) == .unknown(.conflictingEvidence))
        #expect(GayModeClassifier.classify(tags: conflict, mode: .strict) == .unknown(.conflictingEvidence))
    }

    @Test
    func arbitraryFemaleOrMissingTagsFoldRatherThanAutoExclude() {
        let missing: [GalleryTag] = []
        let crossdressOnly = [Self.makeTag(namespace: "male", texts: ["tomgirl", "crossdressing"])]
        let neutralFemale = [Self.makeTag(namespace: "female", texts: ["stockings"])]

        #expect(GayModeClassifier.classify(tags: missing, mode: .standard) == .unknown(.missingTags))
        #expect(GayModeClassifier.classify(tags: crossdressOnly, mode: .standard) == .unknown(.insufficientEvidence))
        #expect(GayModeClassifier.classify(tags: neutralFemale, mode: .standard) == .unknown(.insufficientEvidence))
    }

    // MARK: Search Query Acceleration

    @Test
    func queryAcceleratorOnlyRewritesVerifiedStrictQueriesWithinLimits() {
        let standard = SearchQueryAccelerator.accelerate(
            keyword: "cat",
            gayMode: .standard,
            surface: .search,
            isVerifiedList: true
        )
        #expect(standard.wasAccelerated == false)
        #expect(standard.effectiveKeyword == "cat")

        let strictSearch = SearchQueryAccelerator.accelerate(
            keyword: "language:japanese",
            gayMode: .strict,
            surface: .search,
            isVerifiedList: true
        )
        #expect(strictSearch.wasAccelerated == true)
        #expect(strictSearch.effectiveKeyword == #"language:japanese m:"males only$""#)

        let unverifiedFrontPage = SearchQueryAccelerator.accelerate(
            keyword: "",
            gayMode: .strict,
            surface: .frontPage,
            isVerifiedList: false
        )
        #expect(unverifiedFrontPage.wasAccelerated == false)
        #expect(unverifiedFrontPage.effectiveKeyword == "")

        let booleanOR = SearchQueryAccelerator.accelerate(
            keyword: "cat OR dog",
            gayMode: .strict,
            surface: .search,
            isVerifiedList: true
        )
        #expect(booleanOR.wasAccelerated == false)

        let conflictFemale = SearchQueryAccelerator.accelerate(
            keyword: "female:ponytail",
            gayMode: .strict,
            surface: .search,
            isVerifiedList: true
        )
        #expect(conflictFemale.wasAccelerated == false)

        let fiveIncludes = SearchQueryAccelerator.accelerate(
            keyword: "t1 t2 t3 t4 t5",
            gayMode: .strict,
            surface: .search,
            isVerifiedList: true
        )
        #expect(fiveIncludes.wasAccelerated == false)

        let tooLong = SearchQueryAccelerator.accelerate(
            keyword: String(repeating: "a", count: 190),
            gayMode: .strict,
            surface: .search,
            isVerifiedList: true
        )
        #expect(tooLong.wasAccelerated == false)
    }

    // MARK: Full-Color Tag & Sampling Plan

    @Test
    func fullColorTagClassifierTreatsOnlyOtherFullColorAsStrongPass() {
        let strong = [Self.makeTag(namespace: "other", texts: ["full_color"])]
        let weakTemp = [Self.makeTag(namespace: "temp", texts: ["full color"])]
        let weakUnnamespaced = [
            GalleryTag(
                rawNamespace: "",
                contents: [
                    GalleryTag.Content(rawNamespace: "", text: "full color", isVotedUp: false, isVotedDown: false)
                ]
            )
        ]

        #expect(FullColorTagClassifier.evaluate(tags: strong) == .strongPass)
        #expect(FullColorTagClassifier.evaluate(tags: weakTemp) == .weakClue)
        #expect(FullColorTagClassifier.evaluate(tags: weakUnnamespaced) == .weakClue)
    }

    @Test
    func samplingPlanAlwaysSkipsCoverAndInsideCover() {
        let fivePages = FullColorSamplingPlan.selectInnerPageIndices(pageCount: 5)
        let twentyPages = FullColorSamplingPlan.selectInnerPageIndices(pageCount: 20)

        #expect(fivePages.count == 3)
        #expect(fivePages.allSatisfy({ $0 >= 3 && $0 <= 5 }))
        #expect(!fivePages.contains(1))
        #expect(!fivePages.contains(2))

        #expect(twentyPages.count == 3)
        #expect(twentyPages.allSatisfy({ $0 >= 3 && $0 <= 20 }))
        #expect(FullColorSamplingPlan.selectInnerPageIndices(pageCount: 4).isEmpty)
    }

    @Test
    func aggregationHonorsMajorityColorAndBlocksClearMonochrome() {
        let fourGrayOneColor: [FullColorSampleMetrics] = [
            .init(pageIndex: 4, verdict: .grayscale, meanChroma: 2, coloredRatio: 0.01, activeGridCells: 0),
            .init(pageIndex: 6, verdict: .grayscale, meanChroma: 1, coloredRatio: 0.01, activeGridCells: 0),
            .init(pageIndex: 8, verdict: .color, meanChroma: 26, coloredRatio: 0.35, activeGridCells: 8),
            .init(pageIndex: 10, verdict: .grayscale, meanChroma: 2, coloredRatio: 0.01, activeGridCells: 0),
            .init(pageIndex: 12, verdict: .grayscale, meanChroma: 3, coloredRatio: 0.02, activeGridCells: 1)
        ]
        #expect(
            FullColorSamplingPlan.aggregate(samples: fourGrayOneColor, totalPageCount: 20, didExpand: true)
                == .verdict(.blockedGrayscale)
        )

        let threeColorTwoGray: [FullColorSampleMetrics] = [
            .init(pageIndex: 4, verdict: .color, meanChroma: 28, coloredRatio: 0.30, activeGridCells: 7),
            .init(pageIndex: 6, verdict: .color, meanChroma: 25, coloredRatio: 0.25, activeGridCells: 6),
            .init(pageIndex: 8, verdict: .grayscale, meanChroma: 2, coloredRatio: 0.01, activeGridCells: 0),
            .init(pageIndex: 10, verdict: .color, meanChroma: 24, coloredRatio: 0.22, activeGridCells: 5),
            .init(pageIndex: 12, verdict: .grayscale, meanChroma: 2, coloredRatio: 0.01, activeGridCells: 0)
        ]
        #expect(
            FullColorSamplingPlan.aggregate(samples: threeColorTwoGray, totalPageCount: 20, didExpand: true)
                == .verdict(.passedByPixels)
        )
    }

    @Test
    func engineAppliesGayModeBeforeFullColorCandidateSelection() {
        let excludedHetero = Self.makeGallery(
            gid: "1",
            tags: [Self.makeTag(namespace: "mixed", texts: ["group"])]
        )
        let passedYaoi = Self.makeGallery(
            gid: "2",
            tags: [Self.makeTag(namespace: "male", texts: ["yaoi"])]
        )
        let passedFullColorTag = Self.makeGallery(
            gid: "3",
            tags: [
                Self.makeTag(namespace: "male", texts: ["males only"]),
                Self.makeTag(namespace: "other", texts: ["full color"])
            ]
        )
        let setting = Setting(gayMode: .standard, fullColorOnly: true)

        let candidates = ContentFilterEngine.fullColorScanCandidates(
            from: [excludedHetero, passedYaoi, passedFullColorTag],
            setting: setting,
            inFavorites: false
        )

        #expect(candidates.map(\.gid) == ["2"])
    }
}
