//
//  ImageAttachment.swift
//  Agmente
//
//  Image attachment model for including images in prompts.
//

import Foundation
import ImageIO
import SwiftUI
import UIKit

extension Image {
    init(platformImage: UIImage) {
        self.init(uiImage: platformImage)
    }
}

/// Represents an image attachment ready to be sent in a prompt.
struct ImageAttachment: Identifiable, Equatable {
    let id: UUID
    let image: UIImage
    let mimeType: String
    let base64Data: String

    /// Original file size in bytes (before compression).
    let originalSize: Int

    /// Compressed size in bytes (base64 encoded).
    var compressedSize: Int {
        base64Data.count
    }

    /// Human-readable size string.
    var sizeDescription: String {
        ByteCountFormatter.string(fromByteCount: Int64(compressedSize), countStyle: .file)
    }

    /// Creates a thumbnail for preview display.
    func thumbnail(maxSize: CGFloat = 80) -> UIImage {
        let scale = min(maxSize / image.size.width, maxSize / image.size.height, 1.0)
        let newSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)

        UIGraphicsBeginImageContextWithOptions(newSize, false, 0.0)
        image.draw(in: CGRect(origin: .zero, size: newSize))
        let thumbnail = UIGraphicsGetImageFromCurrentImageContext() ?? image
        UIGraphicsEndImageContext()
        return thumbnail
    }

    static func == (lhs: ImageAttachment, rhs: ImageAttachment) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - Image Processing

enum ImageProcessor {
    /// Maximum real-pixel image dimension (width or height) before downscaling.
    static let maxDimension: CGFloat = 1600

    /// JPEG compression quality for all outgoing image attachments.
    static let jpegQuality: CGFloat = 0.8

    /// Maximum number of attachments allowed per prompt.
    static let maxAttachments: Int = 5

    /// Maximum estimated UTF-8 payload bytes allowed before pre-send rejection (12 MB).
    static let maxPromptPayloadBytes: Int = 12 * 1024 * 1024

    /// Fixed JSON-RPC envelope overhead reserved when estimating prompt payload size.
    static let fixedJsonEnvelopeOverheadBytes: Int = 1024

    /// Deterministic pure payload byte estimator for pre-send 12 MB gating.
    static func estimatedPromptPayloadBytes(text: String, images: [ImageAttachment]) -> Int {
        let textBytes = text.utf8.count
        let imagesBytes = images.reduce(0) { $0 + $1.base64Data.utf8.count }
        return textBytes + imagesBytes + fixedJsonEnvelopeOverheadBytes
    }

    /// Background-safe ImageIO entry point that decodes and downscales raw image `Data`
    /// without loading full-resolution bitmaps into memory.
    /// Strictly downscale-only (`> maxDimension` scales proportionally to `<= maxDimension`,
    /// `<= maxDimension` keeps exact real pixel dimensions), normalizes EXIF orientation,
    /// and encodes `@1x` opaque JPEG at `jpegQuality` (0.8).
    static func processImageData(_ data: Data, resize: Bool = true) -> ImageAttachment? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawPixelWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let rawPixelHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let maxRawSide = max(rawPixelWidth, rawPixelHeight)

        let targetMaxPixelSize: Int? = {
            if resize {
                if maxRawSide > 0 {
                    return min(maxRawSide, Int(maxDimension))
                }
                return Int(maxDimension)
            }
            return maxRawSide > 0 ? maxRawSide : nil
        }()

        let decodedCGImage: CGImage?
        if let maxPixelSize = targetMaxPixelSize, maxPixelSize > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            decodedCGImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            decodedCGImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        }

        guard let cgImage = decodedCGImage else {
            return nil
        }

        let pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
        guard pixelSize.width > 0, pixelSize.height > 0 else {
            return nil
        }

        let sourceImage = UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
        let rendered = renderOpaque1x(sourceImage, pixelSize: pixelSize)
        guard let jpegData = rendered.jpegData(compressionQuality: jpegQuality) else {
            return nil
        }

        return ImageAttachment(
            id: UUID(),
            image: rendered,
            mimeType: "image/jpeg",
            base64Data: jpegData.base64EncodedString(),
            originalSize: data.count
        )
    }

    /// Creates an ImageAttachment from a UIImage using real-pixel downscale-only sizing
    /// and `@1x` opaque JPEG `0.8` encoding (consistent with `processImageData`).
    static func processImage(_ image: UIImage, resize: Bool = true) -> ImageAttachment? {
        let pixelSize = orientedPixelSize(of: image)
        guard pixelSize.width > 0, pixelSize.height > 0 else {
            return nil
        }

        let maxSide = max(pixelSize.width, pixelSize.height)
        let targetSize: CGSize
        if resize && maxSide > maxDimension {
            let ratio = maxDimension / maxSide
            targetSize = CGSize(
                width: max(1, (pixelSize.width * ratio).rounded()),
                height: max(1, (pixelSize.height * ratio).rounded())
            )
        } else {
            targetSize = CGSize(
                width: max(1, pixelSize.width.rounded()),
                height: max(1, pixelSize.height.rounded())
            )
        }

        let rendered = renderOpaque1x(image, pixelSize: targetSize)
        guard let jpegData = rendered.jpegData(compressionQuality: jpegQuality) else {
            return nil
        }

        return ImageAttachment(
            id: UUID(),
            image: rendered,
            mimeType: "image/jpeg",
            base64Data: jpegData.base64EncodedString(),
            originalSize: jpegData.count
        )
    }

    private static func orientedPixelSize(of image: UIImage) -> CGSize {
        if let cgImage = image.cgImage {
            switch image.imageOrientation {
            case .left, .leftMirrored, .right, .rightMirrored:
                return CGSize(width: cgImage.height, height: cgImage.width)
            default:
                return CGSize(width: cgImage.width, height: cgImage.height)
            }
        }
        return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    private static func renderOpaque1x(_ image: UIImage, pixelSize: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: pixelSize, format: format)
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: pixelSize))
            image.draw(in: CGRect(origin: .zero, size: pixelSize))
        }
    }
}

// MARK: - ChatMessage Image Storage

/// Lightweight image data for display in chat history (thumbnail only).
struct ChatImageData: Identifiable, Equatable {
    let id: UUID
    let thumbnail: UIImage
    let mimeType: String

    /// Creates a ChatImageData directly from a thumbnail image.
    init(id: UUID = UUID(), thumbnail: UIImage, mimeType: String) {
        self.id = id
        self.thumbnail = thumbnail
        self.mimeType = mimeType
    }

    /// Creates a ChatImageData from an ImageAttachment (for storing in chat history).
    init(from attachment: ImageAttachment) {
        self.id = attachment.id
        self.thumbnail = attachment.thumbnail(maxSize: 200)
        self.mimeType = attachment.mimeType
    }

    /// Decodes a Base64-encoded image payload into a lightweight thumbnail for chat replay.
    static func fromBase64(
        _ base64Data: String,
        mimeType: String? = nil,
        maxSize: CGFloat = 200
    ) -> ChatImageData? {
        let cleaned = base64Data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              let rawData = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters),
              !rawData.isEmpty else {
            return nil
        }

        let thumbnail: UIImage
        if let source = CGImageSourceCreateWithData(rawData as CFData, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(max(1, maxSize)),
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                thumbnail = UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
            } else if let decoded = UIImage(data: rawData) {
                thumbnail = decoded
            } else {
                return nil
            }
        } else if let decoded = UIImage(data: rawData) {
            thumbnail = decoded
        } else {
            return nil
        }

        let resolvedMime = (mimeType?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? mimeType!
            : "image/jpeg"
        return ChatImageData(id: UUID(), thumbnail: thumbnail, mimeType: resolvedMime)
    }

    static func == (lhs: ChatImageData, rhs: ChatImageData) -> Bool {
        lhs.id == rhs.id
    }
}
