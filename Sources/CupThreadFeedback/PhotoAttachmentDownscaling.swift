import Foundation
import ImageIO
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

extension PhotoAttachmentHelper {
    /// A photo normalized for the upload API: final bytes plus the MIME type
    /// and file extension detected from those bytes.
    struct PreparedPhoto: Sendable {
        /// The upload-ready image bytes.
        let data: Data
        /// MIME type of `data` (for example `image/jpeg`).
        let mimeType: String
        /// File extension for `data` without a leading dot (for example `jpg`).
        let fileExtension: String
    }

    /// Re-encodes image bytes as a downscaled JPEG that fits within `limit`.
    ///
    /// The bitmap is decoded with its longest edge capped at `maxDimension`
    /// (orientation-corrected), so an oversized panorama or ProRAW shot never
    /// materializes at full resolution. The JPEG encode quality steps down
    /// from 0.8 (through 0.6 and 0.4) until the output fits. The fresh encode
    /// also drops any embedded EXIF/GPS metadata.
    ///
    /// - Parameters:
    ///   - data: The raw image bytes, typically an oversized photo.
    ///   - limit: Maximum allowed size in bytes for the returned data.
    ///   - maxDimension: Cap for the longest pixel edge of the decoded bitmap. Zero, negative, NaN, or infinite values are refused rather than decoding unconstrained (PERF-6).
    /// - Returns: JPEG bytes no larger than `limit`, or `nil` when the data
    ///   cannot be decoded as an image or still exceeds `limit` at the lowest
    ///   quality.
    public static func downscaledImageData(
        _ data: Data,
        limit: Int,
        maxDimension: CGFloat = 4096
    ) -> Data? {
        // An invalid cap would be forwarded into
        // `kCGImageSourceThumbnailMaxPixelSize` and decode at native
        // resolution (issue #658) — refuse it instead.
        guard maxDimension.isFinite, maxDimension > 0 else { return nil }
        guard !data.isEmpty, limit > 0,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else {
            return nil
        }
        let decodeOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceShouldCache: false
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, decodeOptions as CFDictionary) else {
            return nil
        }
        for quality in [0.8, 0.6, 0.4] {
            guard let encoded = jpegData(from: image, quality: quality) else {
                return nil
            }
            if encoded.count <= limit {
                return encoded
            }
        }
        return nil
    }

    /// Runs the composer-side preparation pipeline over picked photo bytes:
    /// oversized photos are downscaled to fit `limit`, SVG is rejected
    /// locally, sensitive metadata is optionally stripped, HEIC/HEIF and
    /// unrecognized containers are transcoded to JPEG, a transcode that
    /// inflates the bytes back over `limit` gets a downscale attempt too,
    /// and the final bytes are validated against `limit`.
    ///
    /// The function is nonisolated async, so under Swift 6 executor semantics
    /// the CPU-bound ImageIO decode and encode passes run on the global
    /// concurrent executor even when awaited from the MainActor — selecting a
    /// photo never blocks the UI thread (#79).
    ///
    /// A fresh re-encode (downscale or JPEG transcode) drops all embedded
    /// metadata by construction, so when one runs the separate strip pass is
    /// skipped and the photo pays a single decode+encode instead of two.
    ///
    /// Under-limit images in formats the upload API accepts as-is pass
    /// through byte-identical when `stripSensitiveMetadata` is `false`.
    ///
    /// The strip pass preserves pixels instead of downscaling, so `maxDimension`
    /// does not cap it; ``PhotoAttachmentHelper/maxDecodedPixelCount`` does, and
    /// an image above that bound fails with
    /// ``AttachmentValidationError/unprocessableImage``.
    ///
    /// - Parameters:
    ///   - data: The raw image bytes from the photo picker.
    ///   - limit: Maximum allowed upload size in bytes.
    ///   - stripSensitiveMetadata: Whether to re-encode and strip EXIF/GPS metadata.
    ///   - maxDimension: Cap for the longest pixel edge of decoded bitmaps during downscaling or transcoding. `nil` — or any unusable value (zero, negative, NaN, infinite) — selects the default cap (`4096`): no pass in this pipeline decodes unconstrained.
    /// - Returns: The prepared photo ready for upload.
    /// - Throws: ``AttachmentValidationError/unsupportedType`` for SVG or,
    ///   when `stripSensitiveMetadata` is `false`, for undecodable bytes;
    ///   ``AttachmentValidationError/oversized(size:limit:)`` when no
    ///   downscale can fit the bytes under `limit`; and
    ///   ``AttachmentValidationError/unprocessableImage`` when stripping is
    ///   enabled and the bytes cannot be decoded or re-encoded.
    nonisolated static func prepareForUpload(
        _ data: Data,
        limit: Int,
        stripSensitiveMetadata: Bool,
        maxDimension: CGFloat? = 4096
    ) async throws -> PreparedPhoto {
        var data = data

        // Normalize the cap once (PERF-6): a caller's explicit `nil` means
        // "the default cap" for every decode below, so the transcode and the
        // post-transcode downscale stay bounded. An explicit but unusable
        // cap — zero, negative, NaN, or infinite — falls back to the same
        // default instead of decoding unconstrained (issue #658). Only
        // `jpegRepresentationResampled(from:maxDimension:)` documents `nil` as
        // unconstrained, and this pipeline never forwards `nil` to it.
        let requestedMaxDimension = maxDimension ?? 4096
        let effectiveMaxDimension = requestedMaxDimension.isFinite && requestedMaxDimension > 0
            ? requestedMaxDimension
            : 4096

        if looksLikeSVG(data) {
            throw AttachmentValidationError.unsupportedType
        }

        // Oversized photos get one automatic downscale/re-encode attempt (#52)
        // before the hard size limit turns them away; under-limit bytes are
        // never recompressed here.
        var reencoded = false
        if data.count > limit {
            guard let downscaled = downscaledImageData(data, limit: limit, maxDimension: effectiveMaxDimension) else {
                throw AttachmentValidationError.oversized(size: data.count, limit: limit)
            }
            data = downscaled
            reencoded = true
        }

        // The upload API verifies magic bytes and accepts PNG, JPEG, WebP,
        // and GIF only — transcode HEIC/HEIF (the iPhone photo default) and
        // anything it cannot verify.
        let needsTranscode = requiresJPEGTranscode(data)

        // Skip the strip pass when a fresh re-encode runs anyway: the
        // downscale or JPEG transcode output carries no metadata, so
        // stripping first would pay a second full decode+encode for nothing (#79).
        if stripSensitiveMetadata && !reencoded && !needsTranscode {
            guard let sanitized = strippingSensitiveMetadata(from: data) else {
                throw AttachmentValidationError.unprocessableImage
            }
            data = sanitized
        }

        if needsTranscode {
            guard let jpeg = jpegRepresentationResampled(from: data, maxDimension: effectiveMaxDimension) else {
                // Undecodable bytes: keep the pre-#79 error mapping, where
                // the strip pass surfaced `unprocessableImage` when stripping
                // was enabled and the transcode `unsupportedType` when not.
                throw stripSensitiveMetadata
                    ? AttachmentValidationError.unprocessableImage
                    : AttachmentValidationError.unsupportedType
            }
            data = jpeg
        }

        // The JPEG transcode can inflate the bytes past `limit` (#52, BUG-6):
        // HEIC is far more compact than the quality-0.9 JPEG re-encode, so a
        // photo that arrived under the limit may no longer fit after
        // transcoding. Give those a downscale attempt too, instead of letting
        // the size validation deterministically reject a savable photo. The
        // fresh encode drops metadata by construction, so no strip pass is
        // needed after it.
        if data.count > limit {
            guard let downscaled = downscaledImageData(data, limit: limit, maxDimension: effectiveMaxDimension) else {
                throw AttachmentValidationError.oversized(size: data.count, limit: limit)
            }
            data = downscaled
        }

        try validateAttachmentSize(data.count, limit: limit)

        let format = detectImageFormat(from: data)
        return PreparedPhoto(data: data, mimeType: format.mimeType, fileExtension: format.fileExtension)
    }

    private static func jpegData(from image: CGImage, quality: Double) -> Data? {
        let outputData = NSMutableData()
        #if canImport(UniformTypeIdentifiers)
        let jpegType = UTType.jpeg.identifier as CFString
        #else
        let jpegType = "public.jpeg" as CFString
        #endif
        guard let destination = CGImageDestinationCreateWithData(outputData as CFMutableData, jpegType, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return outputData as Data
    }
}
