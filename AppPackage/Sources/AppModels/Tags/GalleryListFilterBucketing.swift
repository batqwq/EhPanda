public import Foundation

public enum ContentFilterEngine {
    public static func evaluate(
        galleries: [Gallery],
        setting: Setting,
        inFavorites: Bool,
        cachedDetailTags: [String: [GalleryTag]] = [:],
        classificationRecords: [String: GalleryClassificationRecord] = [:],
        scanStatus: FullColorScanStatus = .idle,
        now: Date = .now
    ) -> ContentFilterEvaluationResult {
        guard setting.contentFiltersActive(inFavorites: inFavorites) else {
            return ContentFilterEvaluationResult(
                visibleGalleries: galleries,
                unknownGalleries: [],
                unknownReasons: [:],
                hiddenCount: 0,
                pendingFullColorCount: 0
            )
        }

        var visible = [Gallery]()
        var unknown = [Gallery]()
        var unknownReasons = [String: ContentUnknownReason]()
        var hiddenCount = 0
        var pendingFullColorCount = 0

        for gallery in galleries {
            let effectiveTags = effectiveTags(for: gallery, cachedDetailTags: cachedDetailTags)

            // Apply Gay Mode first so excluded/unknown galleries never trigger full-color scans.
            if setting.gayMode.isActive {
                let gayVerdict = GayModeClassifier.classify(tags: effectiveTags, mode: setting.gayMode)
                switch gayVerdict {
                case .passed:
                    break
                case .excluded:
                    hiddenCount += 1
                    continue
                case .unknown(let reason):
                    let mappedReason: ContentUnknownReason
                    switch reason {
                    case .missingTags:
                        mappedReason = .missingTags
                    case .insufficientEvidence:
                        mappedReason = .insufficientTags
                    case .conflictingEvidence:
                        mappedReason = .conflictingTags
                    }
                    unknown.append(gallery)
                    unknownReasons[gallery.gid] = mappedReason
                    continue
                }
            }

            guard setting.fullColorOnly else {
                visible.append(gallery)
                continue
            }

            let tagSignal = FullColorTagClassifier.evaluate(tags: effectiveTags)
            if tagSignal == .strongPass {
                visible.append(gallery)
                continue
            }

            let digest = FullColorSamplingPlan.versionDigest(for: gallery)
            if let record = classificationRecords[gallery.gid],
               record.isFresh(expectedDigest: digest, now: now) {
                switch record.verdict {
                case .passedByTag, .passedByPixels:
                    visible.append(gallery)
                case .blockedGrayscale:
                    hiddenCount += 1
                case .unknown(let reason):
                    unknown.append(gallery)
                    unknownReasons[gallery.gid] = reason.contentUnknownReason
                }
                continue
            }

            if gallery.pageCount < FullColorSamplingPlan.minimumPagesForInnerSampling {
                unknown.append(gallery)
                unknownReasons[gallery.gid] = .tooFewPages
                continue
            }

            pendingFullColorCount += 1
            unknown.append(gallery)
            unknownReasons[gallery.gid] = scanStatus.isPaused ? .scanPaused : .scanPending
        }

        return ContentFilterEvaluationResult(
            visibleGalleries: visible,
            unknownGalleries: unknown,
            unknownReasons: unknownReasons,
            hiddenCount: hiddenCount,
            pendingFullColorCount: pendingFullColorCount
        )
    }

    public static func fullColorScanCandidates(
        from galleries: [Gallery],
        setting: Setting,
        inFavorites: Bool,
        cachedDetailTags: [String: [GalleryTag]] = [:],
        classificationRecords: [String: GalleryClassificationRecord] = [:],
        now: Date = .now
    ) -> [Gallery] {
        guard setting.contentFiltersActive(inFavorites: inFavorites), setting.fullColorOnly else {
            return []
        }

        var candidates = [Gallery]()
        for gallery in galleries {
            let effectiveTags = effectiveTags(for: gallery, cachedDetailTags: cachedDetailTags)
            if setting.gayMode.isActive {
                guard GayModeClassifier.classify(tags: effectiveTags, mode: setting.gayMode) == .passed else {
                    continue
                }
            }
            if FullColorTagClassifier.evaluate(tags: effectiveTags) == .strongPass {
                continue
            }
            let digest = FullColorSamplingPlan.versionDigest(for: gallery)
            if let record = classificationRecords[gallery.gid],
               record.isFresh(expectedDigest: digest, now: now) {
                continue
            }
            if gallery.pageCount >= FullColorSamplingPlan.minimumPagesForInnerSampling {
                candidates.append(gallery)
            }
        }
        return candidates
    }

    public static func effectiveTags(
        for gallery: Gallery,
        cachedDetailTags: [String: [GalleryTag]]
    ) -> [GalleryTag] {
        if let detailTags = cachedDetailTags[gallery.gid], !detailTags.isEmpty {
            return detailTags
        }
        return gallery.tags
    }
}

public struct ContentFilterListState: Equatable, Sendable {
    public var classificationRecords = [String: GalleryClassificationRecord]()
    public var cachedDetailTags = [String: [GalleryTag]]()
    public var showsUnknownGalleries = false
    public var fullColorScanStatus: FullColorScanStatus = .idle
    public var isMinimalDisplayMode = false
    public var scanGeneration = 0
    public var autoPagedThisCycle = false
    public var lastSearchRequestDate: Date?

    public init() {}

    public func evaluate(
        galleries: [Gallery],
        keyword: String = "",
        setting: Setting,
        inFavorites: Bool,
        now: Date = .now
    ) -> ContentFilterEvaluationResult {
        let baseGalleries = keyword.isEmpty
            ? galleries
            : galleries.filter({ $0.titleMatches(keyword) })
        return ContentFilterEngine.evaluate(
            galleries: baseGalleries,
            setting: setting,
            inFavorites: inFavorites,
            cachedDetailTags: cachedDetailTags,
            classificationRecords: classificationRecords,
            scanStatus: fullColorScanStatus,
            now: now
        )
    }

    public func resolvedIsMinimalDisplayMode(
        galleries: [Gallery],
        setting: Setting,
        inFavorites: Bool
    ) -> Bool {
        guard setting.contentFiltersActive(inFavorites: inFavorites),
              setting.gayMode.isActive
        else {
            return isMinimalDisplayMode
        }
        if isMinimalDisplayMode {
            return true
        }
        guard !galleries.isEmpty else { return false }
        return galleries.allSatisfy({
            ContentFilterEngine.effectiveTags(for: $0, cachedDetailTags: cachedDetailTags).isEmpty
        })
    }
}

private extension FullColorUnknownReason {
    var contentUnknownReason: ContentUnknownReason {
        switch self {
        case .tooFewPages:
            return .tooFewPages
        case .tooFewValidSamples, .uncertainPixels:
            return .uncertainColor
        case .scanPending:
            return .scanPending
        case .scanPaused:
            return .scanPaused
        }
    }
}
