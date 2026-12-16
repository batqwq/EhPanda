import Foundation

public enum GayModeClassifier {
    private static let explicitMaleExclusions: Set<String> = [
        "bisexual",
        "hetero",
        "heterosexual"
    ]

    private static let explicitFemaleExclusions: Set<String> = [
        "bisexual",
        "females only",
        "hetero",
        "heterosexual",
        "yuri"
    ]

    private static let explicitMixedExclusions: Set<String> = [
        "bisexual",
        "coed",
        "cuckold",
        "ffm threesome",
        "group",
        "hetero",
        "heterosexual",
        "incest",
        "males and females",
        "mmf threesome",
        "netorare",
        "orgy",
        "swap",
        "swinging",
        "threesome"
    ]

    private static let explicitOtherExclusions: Set<String> = [
        "hetero",
        "heterosexual"
    ]

    public static func classify(gallery: Gallery, mode: GayMode) -> GayModeVerdict {
        classify(tags: gallery.tags, mode: mode)
    }

    public static func classify(tags: [GalleryTag], mode: GayMode) -> GayModeVerdict {
        guard mode.isActive else { return .passed }
        let flattened = tags.flatMap(\.contents)
        guard !flattened.isEmpty else {
            return .unknown(.missingTags)
        }

        var hasMalesOnly = false
        var hasYaoiOrBara = false
        var hasExplicitExclusion = false

        for tagGroup in tags {
            let groupNamespace = normalizedNamespace(tagGroup.rawNamespace)
            for content in tagGroup.contents {
                let effectiveNamespace = normalizedNamespace(content.rawNamespace) ?? groupNamespace
                let tagText = normalizeTagText(content.text)
                guard !tagText.isEmpty else { continue }

                switch effectiveNamespace {
                case .male:
                    if tagText == "males only" {
                        hasMalesOnly = true
                    } else if tagText == "yaoi" || tagText == "bara" {
                        hasYaoiOrBara = true
                    } else if explicitMaleExclusions.contains(tagText) {
                        hasExplicitExclusion = true
                    }
                case .female:
                    if explicitFemaleExclusions.contains(tagText) {
                        hasExplicitExclusion = true
                    }
                case .mixed:
                    if explicitMixedExclusions.contains(tagText) {
                        hasExplicitExclusion = true
                    }
                case .other:
                    if explicitOtherExclusions.contains(tagText) {
                        hasExplicitExclusion = true
                    }
                default:
                    break
                }
            }
        }

        let hasAnyMalePositiveSignal = hasMalesOnly || hasYaoiOrBara
        if hasExplicitExclusion && hasAnyMalePositiveSignal {
            return .unknown(.conflictingEvidence)
        }
        if hasExplicitExclusion {
            return .excluded
        }

        switch mode {
        case .off:
            return .passed
        case .standard:
            return hasAnyMalePositiveSignal ? .passed : .unknown(.insufficientEvidence)
        case .strict:
            return hasMalesOnly ? .passed : .unknown(.insufficientEvidence)
        }
    }

    private static func normalizedNamespace(_ rawValue: String) -> TagNamespace? {
        TagNamespace(rawValue: rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static func normalizeTagText(_ rawText: String) -> String {
        rawText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: " ")
            .lowercased()
    }
}
