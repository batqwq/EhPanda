public import Foundation
import Resources

public enum GayModeUnknownReason: String, Codable, Equatable, Hashable, Sendable {
    case missingTags
    case insufficientEvidence
    case conflictingEvidence
}

public enum GayModeVerdict: Codable, Equatable, Hashable, Sendable {
    case passed
    case excluded
    case unknown(GayModeUnknownReason)

    public var isPassed: Bool {
        if case .passed = self {
            return true
        }
        return false
    }

    public var unknownReason: ContentUnknownReason? {
        switch self {
        case .passed, .excluded:
            return nil
        case .unknown(.missingTags):
            return .missingTags
        case .unknown(.insufficientEvidence):
            return .insufficientTags
        case .unknown(.conflictingEvidence):
            return .conflictingTags
        }
    }
}

public enum FullColorUnknownReason: String, Codable, Equatable, Hashable, Sendable {
    case tooFewPages
    case tooFewValidSamples
    case uncertainPixels
    case scanPending
    case scanPaused
}

public enum FullColorVerdict: Codable, Equatable, Hashable, Sendable {
    case passedByTag
    case passedByPixels
    case blockedGrayscale
    case unknown(FullColorUnknownReason)

    public var isFinalDecision: Bool {
        switch self {
        case .passedByTag, .passedByPixels, .blockedGrayscale:
            return true
        case .unknown(let reason):
            switch reason {
            case .tooFewPages, .tooFewValidSamples, .uncertainPixels:
                return true
            case .scanPending, .scanPaused:
                return false
            }
        }
    }

    public var isPassed: Bool {
        switch self {
        case .passedByTag, .passedByPixels:
            return true
        case .blockedGrayscale, .unknown:
            return false
        }
    }

    public var unknownReason: ContentUnknownReason? {
        switch self {
        case .passedByTag, .passedByPixels, .blockedGrayscale:
            return nil
        case .unknown(.tooFewPages):
            return .tooFewPages
        case .unknown(.tooFewValidSamples):
            return .uncertainColor
        case .unknown(.uncertainPixels):
            return .uncertainColor
        case .unknown(.scanPending):
            return .scanPending
        case .unknown(.scanPaused):
            return .scanPaused
        }
    }
}

public enum FullColorPageVerdict: Codable, Equatable, Hashable, Sendable {
    case color
    case grayscale
    case uncertain
}

public struct FullColorSampleMetrics: Codable, Equatable, Hashable, Sendable {
    public init(
        pageIndex: Int,
        verdict: FullColorPageVerdict,
        meanChroma: Double,
        coloredRatio: Double,
        activeGridCells: Int
    ) {
        self.pageIndex = pageIndex
        self.verdict = verdict
        self.meanChroma = meanChroma
        self.coloredRatio = coloredRatio
        self.activeGridCells = activeGridCells
    }

    public let pageIndex: Int
    public let verdict: FullColorPageVerdict
    public let meanChroma: Double
    public let coloredRatio: Double
    public let activeGridCells: Int
}

public enum FullColorScanStatus: Equatable, Hashable, Sendable {
    case idle
    case scanning(remainingCount: Int)
    case pausedBudget
    case pausedRateLimited
    case pausedWiFiOnly

    public var isPaused: Bool {
        switch self {
        case .pausedBudget, .pausedRateLimited, .pausedWiFiOnly:
            return true
        case .idle, .scanning:
            return false
        }
    }
}

public enum ContentUnknownReason: String, Codable, Equatable, Hashable, Sendable {
    case missingTags
    case insufficientTags
    case conflictingTags
    case tooFewPages
    case uncertainColor
    case scanPending
    case scanPaused

    public var localizedDescription: LocalizedStringResource {
        switch self {
        case .missingTags:
            return .contentFilterReasonMissingTags
        case .insufficientTags:
            return .contentFilterReasonInsufficientTags
        case .conflictingTags:
            return .contentFilterReasonConflictingTags
        case .tooFewPages:
            return .contentFilterReasonTooFewPages
        case .uncertainColor:
            return .contentFilterReasonUncertainColor
        case .scanPending:
            return .contentFilterReasonScanPending
        case .scanPaused:
            return .contentFilterReasonScanPaused
        }
    }
}

public struct GalleryClassificationRecord: Codable, Equatable, Hashable, Sendable {
    public static let currentAlgorithmVersion = 1
    public static let defaultTTL: TimeInterval = 7 * 24 * 60 * 60

    public init(
        gid: String,
        versionDigest: String,
        algorithmVersion: Int = Self.currentAlgorithmVersion,
        verdict: FullColorVerdict,
        samples: [FullColorSampleMetrics] = [],
        updatedDate: Date
    ) {
        self.gid = gid
        self.versionDigest = versionDigest
        self.algorithmVersion = algorithmVersion
        self.verdict = verdict
        self.samples = samples
        self.updatedDate = updatedDate
    }

    public let gid: String
    public let versionDigest: String
    public let algorithmVersion: Int
    public let verdict: FullColorVerdict
    public let samples: [FullColorSampleMetrics]
    public let updatedDate: Date

    public func isFresh(expectedDigest: String, now: Date) -> Bool {
        guard algorithmVersion == Self.currentAlgorithmVersion,
              versionDigest == expectedDigest,
              verdict.isFinalDecision
        else {
            return false
        }
        return now.timeIntervalSince(updatedDate) < Self.defaultTTL
    }
}

public struct ContentFilterEvaluationResult: Equatable, Sendable {
    public init(
        visibleGalleries: [Gallery] = [],
        unknownGalleries: [Gallery] = [],
        unknownReasons: [String: ContentUnknownReason] = [:],
        hiddenCount: Int = 0,
        pendingFullColorCount: Int = 0
    ) {
        self.visibleGalleries = visibleGalleries
        self.unknownGalleries = unknownGalleries
        self.unknownReasons = unknownReasons
        self.hiddenCount = hiddenCount
        self.pendingFullColorCount = pendingFullColorCount
    }

    public let visibleGalleries: [Gallery]
    public let unknownGalleries: [Gallery]
    public let unknownReasons: [String: ContentUnknownReason]
    public let hiddenCount: Int
    public let pendingFullColorCount: Int
}
