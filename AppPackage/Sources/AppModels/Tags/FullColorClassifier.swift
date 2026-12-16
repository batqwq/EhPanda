import Foundation

public enum FullColorTagSignal: Equatable, Sendable {
    case strongPass
    case weakClue
    case none
}

public enum FullColorAggregationOutcome: Equatable, Sendable {
    case verdict(FullColorVerdict)
    case needsMoreSamples(additionalCount: Int)
}

public enum FullColorTagClassifier {
    public static func evaluate(tags: [GalleryTag]) -> FullColorTagSignal {
        var sawWeakFullColor = false
        for tagGroup in tags {
            let groupNamespace = normalizedNamespace(tagGroup.rawNamespace)
            for content in tagGroup.contents {
                let text = content.text
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "_", with: " ")
                    .lowercased()
                guard text == "full color" else { continue }
                let rawNS = content.rawNamespace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let effectiveNamespace = TagNamespace(rawValue: rawNS) ?? groupNamespace
                if effectiveNamespace == .other {
                    return .strongPass
                }
                if rawNS.isEmpty || effectiveNamespace == .temp {
                    sawWeakFullColor = true
                }
            }
        }
        return sawWeakFullColor ? .weakClue : .none
    }

    private static func normalizedNamespace(_ rawValue: String) -> TagNamespace? {
        TagNamespace(rawValue: rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

public enum FullColorSamplingPlan {
    public static let minimumPagesForInnerSampling = 5
    public static let initialSampleCount = 3
    public static let expandedSampleCount = 5
    public static let maximumPreviewPageFetchesPerGallery = 2
    public static let maximumImageFetchesPerGallery = 5
    public static let maximumBatchNetworkRequests = 12

    public static func versionDigest(for gallery: Gallery) -> String {
        "\(gallery.token)_\(gallery.pageCount)"
    }

    public static func selectInnerPageIndices(
        pageCount: Int,
        desiredCount: Int = initialSampleCount,
        alreadySampled: Set<Int> = []
    ) -> [Int] {
        guard pageCount >= minimumPagesForInnerSampling, desiredCount > 0 else {
            return []
        }

        // Skip cover (page 1) and inside cover (page 2).
        let lowerBound = 3
        let upperBound = pageCount
        let availableRange = lowerBound...upperBound
        let availableCount = availableRange.count

        let anchors: [Double] = desiredCount <= initialSampleCount
            ? [0.25, 0.50, 0.75]
            : [0.25, 0.50, 0.75, 0.37, 0.63]

        var selected = [Int]()
        var seen = alreadySampled

        for fraction in anchors {
            let candidate = lowerBound + Int(round(fraction * Double(availableCount - 1)))
            let clamped = min(max(candidate, lowerBound), upperBound)
            if seen.insert(clamped).inserted {
                selected.append(clamped)
            }
            if selected.count >= desiredCount {
                return selected
            }
        }

        // Fill any collision gaps symmetrically outward from the middle of the interior.
        let midpoint = lowerBound + availableCount / 2
        let orderedCandidates = availableRange.sorted { lhs, rhs in
            abs(lhs - midpoint) < abs(rhs - midpoint)
        }
        for page in orderedCandidates {
            if seen.insert(page).inserted {
                selected.append(page)
            }
            if selected.count >= desiredCount {
                break
            }
        }
        return selected
    }

    public static func aggregate(
        samples: [FullColorSampleMetrics],
        totalPageCount: Int,
        didExpand: Bool
    ) -> FullColorAggregationOutcome {
        guard totalPageCount >= minimumPagesForInnerSampling else {
            return .verdict(.unknown(.tooFewPages))
        }

        let colorSamples = samples.filter({ $0.verdict == .color })
        let grayscaleSamples = samples.filter({ $0.verdict == .grayscale })
        let colorCount = colorSamples.count
        let grayscaleCount = grayscaleSamples.count
        let validCount = colorCount + grayscaleCount

        // Early stop after initial 3 unanimous interior samples when expansion is possible.
        if !didExpand && samples.count == initialSampleCount && totalPageCount >= 7 {
            if colorCount == initialSampleCount {
                return .verdict(.passedByPixels)
            }
            if grayscaleCount == initialSampleCount {
                return .verdict(.blockedGrayscale)
            }
            let remainingInnerPages = max(0, (totalPageCount - 2) - samples.count)
            let additional = min(expandedSampleCount - samples.count, remainingInnerPages)
            if additional > 0 {
                return .needsMoreSamples(additionalCount: additional)
            }
        }

        guard validCount >= initialSampleCount else {
            return .verdict(.unknown(.tooFewValidSamples))
        }

        // Clearly monochrome interiors:
        // - e.g. 4 grayscale + 1 color (out of 5), or >= 3 grayscale with 0 color.
        if grayscaleCount >= 4 && colorCount <= 1 {
            return .verdict(.blockedGrayscale)
        }
        if colorCount == 0 && grayscaleCount >= initialSampleCount {
            return .verdict(.blockedGrayscale)
        }

        // Owner rule: majority-color interior passes while minimizing false blocks.
        if colorCount >= 4 {
            return .verdict(.passedByPixels)
        }
        if colorCount == 3 && grayscaleCount <= 1 {
            return .passedByPixelsOutcome()
        }
        if colorCount > grayscaleCount {
            let medianRatio = median(of: samples.map(\.coloredRatio))
            if medianRatio >= 0.14 {
                return .verdict(.passedByPixels)
            }
        }
        if grayscaleCount > colorCount && grayscaleCount >= 3 && colorCount <= 1 {
            return .verdict(.blockedGrayscale)
        }

        return .verdict(.unknown(.uncertainPixels))
    }

    private static func median(of values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            let lower = sorted.dropFirst(middle - 1).first ?? 0
            let upper = sorted.dropFirst(middle).first ?? 0
            return (lower + upper) / 2
        }
        return sorted.dropFirst(middle).first ?? 0
    }
}

private extension FullColorAggregationOutcome {
    static func passedByPixelsOutcome() -> Self {
        .verdict(.passedByPixels)
    }
}
