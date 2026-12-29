//
//  StretchyHeader.swift
//  Sora
//
//  Created by Francesco on 07/08/25.
//

import SwiftUI
import Kingfisher
#if canImport(UIKit)
import UIKit
import CoreImage
#endif

private enum StretchyHeaderAmbientColorCache {
    static let values = NSCache<NSString, UIColor>()
}

#if canImport(UIKit)
/// Pre-blurred copy of the hero artwork, rendered once per URL and
/// cached. The detail hero's lower part fades through this static
/// blurred layer (masked by a gradient) instead of a live blur pass
/// running on every scroll frame.
private enum StretchyHeaderBlurCache {
    static let values = NSCache<NSString, UIImage>()
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    static func blurredImage(from image: UIImage) -> UIImage? {
        // Downscale first: the blur destroys detail anyway, and a small
        // texture is cheap to composite while scrolling.
        let targetWidth: CGFloat = 96
        guard image.size.width > 1, image.size.height > 1 else { return nil }
        let scale = targetWidth / image.size.width
        let targetSize = CGSize(
            width: targetWidth,
            height: max(1, (image.size.height * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let small = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let ciImage = CIImage(image: small) else { return nil }
        let saturated = ciImage.applyingFilter(
            "CIColorControls",
            parameters: [kCIInputSaturationKey: 1.12]
        )
        let blurred = saturated
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 16])
            .cropped(to: saturated.extent)
        guard let cgImage = context.createCGImage(blurred, from: saturated.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
#endif

struct ResilientArtworkImage<Placeholder: View>: View {
    let urls: [String]
    let decodeSize: CGSize
    let contentMode: SwiftUI.ContentMode
    private let placeholder: () -> Placeholder
    private let onImageLoaded: ((Color) -> Void)?
    private let onImageURLLoaded: ((String) -> Void)?
    @State private var failedURLs: Set<String> = []

    init(
        urls: [String],
        decodeSize: CGSize,
        contentMode: SwiftUI.ContentMode = .fill,
        onImageLoaded: ((Color) -> Void)? = nil,
        onImageURLLoaded: ((String) -> Void)? = nil,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.urls = urls
        self.decodeSize = decodeSize
        self.contentMode = contentMode
        self.onImageLoaded = onImageLoaded
        self.onImageURLLoaded = onImageURLLoaded
        self.placeholder = placeholder
    }

    private var currentURL: String? {
        urls.first { value in
            guard !failedURLs.contains(value),
                  let url = URL(string: value),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil else { return false }
            return true
        }
    }

    var body: some View {
        Group {
            if let imageURL = currentURL {
                KFImage(URL(string: imageURL))
                    .setProcessor(DownsamplingImageProcessor(size: decodeSize))
                    .placeholder { placeholder() }
#if canImport(UIKit)
                    .onSuccess { result in
                        guard currentURL == imageURL else { return }
                        onImageLoaded?(Color.ambientColor(from: result.image))
                        onImageURLLoaded?(imageURL)
                    }
#endif
                    .onFailure { _ in
                        guard currentURL == imageURL else { return }
                        failedURLs.insert(imageURL)
                    }
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .onChangeComp(of: urls) { _, _ in failedURLs.removeAll() }
    }
}

struct StretchyHeaderView: View {
    let backdropURL: String?
    /// Fast low-resolution preview (w780) rendered under the hero
    /// while the Full/Ultra HD original downloads, then covered by it.
    var previewBackdropURL: String? = nil
    let isMovie: Bool
    let headerHeight: CGFloat
    let minHeaderHeight: CGFloat
    let onAmbientColorExtracted: ((Color) -> Void)?
    var imageDecodeSize: CGSize? = nil
    var placeholderColor: Color = Color.gray.opacity(0.3)
    var fallbackImageURLs: [String] = []
    var preservesArtworkComposition: Bool = false
    var artworkScaleX: CGFloat = 1.0
    var artworkScaleY: CGFloat = 1.0
    // Fade the image edge into its extracted ambient colour. Landscape
    // detail supplies a longer fade that reaches the same opacity as the
    // extended hero-bleed background.
    var showsBottomFade: Bool = true
    var bottomFadeHeight: CGFloat = 100
    var bottomFadeEndOpacity: Double = 0.6
    var bottomFadeColor: Color? = nil
    // Detail pages measure stretching relative to their ScrollView so the
    // safe-area origin and initial rotation layout do not shift the artwork.
    var scrollCoordinateSpaceName: String? = nil
    /// Blurred tail extending BELOW the hero frame as a non-layout
    /// overlay, alpha-masked to transparent over the page backdrop.
    /// Zero keeps the legacy in-frame lower fade only.
    var bottomBlurTailHeight: CGFloat = 0

    @ObservedObject private var theme = LunaTheme.shared
    @State private var localAmbientColor: Color = Color.black
    @State private var failedImageURLs: Set<String> = []
#if canImport(UIKit)
    // Keep the last successfully decoded hero visible while a replacement
    // backdrop is loading. This prevents a one-frame placeholder flash when
    // detail metadata upgrades the initial catalogue artwork URL.
    @State private var lastLoadedBackdrop: UIImage?
    @State private var blurredBackdrop: UIImage?
#endif

    private var imageCandidates: [String] {
        var seen: Set<String> = []
        return ([backdropURL].compactMap { $0 } + fallbackImageURLs).filter { value in
            guard let url = URL(string: value),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil else { return false }
            return seen.insert(value).inserted
        }
    }

    private var resolvedBackdropURL: String? {
        imageCandidates.first { !failedImageURLs.contains($0) }
    }

    private var resolvedImageDecodeSize: CGSize {
        imageDecodeSize ?? CGSize(
            width: max(LunaViewport.bounds.width * LunaViewport.scale, 1),
            height: max(headerHeight * LunaViewport.scale, 1)
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let frame = scrollCoordinateSpaceName.map {
                geometry.frame(in: .named($0))
            } ?? geometry.frame(in: .global)
            let deltaY = frame.minY
            let artworkWidth = max(geometry.size.width, LunaViewport.bounds.width)
            let height = headerHeight + max(0, deltaY)
            // Overscroll only: grow the artwork and shift it up by the
            // same amount so its top edge stays pinned to the screen
            // top. At rest and while scrolling up this is zero and the
            // hero travels naturally with the content.
            let offsetY = min(0, -deltaY)
            let offsetX = scrollCoordinateSpaceName == nil ? 0 : -frame.minX
            let tail = max(bottomBlurTailHeight, 0)

            // The sharp artwork is the only layout-defining layer and
            // is anchored to the top edge, full-bleed, with NO ambient
            // rectangle or wash above/behind it. Previously the
            // blurred tail was a sibling taller than the hero, which
            // expanded this stack and pushed the sharp artwork down,
            // leaving a dark empty gap at the top (video 2026-12-29).
            ZStack(alignment: .top) {
                sharpArtwork(width: artworkWidth, height: height)

#if canImport(UIKit)
                // Colour-bleed blur ONLY in the lower part: the same
                // artwork geometry as the sharp layer (so nothing is
                // offset or duplicated), masked completely clear until
                // 70% of the hero, then cross-fading in over the sharp
                // image's own alpha fade. The upper 70% stays sharp
                // with no blur and no colour wash.
                if let blurredBackdrop, tail > 0 {
                    Image(uiImage: blurredBackdrop)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: artworkWidth, height: height, alignment: .top)
                        .scaleEffect(
                            x: max(0.5, min(2.0, artworkScaleX)),
                            y: max(0.5, min(2.0, artworkScaleY)),
                            anchor: .top
                        )
                        .mask {
                            LinearGradient(
                                gradient: Gradient(stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .clear, location: 0.70),
                                    .init(color: .black.opacity(0.45), location: 0.82),
                                    .init(color: .black.opacity(0.90), location: 0.94),
                                    .init(color: .black, location: 1.0)
                                ]),
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
#endif

                if showsBottomFade && tail <= 0 {
                    let endOpacity = min(max(bottomFadeEndOpacity, 0), 1)
                    let fadeColor = theme.usesKitsuneTheme ? KitsuneVisualTheme.kitsune.background : (bottomFadeColor ?? localAmbientColor)
                    LinearGradient(
                        gradient: Gradient(stops: [
                            .init(color: fadeColor.opacity(0.0), location: 0.0),
                            .init(color: fadeColor.opacity(endOpacity * 0.5), location: 0.7),
                            .init(color: fadeColor.opacity(endOpacity), location: 1.0)
                        ]),
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: max(bottomFadeHeight, 0))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .allowsHitTesting(false)
                }
            }
            .frame(width: artworkWidth, height: height, alignment: .top)
            .clipped()
            // Alpha-fade only the lowest quarter into the backdrop /
            // colour bleed behind. With a tail, the bottom edge keeps
            // 45% alpha so it meets the tail's top alpha exactly and
            // there is no seam; without a tail it fades to clear.
            .mask {
                LinearGradient(
                    gradient: Gradient(stops: [
                        .init(color: .black, location: 0.0),
                        .init(color: .black, location: 0.75),
                        .init(color: .black.opacity(0.85), location: 0.90),
                        .init(color: .black.opacity(tail > 0 ? 0.45 : 0.0), location: 1.0)
                    ]),
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            // Blurred tail below the hero as an OVERLAY: it does not
            // participate in layout, so it can never push the sharp
            // artwork away from the top edge. It shows the bottom
            // slice of the same blurred artwork MIRRORED vertically,
            // starting at the hero edge's 45% alpha and fading to
            // clear over the backdrop behind the synopsis/episodes.
            // Mirroring is what makes the seam invisible: the tail's
            // first row is the artwork's bottom row, exactly the row
            // the hero ends on. Unmirrored, the slice's first row was
            // the row `tail` points above the bottom, so the colour
            // stepped at the seam and drew a horizontal line below
            // the ratings (and repeated that slice right-reading as
            // ghost artwork/text). Mirrored + pre-blurred + fading,
            // no readable ghost survives.
            .overlay(alignment: .bottom) {
#if canImport(UIKit)
                if let blurredBackdrop, tail > 0 {
                    Image(uiImage: blurredBackdrop)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: artworkWidth, height: height, alignment: .top)
                        .scaleEffect(
                            x: max(0.5, min(2.0, artworkScaleX)),
                            y: max(0.5, min(2.0, artworkScaleY)),
                            anchor: .top
                        )
                        .frame(width: artworkWidth, height: tail, alignment: .bottom)
                        .clipped()
                        // Mirror the clipped bottom slice so its top
                        // row is the artwork's bottom row (see above).
                        // Applied before the mask so the alpha fade
                        // itself is not flipped.
                        .scaleEffect(x: 1, y: -1, anchor: .center)
                        .mask {
                            LinearGradient(
                                gradient: Gradient(stops: [
                                    // Cosine-sampled decay: slope
                                    // eases in at the seam and out
                                    // to clear, no kink at either end.
                                    .init(color: .black.opacity(0.45), location: 0.0),
                                    .init(color: .black.opacity(0.435), location: 0.15),
                                    .init(color: .black.opacity(0.36), location: 0.38),
                                    .init(color: .black.opacity(0.23), location: 0.62),
                                    .init(color: .black.opacity(0.08), location: 0.85),
                                    .init(color: .clear, location: 1.0)
                                ]),
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                        .offset(y: tail)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
#endif
            }
            .offset(x: offsetX, y: offsetY)
        }
        .frame(height: headerHeight)
        .onChangeComp(of: imageCandidates) { _, _ in
            failedImageURLs.removeAll()
#if canImport(UIKit)
            restoreCachedBlurredBackdrop()
#endif
        }
#if canImport(UIKit)
        .onAppear { restoreCachedBlurredBackdrop() }
#endif
    }

    /// Sharp hero artwork, top-anchored and full-bleed. The w780
    /// preview sits under the Full/Ultra HD original in the exact
    /// same frame; no ambient/blur layer is drawn over the top.
    @ViewBuilder
    private func sharpArtwork(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .top) {
            if let previewBackdropURL,
               previewBackdropURL != resolvedBackdropURL,
               let previewURL = URL(string: previewBackdropURL) {
                KFImage(previewURL)
                    .setProcessor(DownsamplingImageProcessor(size: resolvedImageDecodeSize))
                    .onSuccess { result in
#if canImport(UIKit)
                        if blurredBackdrop == nil {
                            prepareBlurredBackdrop(from: result.image, url: previewBackdropURL)
                        }
#endif
                    }
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height, alignment: .top)
                    .scaleEffect(
                        x: max(0.5, min(2.0, artworkScaleX)),
                        y: max(0.5, min(2.0, artworkScaleY)),
                        anchor: .top
                    )
                    .allowsHitTesting(false)
            }
            if let imageURL = resolvedBackdropURL {
                KFImage(URL(string: imageURL))
                    .setProcessor(DownsamplingImageProcessor(size: resolvedImageDecodeSize))
                    .placeholder {
#if canImport(UIKit)
                        if let lastLoadedBackdrop {
                            Image(uiImage: lastLoadedBackdrop)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: width, height: height, alignment: .top)
                        } else if previewBackdropURL != nil {
                            // Preview underneath stays visible
                            // until the original is decoded.
                            Color.clear
                        } else {
                            Rectangle().fill(placeholderColor)
                        }
#else
                        Rectangle().fill(placeholderColor)
#endif
                    }
                    .onSuccess { result in
                        guard resolvedBackdropURL == imageURL else { return }
#if canImport(UIKit)
                        lastLoadedBackdrop = result.image
                        prepareBlurredBackdrop(from: result.image, url: imageURL)
#endif
                        updateAmbientColor(from: result.image, url: imageURL)
                    }
                    .onFailure { _ in
                        guard resolvedBackdropURL == imageURL else { return }
                        failedImageURLs.insert(imageURL)
                    }
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height, alignment: .top)
                    .scaleEffect(
                        x: max(0.5, min(2.0, artworkScaleX)),
                        y: max(0.5, min(2.0, artworkScaleY)),
                        anchor: .top
                    )
            } else if previewBackdropURL == nil {
                Rectangle().fill(placeholderColor)
                    .frame(width: width, height: height)
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .clipped()
    }

#if canImport(UIKit)
    private func restoreCachedBlurredBackdrop() {
        guard let url = resolvedBackdropURL,
              let cached = StretchyHeaderBlurCache.values.object(forKey: url as NSString)
        else { return }
        blurredBackdrop = cached
    }

    private func prepareBlurredBackdrop(from image: UIImage, url: String?) {
        guard let url else { return }
        if let cached = StretchyHeaderBlurCache.values.object(forKey: url as NSString) {
            blurredBackdrop = cached
            return
        }
        DispatchQueue.global(qos: .utility).async {
            guard let blurred = StretchyHeaderBlurCache.blurredImage(from: image) else { return }
            StretchyHeaderBlurCache.values.setObject(blurred, forKey: url as NSString)
            DispatchQueue.main.async {
                // Accept the preview's blur while the original loads;
                // the original replaces it with its own when decoded.
                if resolvedBackdropURL == url || previewBackdropURL == url {
                    blurredBackdrop = blurred
                }
            }
        }
    }
#endif

    private func updateAmbientColor(from image: UIImage, url: String) {
        let cacheKey = url as NSString?
        if let cacheKey,
           let cachedColor = StretchyHeaderAmbientColorCache.values.object(forKey: cacheKey) {
            applyAmbientColor(Color(cachedColor))
            return
        }

        DispatchQueue.global(qos: .utility).async {
            let extractedColor = Color.ambientColor(from: image)
            if let cacheKey {
                StretchyHeaderAmbientColorCache.values.setObject(UIColor(extractedColor), forKey: cacheKey)
            }
            DispatchQueue.main.async {
                applyAmbientColor(extractedColor)
            }
        }
    }

    private func applyAmbientColor(_ color: Color) {
        localAmbientColor = color
        onAmbientColorExtracted?(color)
    }
}
