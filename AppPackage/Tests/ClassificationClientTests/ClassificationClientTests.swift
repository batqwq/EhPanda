import AppModels
@testable import ClassificationClient
import ComposableArchitecture
import CoreGraphics
import Foundation
import ImageIO
import ParserFeature
import Testing
import UniformTypeIdentifiers

struct ClassificationClientTests {
    private static func makeGallery(
        gid: String = "500",
        token: String = "tok500",
        pageCount: Int = 20
    ) throws -> Gallery {
        let galleryURL = try #require(URL(string: "https://e-hentai.org/g/\(gid)/\(token)/"))
        return Gallery(
            gid: gid,
            token: token,
            title: "Gallery \(gid)",
            rating: 4.5,
            tags: [
                GalleryTag(
                    rawNamespace: "male",
                    contents: [
                        GalleryTag.Content(
                            rawNamespace: "male",
                            text: "males only",
                            isVotedUp: false,
                            isVotedDown: false
                        )
                    ]
                )
            ],
            category: .doujinshi,
            uploader: "uploader",
            pageCount: pageCount,
            postedDate: .distantPast,
            coverURL: nil,
            galleryURL: galleryURL
        )
    }

    private enum PixelPattern {
        case grayscale
        case grayscaleWithCornerWatermark
        case sepiaMonochrome
        case multiColorArt
    }

    private static func makePNGData(
        width: Int = 120,
        height: Int = 160,
        pattern: PixelPattern
    ) throws -> Data {
        let cgImage = try makeCGImage(width: width, height: height, pattern: pattern)
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, cgImage, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private static func makeCGImage(
        width: Int = 120,
        height: Int = 160,
        pattern: PixelPattern
    ) throws -> CGImage {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 255, count: bytesPerRow * height)

        for yCoord in 0..<height {
            for xCoord in 0..<width {
                let offset = yCoord * bytesPerRow + xCoord * 4
                let rByte: UInt8
                let gByte: UInt8
                let bByte: UInt8
                switch pattern {
                case .grayscale:
                    let tone = UInt8(((xCoord + yCoord) % 64) + 140)
                    rByte = tone
                    gByte = tone
                    bByte = tone
                case .grayscaleWithCornerWatermark:
                    if xCoord >= width - 14 && yCoord >= height - 14 {
                        rByte = 220
                        gByte = 30
                        bByte = 30
                    } else {
                        let tone = UInt8(((xCoord * 3 + yCoord) % 50) + 160)
                        rByte = tone
                        gByte = tone
                        bByte = tone
                    }
                case .sepiaMonochrome:
                    let base = ((xCoord + yCoord) % 40) + 180
                    rByte = UInt8(min(255, base + 20))
                    gByte = UInt8(min(255, base + 8))
                    bByte = UInt8(max(0, base - 24))
                case .multiColorArt:
                    if yCoord < height / 3 {
                        rByte = 230
                        gByte = 60
                        bByte = 60
                    } else if yCoord < (2 * height) / 3 {
                        rByte = 50
                        gByte = 190
                        bByte = 70
                    } else {
                        rByte = 55
                        gByte = 90
                        bByte = 230
                    }
                }
                bytes[offset] = rByte
                bytes[offset + 1] = gByte
                bytes[offset + 2] = bByte
                bytes[offset + 3] = 255
            }
        }

        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(
            CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        )
    }

    private static func makePreviewHTML(pages: [(page: Int, url: String)]) -> Data {
        let anchors = pages.map({ entry in
            let style = [
                "width:120px",
                "height:160px",
                "background:transparent url(\(entry.url)) 0px 0px no-repeat"
            ].joined(separator: ";")
            return """
            <a href="https://e-hentai.org/s/tok/\(entry.page)">
              <div title="Page \(entry.page)" style="\(style)"></div>
            </a>
            """
        })
        let body = anchors.joined(separator: "\n")
        return Data("<html><body><div id=\"gdt\">\n\(body)\n</div></body></html>".utf8)
    }

    @Test
    func pixelDetectorHandlesGrayscaleWatermarkSepiaColorAndOutOfBoundsSprite() throws {
        let gray = FullColorPixelDetector.analyze(
            data: try Self.makePNGData(pattern: .grayscale),
            spriteInfo: nil,
            pageIndex: 3
        )
        #expect(gray?.verdict == .grayscale)

        let watermarkGray = FullColorPixelDetector.analyze(
            data: try Self.makePNGData(pattern: .grayscaleWithCornerWatermark),
            spriteInfo: nil,
            pageIndex: 4
        )
        #expect(watermarkGray?.verdict == .grayscale)

        let sepia = FullColorPixelDetector.analyze(
            data: try Self.makePNGData(pattern: .sepiaMonochrome),
            spriteInfo: nil,
            pageIndex: 5
        )
        #expect(sepia?.verdict == .grayscale)

        let multiColor = FullColorPixelDetector.analyze(
            data: try Self.makePNGData(pattern: .multiColorArt),
            spriteInfo: nil,
            pageIndex: 6
        )
        #expect(multiColor?.verdict == .color)

        let sheetURL = try #require(URL(string: "https://ehgt.org/sheet.jpg"))
        let combinedURL = URLUtil.combinedPreviewURL(
            plainURL: sheetURL,
            width: "120",
            height: "160",
            offset: "500"
        )
        let outOfBoundsSprite = try #require(Parser.parsePreviewConfigs(url: combinedURL))
        let oobMetric = FullColorPixelDetector.analyze(
            data: try Self.makePNGData(pattern: .multiColorArt),
            spriteInfo: outOfBoundsSprite,
            pageIndex: 7
        )
        #expect(oobMetric == nil)
    }

    @Test
    func coloredCoverButMonochromeInteriorStillBlocksGallery() async throws {
        let gallery = try Self.makeGallery(gid: "501", pageCount: 10)
        let colorData = try Self.makePNGData(pattern: .multiColorArt)
        let grayData = try Self.makePNGData(pattern: .grayscale)
        let pages = (1...10).map({ page in
            (page: page, url: "https://cdn.example/p\(page).png")
        })
        let htmlData = Self.makePreviewHTML(pages: pages)
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "cls-\(UUID().uuidString)")
        let requestedPaths = LockIsolated<[String]>([])

        let client = ClassificationClient.makeLive(
            diskCache: ClassificationDiskCache(baseDirectory: tempDir),
            transport: { request in
                let path = request.url?.path(percentEncoded: false) ?? ""
                requestedPaths.withValue({ $0.append(path) })
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: nil
                ))
                if path.contains("/g/501/") {
                    return (htmlData, response)
                }
                if path.hasSuffix("/p1.png") || path.hasSuffix("/p2.png") {
                    return (colorData, response)
                }
                return (grayData, response)
            },
            cachedImageLookup: { _ in nil },
            isWiFiConnected: { true },
            accountPartition: { _ in "test-user" },
            sleep: { _ in }
        )

        let result = await client.classifyFullColor([gallery], [:], .ehentai, true, false)

        #expect(result.records["501"]?.verdict == .blockedGrayscale)
        #expect(!requestedPaths.value.contains("/p1.png"))
        #expect(!requestedPaths.value.contains("/p2.png"))
    }

    @Test
    func rateLimitAndBudgetStopWithoutBlockingAsGrayscale() async throws {
        let rateLimitedGallery = try Self.makeGallery(gid: "502", pageCount: 10)
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "cls-rl-\(UUID().uuidString)")

        let rateLimitClient = ClassificationClient.makeLive(
            diskCache: ClassificationDiskCache(baseDirectory: tempDir),
            transport: { request in
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: 429, httpVersion: nil, headerFields: nil
                ))
                return (Data(), response)
            },
            cachedImageLookup: { _ in nil },
            isWiFiConnected: { true },
            accountPartition: { _ in "test-user" },
            sleep: { _ in }
        )

        let rateLimitResult = await rateLimitClient.classifyFullColor(
            [rateLimitedGallery], [:], .ehentai, true, false
        )
        #expect(rateLimitResult.scanStatus == .pausedRateLimited)
        #expect(rateLimitResult.records["502"] == nil)

        let colorData = try Self.makePNGData(pattern: .multiColorArt)
        let grayData = try Self.makePNGData(pattern: .grayscale)
        let galleries = try (1...5).map({ idx in
            try Self.makeGallery(gid: "60\(idx)", pageCount: 10)
        })
        let budgetDir = FileManager.default.temporaryDirectory.appending(path: "cls-b-\(UUID().uuidString)")
        let budgetClient = ClassificationClient.makeLive(
            diskCache: ClassificationDiskCache(baseDirectory: budgetDir),
            transport: { request in
                let url = try #require(request.url)
                let path = url.path(percentEncoded: false)
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: nil
                ))
                if path.contains("/g/") {
                    let pages = (1...10).map({ page in
                        (page: page, url: "https://cdn.example/\(path.hashValue)/p\(page).png")
                    })
                    return (Self.makePreviewHTML(pages: pages), response)
                }
                return (path.hasSuffix("p3.png") ? grayData : colorData, response)
            },
            cachedImageLookup: { _ in nil },
            isWiFiConnected: { true },
            accountPartition: { _ in "test-user" },
            sleep: { _ in }
        )

        let budgetResult = await budgetClient.classifyFullColor(galleries, [:], .ehentai, true, false)
        #expect(budgetResult.scanStatus == .pausedBudget)
    }

    @Test
    func wifiOnlyCellularPausesAndDiskCacheHonorsTTLLogoutClear() async throws {
        let gallery = try Self.makeGallery(gid: "700", pageCount: 10)
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "cls-wifi-\(UUID().uuidString)")
        let diskCache = ClassificationDiskCache(baseDirectory: tempDir)
        let clockDate = LockIsolated(Date(timeIntervalSince1970: 1_000_000))

        let client = ClassificationClient.makeLive(
            diskCache: diskCache,
            transport: { _ in Issue.record("Transport must not run on cellular pause"); throw AppError.unknown },
            cachedImageLookup: { _ in nil },
            isWiFiConnected: { false },
            accountPartition: { _ in "acct-a" },
            sleep: { _ in },
            now: { clockDate.value }
        )

        let cellularResult = await client.classifyFullColor([gallery], [:], .ehentai, true, false)
        #expect(cellularResult.scanStatus == .pausedWiFiOnly)

        let record = GalleryClassificationRecord(
            gid: gallery.gid,
            versionDigest: FullColorSamplingPlan.versionDigest(for: gallery),
            verdict: .passedByPixels,
            updatedDate: clockDate.value
        )
        await diskCache.upsert(
            records: [gallery.gid: record],
            host: .ehentai,
            accountPartition: "acct-a",
            now: clockDate.value
        )
        let fresh = await client.cachedRecords(.ehentai, [gallery.gid])
        #expect(fresh[gallery.gid]?.verdict == .passedByPixels)

        clockDate.withValue({ $0 = $0.addingTimeInterval(GalleryClassificationRecord.defaultTTL + 60) })
        let expired = await client.cachedRecords(.ehentai, [gallery.gid])
        #expect(expired.isEmpty)

        await diskCache.upsert(
            records: [gallery.gid: record],
            host: .ehentai,
            accountPartition: "acct-a",
            now: Date(timeIntervalSince1970: 1_000_000)
        )
        await client.clearCache()
        let cleared = await diskCache.loadRecords(
            host: .ehentai,
            accountPartition: "acct-a",
            now: Date(timeIntervalSince1970: 1_000_100)
        )
        #expect(cleared.isEmpty)
    }
}
