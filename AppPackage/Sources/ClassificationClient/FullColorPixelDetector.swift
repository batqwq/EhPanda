public import AppModels
public import CoreGraphics
public import Foundation
import ImageIO
public import ParserFeature
import UIKit

public enum FullColorPixelDetector {
    private static let maxEdgeLength = 256
    private static let minimumCropDimension: CGFloat = 8
    private static let borderTrimRatio: CGFloat = 0.05
    private static let chromaThreshold: Double = 18.0
    private static let relativeChromaThreshold: Double = 14.0
    private static let minimumActiveCellPixels = 16
    private static let minimumActiveCellRatio: Double = 0.06

    public static func decodeCGImage(from data: Data) -> CGImage? {
        guard ImagePlaceholderFingerprint.match(data) == nil else {
            return nil
        }
        let cfData = data as CFData
        if let source = CGImageSourceCreateWithData(cfData, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return image
        }
        return UIImage(data: data)?.cgImage
    }

    public static func cropPreviewSprite(
        cgImage: CGImage,
        offset: CGSize,
        size: CGSize
    ) -> CGImage? {
        let imageWidth = CGFloat(cgImage.width)
        let imageHeight = CGFloat(cgImage.height)
        guard offset.width >= 0,
              offset.height >= 0,
              size.width >= minimumCropDimension,
              size.height >= minimumCropDimension
        else {
            return nil
        }

        let cropRect = CGRect(
            x: floor(offset.width),
            y: floor(offset.height),
            width: floor(size.width),
            height: floor(size.height)
        )
        guard cropRect.width >= minimumCropDimension,
              cropRect.height >= minimumCropDimension,
              cropRect.maxX <= imageWidth,
              cropRect.maxY <= imageHeight
        else {
            return nil
        }
        return cgImage.cropping(to: cropRect)
    }

    public static func analyze(
        data: Data,
        spriteInfo: Parser.PreviewConfigInfo?,
        pageIndex: Int
    ) -> FullColorSampleMetrics? {
        guard let decoded = decodeCGImage(from: data) else {
            return nil
        }
        let targetImage: CGImage
        if let spriteInfo {
            guard let cropped = cropPreviewSprite(
                cgImage: decoded,
                offset: spriteInfo.offset,
                size: spriteInfo.size
            ) else {
                // Out-of-bounds sprite crops must never fall back to the full sprite sheet.
                return nil
            }
            targetImage = cropped
        } else {
            targetImage = decoded
        }
        return analyze(cgImage: targetImage, pageIndex: pageIndex)
    }

    public static func analyze(cgImage: CGImage, pageIndex: Int) -> FullColorSampleMetrics? {
        let trimmedImage = trimOuterBorder(from: cgImage) ?? cgImage
        guard let rgba = rasterizeSRGB(trimmedImage) else {
            return nil
        }
        return evaluatePixels(
            bytes: rgba.bytes,
            width: rgba.width,
            height: rgba.height,
            pageIndex: pageIndex
        )
    }

    private static func trimOuterBorder(from cgImage: CGImage) -> CGImage? {
        let width = cgImage.width
        let height = cgImage.height
        guard width >= 40, height >= 40 else { return cgImage }
        let insetX = Int(floor(CGFloat(width) * borderTrimRatio))
        let insetY = Int(floor(CGFloat(height) * borderTrimRatio))
        let croppedRect = CGRect(
            x: insetX,
            y: insetY,
            width: max(8, width - insetX * 2),
            height: max(8, height - insetY * 2)
        )
        return cgImage.cropping(to: croppedRect)
    }

    private struct RasterizedImage {
        let bytes: [UInt8]
        let width: Int
        let height: Int
    }

    private struct LabColor {
        let lightness: Double
        let axisA: Double
        let axisB: Double
    }

    private static func rasterizeSRGB(_ cgImage: CGImage) -> RasterizedImage? {
        let sourceWidth = cgImage.width
        let sourceHeight = cgImage.height
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }

        let scale = min(1.0, Double(maxEdgeLength) / Double(max(sourceWidth, sourceHeight)))
        let targetWidth = max(1, Int(round(Double(sourceWidth) * scale)))
        let targetHeight = max(1, Int(round(Double(sourceHeight) * scale)))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let bytesPerRow = targetWidth * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * targetHeight)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        let drawn = bytes.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: targetWidth,
                      height: targetHeight,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  )
            else {
                return false
            }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
            return true
        }
        guard drawn else { return nil }
        return RasterizedImage(bytes: bytes, width: targetWidth, height: targetHeight)
    }

    private static func evaluatePixels(
        bytes: [UInt8],
        width: Int,
        height: Int,
        pageIndex: Int
    ) -> FullColorSampleMetrics? {
        let totalPixels = width * height
        guard totalPixels > 0, bytes.count >= totalPixels * 4 else {
            return nil
        }

        var labValues = [LabColor]()
        labValues.reserveCapacity(totalPixels)

        var brightSamples = [(axisA: Double, axisB: Double)]()
        brightSamples.reserveCapacity(totalPixels / 4)

        var opaqueCount = 0
        var sumA = 0.0
        var sumB = 0.0

        bytes.withUnsafeBytes { rawBuffer in
            let ptr = rawBuffer.bindMemory(to: UInt8.self)
            var byteOffset = 0
            for _ in 0..<totalPixels {
                let redByte = ptr.load(fromByteOffset: byteOffset, as: UInt8.self)
                let greenByte = ptr.load(fromByteOffset: byteOffset + 1, as: UInt8.self)
                let blueByte = ptr.load(fromByteOffset: byteOffset + 2, as: UInt8.self)
                let alphaByte = ptr.load(fromByteOffset: byteOffset + 3, as: UInt8.self)
                byteOffset += 4

                let lab: LabColor
                if alphaByte > 16 {
                    opaqueCount += 1
                    let alpha = Double(alphaByte) / 255.0
                    let red = min(1.0, (Double(redByte) / 255.0) / alpha)
                    let green = min(1.0, (Double(greenByte) / 255.0) / alpha)
                    let blue = min(1.0, (Double(blueByte) / 255.0) / alpha)
                    lab = srgbToLab(red: red, green: green, blue: blue)
                    sumA += lab.axisA
                    sumB += lab.axisB
                    if lab.lightness >= 65.0 {
                        brightSamples.append((axisA: lab.axisA, axisB: lab.axisB))
                    }
                } else {
                    lab = LabColor(lightness: 100.0, axisA: 0.0, axisB: 0.0)
                }
                labValues.append(lab)
            }
        }

        guard opaqueCount > 0 else {
            return FullColorSampleMetrics(
                pageIndex: pageIndex,
                verdict: .grayscale,
                meanChroma: 0,
                coloredRatio: 0,
                activeGridCells: 0
            )
        }

        let referenceTint = estimatePaperTint(
            brightSamples: brightSamples,
            totalOpaqueCount: opaqueCount
        )

        var cellTotal = [Int](repeating: 0, count: 16)
        var cellColored = [Int](repeating: 0, count: 16)
        var coloredCount = 0
        var chromaSum = 0.0
        var hueBins = [Int](repeating: 0, count: 12)

        for (pixelIndex, lab) in labValues.enumerated() {
            let yCoord = pixelIndex / width
            let xCoord = pixelIndex % width
            let gridCol = min(3, (xCoord * 4) / width)
            let gridRow = min(3, (yCoord * 4) / height)
            let cellIndex = gridRow * 4 + gridCol

            let absoluteChroma = hypot(lab.axisA, lab.axisB)
            let relA = lab.axisA - referenceTint.axisA
            let relB = lab.axisB - referenceTint.axisB
            let relativeChroma = hypot(relA, relB)

            chromaSum += relativeChroma
            cellTotal[cellIndex] += 1

            if absoluteChroma > chromaThreshold && relativeChroma > relativeChromaThreshold {
                coloredCount += 1
                cellColored[cellIndex] += 1

                let angle = atan2(relB, relA)
                let normalizedAngle = angle < 0 ? (angle + 2.0 * .pi) : angle
                let bin = min(11, Int(normalizedAngle / (2.0 * .pi / 12.0)))
                hueBins[bin] += 1
            }
        }

        let meanChroma = chromaSum / Double(opaqueCount)
        let coloredRatio = Double(coloredCount) / Double(opaqueCount)

        var activeGridCells = 0
        for (colored, total) in zip(cellColored, cellTotal) where total > 0 {
            let ratio = Double(colored) / Double(total)
            if colored >= minimumActiveCellPixels && ratio >= minimumActiveCellRatio {
                activeGridCells += 1
            }
        }

        // Detect uniform sepia / warm aged monochrome where virtually all colored pixels fall
        // into a single warm sector with low relative chroma variance.
        let meanAbsA = sumA / Double(opaqueCount)
        let meanAbsB = sumB / Double(opaqueCount)
        let activeHueSectors = hueBins.filter({ $0 > max(10, coloredCount / 25) }).count
        let isUniformWarmTint = meanAbsA > 1.0 && meanAbsB > 8.0 && activeHueSectors <= 1 && coloredRatio < 0.25

        let verdict: FullColorPageVerdict
        if isUniformWarmTint {
            verdict = .grayscale
        } else if (coloredRatio >= 0.08 && activeGridCells >= 4)
                    || (coloredRatio >= 0.22 && activeGridCells >= 3) {
            verdict = .color
        } else if coloredRatio < 0.03 || (activeGridCells <= 2 && coloredRatio < 0.12) {
            verdict = .grayscale
        } else {
            verdict = .uncertain
        }

        return FullColorSampleMetrics(
            pageIndex: pageIndex,
            verdict: verdict,
            meanChroma: meanChroma,
            coloredRatio: coloredRatio,
            activeGridCells: activeGridCells
        )
    }

    private static func estimatePaperTint(
        brightSamples: [(axisA: Double, axisB: Double)],
        totalOpaqueCount: Int
    ) -> (axisA: Double, axisB: Double) {
        guard brightSamples.count >= max(16, totalOpaqueCount / 6) else {
            return (axisA: 0, axisB: 0)
        }
        let sortedA = brightSamples.map(\.axisA).sorted()
        let sortedB = brightSamples.map(\.axisB).sorted()
        let midIndex = sortedA.count / 2
        let medA = sortedA.dropFirst(midIndex).first ?? 0
        let medB = sortedB.dropFirst(midIndex).first ?? 0
        let medChroma = hypot(medA, medB)
        guard medChroma <= 30.0 else {
            return (axisA: 0, axisB: 0)
        }

        // Only subtract paper tint if bright background pixels cluster around a consistent tint.
        var deviationSum = 0.0
        for sample in brightSamples {
            deviationSum += hypot(sample.axisA - medA, sample.axisB - medB)
        }
        let meanDeviation = deviationSum / Double(brightSamples.count)
        guard meanDeviation <= 12.0 else {
            return (axisA: 0, axisB: 0)
        }
        return (axisA: medA, axisB: medB)
    }

    private static func srgbToLab(red: Double, green: Double, blue: Double) -> LabColor {
        func linearize(_ channel: Double) -> Double {
            if channel <= 0.04045 {
                return channel / 12.92
            }
            return pow((channel + 0.055) / 1.055, 2.4)
        }

        let linearRed = linearize(red)
        let linearGreen = linearize(green)
        let linearBlue = linearize(blue)

        // sRGB D65 -> XYZ (normalized by D65 white point)
        let xyzX = (0.4124564 * linearRed + 0.3575761 * linearGreen + 0.1804375 * linearBlue) / 0.95047
        let xyzY = (0.2126729 * linearRed + 0.7151522 * linearGreen + 0.0721750 * linearBlue) / 1.00000
        let xyzZ = (0.0193339 * linearRed + 0.1191920 * linearGreen + 0.9503041 * linearBlue) / 1.08883

        func labTransform(_ value: Double) -> Double {
            let threshold = 216.0 / 24389.0
            if value > threshold {
                return cbrt(value)
            }
            return (841.0 / 108.0) * value + (4.0 / 29.0)
        }

        let labX = labTransform(xyzX)
        let labY = labTransform(xyzY)
        let labZ = labTransform(xyzZ)

        let lightness = max(0.0, 116.0 * labY - 16.0)
        let axisA = 500.0 * (labX - labY)
        let axisB = 200.0 * (labY - labZ)
        return LabColor(lightness: lightness, axisA: axisA, axisB: axisB)
    }
}
