public import AppModels
import AppTools
public import ComposableArchitecture
import CryptoKit
public import Foundation
import Kanna
import Kingfisher
import Network
import NetworkingFeature
import ParserFeature
public import UIKit

public struct ClassificationBatchResult: Equatable, Sendable {
    public init(
        records: [String: GalleryClassificationRecord] = [:],
        scanStatus: FullColorScanStatus = .idle
    ) {
        self.records = records
        self.scanStatus = scanStatus
    }

    public let records: [String: GalleryClassificationRecord]
    public let scanStatus: FullColorScanStatus
}

public struct ClassificationClient: Sendable {
    public var classifyFullColor: @Sendable (
        _ galleries: [Gallery],
        _ detailTags: [String: [GalleryTag]],
        _ host: GalleryHost,
        _ wifiOnly: Bool,
        _ bypassBatchBudget: Bool
    ) async -> ClassificationBatchResult

    public var cachedRecords: @Sendable (
        _ host: GalleryHost,
        _ gids: [String]
    ) async -> [String: GalleryClassificationRecord]

    public var clearCache: @Sendable () async -> Void
    public var setReaderActive: @Sendable (_ isActive: Bool) async -> Void

    public init(
        classifyFullColor: @escaping @Sendable (
            _ galleries: [Gallery],
            _ detailTags: [String: [GalleryTag]],
            _ host: GalleryHost,
            _ wifiOnly: Bool,
            _ bypassBatchBudget: Bool
        ) async -> ClassificationBatchResult,
        cachedRecords: @escaping @Sendable (
            _ host: GalleryHost,
            _ gids: [String]
        ) async -> [String: GalleryClassificationRecord],
        clearCache: @escaping @Sendable () async -> Void,
        setReaderActive: @escaping @Sendable (_ isActive: Bool) async -> Void
    ) {
        self.classifyFullColor = classifyFullColor
        self.cachedRecords = cachedRecords
        self.clearCache = clearCache
        self.setReaderActive = setReaderActive
    }
}

extension ClassificationClient {
    public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (data: Data, response: URLResponse)
    public typealias CachedImageLookup = @Sendable (URL) async -> UIImage?
    public typealias WiFiStatusProvider = @Sendable () async -> Bool
    public typealias AccountPartitionProvider = @Sendable (GalleryHost) -> String
    public typealias SleepClosure = @Sendable (Duration) async -> Void

    public static func makeLive(
        diskCache: ClassificationDiskCache = ClassificationDiskCache(),
        transport: @escaping HTTPTransport = defaultHTTPTransport,
        cachedImageLookup: @escaping CachedImageLookup = defaultKingfisherImageLookup,
        isWiFiConnected: WiFiStatusProvider? = nil,
        accountPartition: @escaping AccountPartitionProvider = defaultAccountPartition,
        sleep: @escaping SleepClosure = defaultSleep,
        now: @escaping @Sendable () -> Date = { .now }
    ) -> ClassificationClient {
        let wifiState = WiFiPathState()
        let resolvedWiFiProvider: WiFiStatusProvider = isWiFiConnected ?? {
            await wifiState.currentIsWiFi()
        }
        let coordinator = ClassificationCoordinator(
            diskCache: diskCache,
            transport: transport,
            cachedImageLookup: cachedImageLookup,
            isWiFiConnected: resolvedWiFiProvider,
            accountPartition: accountPartition,
            sleep: sleep,
            now: now
        )
        return ClassificationClient(
            classifyFullColor: { galleries, detailTags, host, wifiOnly, bypassBatchBudget in
                await coordinator.classifyFullColor(
                    galleries: galleries,
                    detailTags: detailTags,
                    host: host,
                    wifiOnly: wifiOnly,
                    bypassBatchBudget: bypassBatchBudget
                )
            },
            cachedRecords: { host, gids in
                await coordinator.cachedRecords(host: host, gids: gids)
            },
            clearCache: {
                await coordinator.clearCache()
            },
            setReaderActive: { isActive in
                await coordinator.setReaderActive(isActive)
            }
        )
    }

    public static let live = makeLive()

    public static let noop = ClassificationClient(
        classifyFullColor: { _, _, _, _, _ in ClassificationBatchResult() },
        cachedRecords: { _, _ in [:] },
        clearCache: {},
        setReaderActive: { _ in }
    )

    public static let unimplemented = ClassificationClient(
        classifyFullColor: IssueReporting.unimplemented(
            "ClassificationClient.classifyFullColor",
            placeholder: ClassificationBatchResult()
        ),
        cachedRecords: IssueReporting.unimplemented(
            "ClassificationClient.cachedRecords",
            placeholder: [:]
        ),
        clearCache: IssueReporting.unimplemented("ClassificationClient.clearCache"),
        setReaderActive: IssueReporting.unimplemented("ClassificationClient.setReaderActive")
    )
}

// MARK: Dependency Key
public enum ClassificationClientKey: DependencyKey {
    public static let liveValue = ClassificationClient.live
    public static let previewValue = ClassificationClient.noop
    public static let testValue = ClassificationClient.noop
}

extension DependencyValues {
    public var classificationClient: ClassificationClient {
        get { self[ClassificationClientKey.self] }
        set { self[ClassificationClientKey.self] = newValue }
    }
}

// MARK: Default Providers
extension ClassificationClient {
    public static let defaultHTTPTransport: HTTPTransport = { request in
        try await URLSession.shared.data(for: request)
    }

    public static let defaultKingfisherImageLookup: CachedImageLookup = { url in
        for key in url.imageCacheKeys {
            if let memImage = KingfisherManager.shared.cache.retrieveImageInMemoryCache(forKey: key) {
                return memImage
            }
            do {
                let result = try await KingfisherManager.shared.cache.retrieveImage(forKey: key)
                if let image = result.image {
                    return image
                }
            } catch {
                continue
            }
        }
        return nil
    }

    public static let defaultAccountPartition: AccountPartitionProvider = { host in
        let cookies = HTTPCookieStorage.shared.cookies(for: host.url) ?? []
        let memberValue = cookies.first(where: { $0.name == Defaults.Cookie.ipbMemberId })?.value ?? ""
        guard !memberValue.isEmpty else {
            return "guest"
        }
        let digest = SHA256.hash(data: Data(memberValue.utf8))
        return digest.map({ String(format: "%02x", $0) }).joined()
    }

    public static let defaultSleep: SleepClosure = { duration in
        do {
            try await Task.sleep(for: duration)
        } catch {
            // Cancelled sleep returns immediately cleanly.
        }
    }
}

// MARK: Internal Coordinator
private enum TransportOutcome: Sendable {
    case success(Data)
    case rateLimited
    case transientFailure
}

private actor BatchBudget {
    private var networkRequestsMade = 0
    private var reachedRateLimit = false
    private let bypassBatchBudget: Bool

    init(bypassBatchBudget: Bool) {
        self.bypassBatchBudget = bypassBatchBudget
    }

    func hasRemaining() -> Bool {
        guard !reachedRateLimit else { return false }
        return bypassBatchBudget || networkRequestsMade < FullColorSamplingPlan.maximumBatchNetworkRequests
    }

    func tryConsumeRequest() -> Bool {
        guard hasRemaining() else { return false }
        networkRequestsMade += 1
        return true
    }

    func markRateLimited() {
        reachedRateLimit = true
    }

    func isRateLimited() -> Bool {
        reachedRateLimit
    }
}

private actor ClassificationCoordinator {
    private let diskCache: ClassificationDiskCache
    private let transport: ClassificationClient.HTTPTransport
    private let cachedImageLookup: ClassificationClient.CachedImageLookup
    private let isWiFiConnected: ClassificationClient.WiFiStatusProvider
    private let accountPartition: ClassificationClient.AccountPartitionProvider
    private let sleep: ClassificationClient.SleepClosure
    private let now: @Sendable () -> Date

    private var inFlightTasks = [String: Task<GalleryClassificationRecord?, Never>]()
    private var isReaderActive = false

    init(
        diskCache: ClassificationDiskCache,
        transport: @escaping ClassificationClient.HTTPTransport,
        cachedImageLookup: @escaping ClassificationClient.CachedImageLookup,
        isWiFiConnected: @escaping ClassificationClient.WiFiStatusProvider,
        accountPartition: @escaping ClassificationClient.AccountPartitionProvider,
        sleep: @escaping ClassificationClient.SleepClosure,
        now: @escaping @Sendable () -> Date
    ) {
        self.diskCache = diskCache
        self.transport = transport
        self.cachedImageLookup = cachedImageLookup
        self.isWiFiConnected = isWiFiConnected
        self.accountPartition = accountPartition
        self.sleep = sleep
        self.now = now
    }

    func setReaderActive(_ isActive: Bool) {
        isReaderActive = isActive
    }

    func clearCache() async {
        for task in inFlightTasks.values {
            task.cancel()
        }
        inFlightTasks.removeAll()
        await diskCache.clearAll()
    }

    func cachedRecords(host: GalleryHost, gids: [String]) async -> [String: GalleryClassificationRecord] {
        let partition = accountPartition(host)
        return await diskCache.loadRecords(host: host, accountPartition: partition, gids: gids, now: now())
    }

    func classifyFullColor(
        galleries: [Gallery],
        detailTags: [String: [GalleryTag]],
        host: GalleryHost,
        wifiOnly: Bool,
        bypassBatchBudget: Bool
    ) async -> ClassificationBatchResult {
        guard !galleries.isEmpty else {
            return ClassificationBatchResult()
        }

        if wifiOnly {
            let wifiOK = await isWiFiConnected()
            if !wifiOK {
                return ClassificationBatchResult(scanStatus: .pausedWiFiOnly)
            }
        }

        let partition = accountPartition(host)
        let currentDate = now()
        var cached = await diskCache.loadRecords(
            host: host,
            accountPartition: partition,
            gids: galleries.map(\.gid),
            now: currentDate
        )

        var resolvedRecords = [String: GalleryClassificationRecord]()
        var pendingGalleries = [Gallery]()

        for gallery in galleries {
            let tags = ContentFilterEngine.effectiveTags(for: gallery, cachedDetailTags: detailTags)
            if FullColorTagClassifier.evaluate(tags: tags) == .strongPass {
                resolvedRecords[gallery.gid] = GalleryClassificationRecord(
                    gid: gallery.gid,
                    versionDigest: FullColorSamplingPlan.versionDigest(for: gallery),
                    verdict: .passedByTag,
                    samples: [],
                    updatedDate: currentDate
                )
                continue
            }

            let digest = FullColorSamplingPlan.versionDigest(for: gallery)
            if let existing = cached[gallery.gid], existing.isFresh(expectedDigest: digest, now: currentDate) {
                resolvedRecords[gallery.gid] = existing
                continue
            }

            if gallery.pageCount < FullColorSamplingPlan.minimumPagesForInnerSampling {
                resolvedRecords[gallery.gid] = GalleryClassificationRecord(
                    gid: gallery.gid,
                    versionDigest: digest,
                    verdict: .unknown(.tooFewPages),
                    samples: [],
                    updatedDate: currentDate
                )
                continue
            }

            pendingGalleries.append(gallery)
        }

        guard !pendingGalleries.isEmpty else {
            return ClassificationBatchResult(records: resolvedRecords, scanStatus: .idle)
        }

        let budget = BatchBudget(bypassBatchBudget: bypassBatchBudget)
        var newlyResolvedForDisk = [String: GalleryClassificationRecord]()

        for gallery in pendingGalleries {
            if Task.isCancelled || isReaderActive {
                break
            }
            if await !(budget.hasRemaining()) {
                await diskCache.upsert(
                    records: newlyResolvedForDisk,
                    host: host,
                    accountPartition: partition,
                    now: now()
                )
                let pauseStatus: FullColorScanStatus = await budget.isRateLimited()
                    ? .pausedRateLimited
                    : .pausedBudget
                return ClassificationBatchResult(records: resolvedRecords, scanStatus: pauseStatus)
            }

            if let record = await classifySingleGallery(
                gallery,
                host: host,
                accountPartition: partition,
                budget: budget
            ) {
                resolvedRecords[gallery.gid] = record
                cached[gallery.gid] = record
                if record.verdict.isFinalDecision {
                    newlyResolvedForDisk[gallery.gid] = record
                }
            }
        }

        await diskCache.upsert(
            records: newlyResolvedForDisk,
            host: host,
            accountPartition: partition,
            now: now()
        )

        if await budget.isRateLimited() {
            return ClassificationBatchResult(records: resolvedRecords, scanStatus: .pausedRateLimited)
        }
        let hasRemaining = await budget.hasRemaining()
        return ClassificationBatchResult(
            records: resolvedRecords,
            scanStatus: hasRemaining ? .idle : .pausedBudget
        )
    }

    private func classifySingleGallery(
        _ gallery: Gallery,
        host: GalleryHost,
        accountPartition: String,
        budget: BatchBudget
    ) async -> GalleryClassificationRecord? {
        let digest = FullColorSamplingPlan.versionDigest(for: gallery)
        let flightKey = "\(host.abbr):\(accountPartition):\(gallery.gid):\(digest)"
        if let existingTask = inFlightTasks[flightKey] {
            return await existingTask.value
        }

        guard let galleryURL = gallery.galleryURL ?? makeFallbackGalleryURL(host: host, gallery: gallery) else {
            return nil
        }

        let task = Task<GalleryClassificationRecord?, Never> { [self] in
            await self.performSingleGalleryScan(
                gallery: gallery,
                galleryURL: galleryURL,
                digest: digest,
                budget: budget
            )
        }
        inFlightTasks[flightKey] = task
        let result = await task.value
        inFlightTasks[flightKey] = nil
        return result
    }

    private func performSingleGalleryScan(
        gallery: Gallery,
        galleryURL: URL,
        digest: String,
        budget: BatchBudget
    ) async -> GalleryClassificationRecord? {
        var htmlFetchesRemaining = FullColorSamplingPlan.maximumPreviewPageFetchesPerGallery

        guard htmlFetchesRemaining > 0, await budget.tryConsumeRequest() else {
            return nil
        }
        htmlFetchesRemaining -= 1

        let firstPageURL = URLUtil.detailPage(url: galleryURL, pageNum: 0)
        guard let firstPreviewMap = await fetchPreviewURLs(from: firstPageURL, budget: budget) else {
            return nil
        }
        let batchSize = max(1, firstPreviewMap.keys.max() ?? 20)
        var previewMap = firstPreviewMap
        var sampleRunState = SampleRunState(
            imageFetchesRemaining: FullColorSamplingPlan.maximumImageFetchesPerGallery
        )
        var sampledPages = Set<Int>()

        let initialIndices = FullColorSamplingPlan.selectInnerPageIndices(
            pageCount: gallery.pageCount,
            desiredCount: FullColorSamplingPlan.initialSampleCount
        )
        sampledPages.formUnion(initialIndices)

        if let additionalURL = missingPreviewBatchURL(
            neededPages: initialIndices,
            previewMap: previewMap,
            galleryURL: galleryURL,
            batchSize: batchSize
        ), htmlFetchesRemaining > 0, await budget.tryConsumeRequest() {
            htmlFetchesRemaining -= 1
            if let extraMap = await fetchPreviewURLs(from: additionalURL, budget: budget) {
                previewMap.merge(extraMap, uniquingKeysWith: { existing, _ in existing })
            }
        }

        await samplePages(
            initialIndices,
            previewMap: previewMap,
            runState: &sampleRunState,
            budget: budget
        )

        var didExpand = false
        let initialAggregation = FullColorSamplingPlan.aggregate(
            samples: sampleRunState.samples,
            totalPageCount: gallery.pageCount,
            didExpand: false
        )

        switch initialAggregation {
        case .verdict(let verdict):
            if await budget.isRateLimited() {
                return nil
            }
            return GalleryClassificationRecord(
                gid: gallery.gid,
                versionDigest: digest,
                verdict: verdict,
                samples: sampleRunState.samples,
                updatedDate: now()
            )
        case .needsMoreSamples:
            didExpand = true
            let expandedIndices = FullColorSamplingPlan.selectInnerPageIndices(
                pageCount: gallery.pageCount,
                desiredCount: FullColorSamplingPlan.expandedSampleCount - sampleRunState.samples.count,
                alreadySampled: sampledPages
            )
            sampledPages.formUnion(expandedIndices)

            if let additionalURL = missingPreviewBatchURL(
                neededPages: expandedIndices,
                previewMap: previewMap,
                galleryURL: galleryURL,
                batchSize: batchSize
            ), htmlFetchesRemaining > 0, await budget.tryConsumeRequest() {
                htmlFetchesRemaining -= 1
                if let extraMap = await fetchPreviewURLs(from: additionalURL, budget: budget) {
                    previewMap.merge(extraMap, uniquingKeysWith: { existing, _ in existing })
                }
            }

            await samplePages(
                expandedIndices,
                previewMap: previewMap,
                runState: &sampleRunState,
                budget: budget
            )
        }

        if await budget.isRateLimited() {
            return nil
        }

        let finalOutcome = FullColorSamplingPlan.aggregate(
            samples: sampleRunState.samples,
            totalPageCount: gallery.pageCount,
            didExpand: didExpand
        )
        let finalVerdict: FullColorVerdict
        switch finalOutcome {
        case .verdict(let verdict):
            finalVerdict = verdict
        case .needsMoreSamples:
            finalVerdict = .unknown(.uncertainPixels)
        }

        return GalleryClassificationRecord(
            gid: gallery.gid,
            versionDigest: digest,
            verdict: finalVerdict,
            samples: sampleRunState.samples,
            updatedDate: now()
        )
    }

    private struct SampleRunState {
        var cachedSheets = [URL: CGImage]()
        var samples = [FullColorSampleMetrics]()
        var imageFetchesRemaining: Int
    }

    private func samplePages(
        _ pages: [Int],
        previewMap: [Int: URL],
        runState: inout SampleRunState,
        budget: BatchBudget
    ) async {
        for page in pages {
            if Task.isCancelled || isReaderActive {
                break
            }
            if await budget.isRateLimited() {
                break
            }
            guard let previewURL = previewMap[page] else {
                continue
            }
            let spriteInfo = Parser.parsePreviewConfigs(url: previewURL)
            let targetURL = spriteInfo?.plainURL ?? previewURL

            let baseImage: CGImage
            if let inMemorySheet = runState.cachedSheets[targetURL] {
                baseImage = inMemorySheet
            } else if let kingfisherImage = await cachedImageLookup(targetURL),
                      let cgImage = kingfisherImage.cgImage {
                runState.cachedSheets[targetURL] = cgImage
                baseImage = cgImage
            } else {
                guard runState.imageFetchesRemaining > 0, await budget.tryConsumeRequest() else {
                    break
                }
                runState.imageFetchesRemaining -= 1
                guard let imageData = await fetchDataWithStatusCheck(url: targetURL, budget: budget),
                      let decoded = FullColorPixelDetector.decodeCGImage(from: imageData)
                else {
                    continue
                }
                runState.cachedSheets[targetURL] = decoded
                baseImage = decoded
            }

            let targetCGImage: CGImage
            if let spriteInfo {
                guard let cropped = FullColorPixelDetector.cropPreviewSprite(
                    cgImage: baseImage,
                    offset: spriteInfo.offset,
                    size: spriteInfo.size
                ) else {
                    // Out-of-bounds sprite crop must remain uncertain instead of inspecting the full sheet.
                    continue
                }
                targetCGImage = cropped
            } else {
                targetCGImage = baseImage
            }

            if let metric = FullColorPixelDetector.analyze(cgImage: targetCGImage, pageIndex: page) {
                runState.samples.append(metric)
            }
        }
    }

    private func missingPreviewBatchURL(
        neededPages: [Int],
        previewMap: [Int: URL],
        galleryURL: URL,
        batchSize: Int
    ) -> URL? {
        guard let missingPage = neededPages.first(where: { previewMap[$0] == nil }) else {
            return nil
        }
        let batchPageNum = max(0, (missingPage - 1) / max(1, batchSize))
        guard batchPageNum > 0 else { return nil }
        return URLUtil.detailPage(url: galleryURL, pageNum: batchPageNum)
    }

    private func fetchPreviewURLs(
        from url: URL,
        budget: BatchBudget
    ) async -> [Int: URL]? {
        guard let data = await fetchDataWithStatusCheck(url: url, budget: budget) else {
            return nil
        }
        do {
            let document = try Kanna.HTML(html: data, encoding: .utf8)
            return try Parser.parsePreviewURLs(doc: document)
        } catch {
            do {
                let repaired = try Kanna.HTML(html: data.utf8InvalidCharactersRipped, encoding: .utf8)
                return try Parser.parsePreviewURLs(doc: repaired)
            } catch {
                return nil
            }
        }
    }

    private func fetchDataWithStatusCheck(
        url: URL,
        budget: BatchBudget
    ) async -> Data? {
        for attempt in 0..<2 {
            let outcome = await performHTTPRequest(url: url)
            switch outcome {
            case .success(let data):
                return data
            case .rateLimited:
                await budget.markRateLimited()
                return nil
            case .transientFailure:
                if attempt == 0 {
                    await sleep(.milliseconds(180))
                }
            }
        }
        return nil
    }

    private func performHTTPRequest(url: URL) async -> TransportOutcome {
        do {
            let (data, response) = try await transport(URLRequest(url: url))
            if isCloudflareChallenge(response) {
                return .rateLimited
            }
            if let httpResponse = response as? HTTPURLResponse {
                switch httpResponse.statusCode {
                case 200..<300:
                    break
                case 403, 429, 509:
                    return .rateLimited
                default:
                    return .transientFailure
                }
            }
            if ImagePlaceholderFingerprint.match(data) != nil {
                return .rateLimited
            }
            return .success(data)
        } catch {
            return .transientFailure
        }
    }

    private func makeFallbackGalleryURL(host: GalleryHost, gallery: Gallery) -> URL? {
        guard !gallery.gid.isEmpty, !gallery.token.isEmpty else { return nil }
        return host.url.appending(path: "g/\(gallery.gid)/\(gallery.token)/")
    }
}

private actor WiFiPathState {
    private var isConnectedOverWiFi = true
    private var monitor: NWPathMonitor?

    func currentIsWiFi() -> Bool {
        if monitor == nil {
            let pathMonitor = NWPathMonitor()
            pathMonitor.pathUpdateHandler = { [weak self] path in
                let allows = !path.usesInterfaceType(.cellular)
                Task {
                    await self?.updateWiFiStatus(allows)
                }
            }
            pathMonitor.start(queue: DispatchQueue(label: "com.ehpanda.classification.wifi"))
            monitor = pathMonitor
            let path = pathMonitor.currentPath
            if path.status == .satisfied {
                isConnectedOverWiFi = !path.usesInterfaceType(.cellular)
            }
        }
        return isConnectedOverWiFi
    }

    private func updateWiFiStatus(_ allows: Bool) {
        isConnectedOverWiFi = allows
    }
}
