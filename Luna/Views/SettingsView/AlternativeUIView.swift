//
//  AlternativeUIView.swift
//  Sora
//
//  Created by Francesco on 20/08/25.
//  Reworked for the modern Luna appearance system.
//

import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
#if canImport(PhotosUI) && !os(tvOS)
import PhotosUI
#endif
#if !os(tvOS)
import UniformTypeIdentifiers
#endif

enum AppearanceSettingsSearchTarget: String, Hashable {
    case appPerformanceOverlay
    case alternativeSeasonMenu
    case horizontalEpisodeList
    case episodeCardColor
    case showUnairedEpisodes
    case hideEpisodesWithUnknownAirDates
    case titleLogoPosition
    case titleLogoSize
    case titleLogoWeight
    case heroActionPosition
    case heroSynopsisPosition
    case portraitHeroBleedIntensity
    case landscapeHeroBleedIntensity
    case landscapeTitleLogoPosition
    case landscapeTitleLogoHorizontalPosition
    case landscapeTitleLogoSize
    case landscapeTitleLogoWeight
    case landscapeHeroActionPosition
    case landscapeHeroSynopsisPosition
    case landscapeContentHorizontalPosition
    case dataSaver
    case ageRating
    case similarTitles
    case libraryBookmarks
    case libraryCollectionLayout

    var anchorID: String {
        "appearance-settings-search-\(rawValue)"
    }

    var sectionKey: String {
        switch self {
        case .appPerformanceOverlay:
            return "performance"
        case .alternativeSeasonMenu, .horizontalEpisodeList, .episodeCardColor, .titleLogoPosition, .titleLogoSize, .titleLogoWeight, .heroActionPosition, .heroSynopsisPosition, .portraitHeroBleedIntensity, .landscapeHeroBleedIntensity, .landscapeTitleLogoPosition, .landscapeTitleLogoHorizontalPosition, .landscapeTitleLogoSize, .landscapeTitleLogoWeight, .landscapeHeroActionPosition, .landscapeHeroSynopsisPosition, .landscapeContentHorizontalPosition, .dataSaver:
            return "details"
        case .ageRating, .similarTitles, .showUnairedEpisodes, .hideEpisodesWithUnknownAirDates:
            return "mediaDetailLayout"
        case .libraryBookmarks, .libraryCollectionLayout:
            return "library"
        }
    }
}


struct AlternativeUIView: View {
    let initialSearchTarget: AppearanceSettingsSearchTarget?

    @AppStorage(MediaDetailPlatformDefaults.seasonMenuKey) private var useSeasonMenu = MediaDetailPlatformDefaults.prefersCompactSeasonMenu
    @AppStorage(MediaDetailPlatformDefaults.horizontalEpisodeListKey) private var horizontalEpisodeList = MediaDetailPlatformDefaults.prefersHorizontalEpisodes
    @AppStorage(MediaDetailEpisodeCardAppearanceSettings.colorDataKey) private var episodeCardColorData = Data()
    @AppStorage(MediaDetailEpisodeVisibilitySettings.showUnairedEpisodesKey, store: ProfileSettingsStore.active) private var showUnairedEpisodes = MediaDetailEpisodeVisibilitySettings.defaultShowUnairedEpisodes
    @AppStorage(MediaDetailEpisodeVisibilitySettings.hideEpisodesWithUnknownAirDatesKey) private var hideEpisodesWithUnknownAirDates = MediaDetailEpisodeVisibilitySettings.defaultHideEpisodesWithUnknownAirDates
    @AppStorage(MediaDetailTitleLogoPositionSettings.verticalPositionKey) private var titleLogoVerticalPosition = MediaDetailTitleLogoPositionSettings.defaultVerticalPosition
    @AppStorage(MediaDetailTitleLogoAppearanceSettings.sizeKey) private var titleLogoSize = MediaDetailTitleLogoAppearanceSettings.defaultSize
    @AppStorage(MediaDetailTitleLogoAppearanceSettings.weightKey) private var titleLogoWeight = MediaDetailTitleLogoAppearanceSettings.defaultWeight
    @AppStorage(MediaDetailHeroContentPositionSettings.actionsOffsetKey) private var heroActionsOffset = MediaDetailHeroContentPositionSettings.defaultActionsOffset
    @AppStorage(MediaDetailHeroContentPositionSettings.synopsisOffsetKey) private var heroSynopsisOffset = MediaDetailHeroContentPositionSettings.defaultSynopsisOffset
    @AppStorage(MediaDetailRatingNotesPositionSettings.portraitOffsetKey) private var portraitRatingNotesOffset = MediaDetailRatingNotesPositionSettings.defaultPortraitOffset
    @AppStorage(MediaDetailRatingNotesPositionSettings.landscapeOffsetKey) private var landscapeRatingNotesOffset = MediaDetailRatingNotesPositionSettings.defaultLandscapeOffset
    @AppStorage(LandscapeMediaDetailAppearanceSettings.logoPositionKey) private var landscapeTitleLogoPosition = LandscapeMediaDetailAppearanceSettings.defaultLogoPosition
    @AppStorage(LandscapeMediaDetailAppearanceSettings.logoHorizontalPositionKey) private var landscapeTitleLogoHorizontalPosition = LandscapeMediaDetailAppearanceSettings.defaultLogoHorizontalPosition
    @AppStorage(LandscapeMediaDetailAppearanceSettings.logoSizeKey) private var landscapeTitleLogoSize = LandscapeMediaDetailAppearanceSettings.defaultLogoSize
    @AppStorage(LandscapeMediaDetailAppearanceSettings.logoWeightKey) private var landscapeTitleLogoWeight = LandscapeMediaDetailAppearanceSettings.defaultLogoWeight
    @AppStorage(LandscapeMediaDetailAppearanceSettings.actionsOffsetKey) private var landscapeHeroActionsOffset = LandscapeMediaDetailAppearanceSettings.defaultActionsOffset
    @AppStorage(LandscapeMediaDetailAppearanceSettings.synopsisOffsetKey) private var landscapeHeroSynopsisOffset = LandscapeMediaDetailAppearanceSettings.defaultSynopsisOffset
    @AppStorage(LandscapeMediaDetailAppearanceSettings.contentHorizontalOffsetKey) private var landscapeContentHorizontalOffset = LandscapeMediaDetailAppearanceSettings.defaultContentHorizontalOffset
    @AppStorage("mediaDetailPortraitHeroBleedIntensity") private var portraitHeroBleedIntensity = 1.0
    @AppStorage("mediaDetailLandscapeHeroBleedIntensity") private var landscapeHeroBleedIntensity = LandscapeMediaDetailAppearanceSettings.defaultHeroBleedIntensity
    @AppStorage(ImageDataSaverSettings.enabledKey, store: .standard) private var imageDataSaverEnabled = false
    @AppStorage(MediaDetailAgeRatingSettings.enabledKey) private var mediaDetailAgeRatingEnabled = MediaDetailAgeRatingSettings.defaultEnabled
    @AppStorage(MediaDetailSimilarTitlesSettings.enabledKey) private var mediaDetailSimilarTitlesEnabled = MediaDetailSimilarTitlesSettings.defaultEnabled
    @AppStorage(LibraryDisplaySettings.showBookmarksSectionKey) private var showsBookmarksSection = LibraryDisplaySettings.defaultShowBookmarksSection
    @AppStorage(LibraryDisplaySettings.collectionLayoutKey) private var collectionLayoutRaw = LibraryCollectionLayout.defaultValue.rawValue

    @AppStorage(ExperimentalMediaDesignPreset.storageKey) private var experimentalDesignPreset = ExperimentalMediaDesignPreset.defaultValue.rawValue
    @AppStorage(ExperimentalVisualTuning.sectionSpacingScaleKey) private var experimentalSectionSpacingScale = ExperimentalVisualTuning.defaultSectionSpacingScale
    @AppStorage(ExperimentalVisualTuning.cardRadiusScaleKey) private var experimentalCardRadiusScale = ExperimentalVisualTuning.defaultCardRadiusScale
    @AppStorage(ExperimentalVisualTuning.mediaCardScaleKey) private var experimentalMediaCardScale = ExperimentalVisualTuning.defaultMediaCardScale
    @AppStorage(ExperimentalVisualTuning.glassStrengthKey) private var experimentalGlassStrength = ExperimentalVisualTuning.defaultGlassStrength
    @AppStorage(ExperimentalVisualTuning.heroHeightScaleKey) private var experimentalHeroHeightScale = ExperimentalVisualTuning.defaultHeroHeightScale
    @AppStorage(AppPerformanceOverlaySettings.enabledKey) private var appPerformanceOverlayEnabled = AppPerformanceOverlaySettings.defaultEnabled
#if !os(tvOS)
    @State private var customBackgroundPhotoItem: PhotosPickerItem?
    @State private var showCustomBackgroundFileImporter = false
    @State private var customBackgroundError: String?
    @State private var isImportingCustomBackground = false
#endif
#if os(iOS)
    @State private var currentAlternateIconName: String?
    @State private var isChangingAppIcon = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var appIconError: String?
#endif

    @ObservedObject private var theme = LunaTheme.shared
    @State private var mediaDetailElements = MediaDetailElement.orderedElements()
    @State private var hiddenMediaDetailElements = MediaDetailElement.hiddenElements()

    private var accent: Color {
        KitsuneVisualTheme.kitsune.toggleTint
    }

    private var hideUnreleasedEpisodesBinding: Binding<Bool> {
        Binding(
            get: { !showUnairedEpisodes },
            set: { showUnairedEpisodes = !$0 }
        )
    }

    init(initialSearchTarget: AppearanceSettingsSearchTarget? = nil) {
        self.initialSearchTarget = initialSearchTarget
    }

    var body: some View {
        List {
            LunaScrollingPageHeading("Appearance")
                .lunaSettingsHeadingRow()
#if !os(tvOS)
            customBackgroundSection
#endif
#if os(iOS)
            appIconSection
#endif
            performanceSection
            layoutAndDetailsSection
            resetSection
        }
        // Each subject section is one unified card, like the first
        // Settings page (user, 2026-12-31).
        .lunaExperimentalSettingsRows()
        .lunaPageTitle("Appearance")
        .accessibilityIdentifier("tv.settings.appearance.screen")
        .lunaSettingsStyle()
        .tint(KitsuneVisualTheme.kitsune.accent)
        .onAppear {
            KitsuneThemeAppearance.apply()
            AppPerformanceRuntimeContext.shared.setSurface("settings.appearance")
            reloadMediaDetailElements()
#if os(iOS)
            currentAlternateIconName = UIApplication.shared.alternateIconName
#endif
        }
#if os(iOS)
        .onChangeComp(of: scenePhase) { _, phase in
            // Returning from the iOS confirmation / Home Screen:
            // always re-read what iOS actually applied.
            if phase == .active, !isChangingAppIcon {
                currentAlternateIconName = UIApplication.shared.alternateIconName
            }
        }
        .alert(
            "App Icon",
            isPresented: Binding(
                get: { appIconError != nil },
                set: { if !$0 { appIconError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { appIconError = nil }
        } message: {
            Text(appIconError ?? "")
        }
#endif
#if !os(tvOS)
        .fileImporter(
            isPresented: $showCustomBackgroundFileImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            handleCustomBackgroundFileImport(result)
        }
        .alert(
            "Custom Background",
            isPresented: Binding(
                get: { customBackgroundError != nil },
                set: { if !$0 { customBackgroundError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { customBackgroundError = nil }
        } message: {
            Text(customBackgroundError ?? "")
        }
        .task(id: customBackgroundPhotoItem) {
            guard let item = customBackgroundPhotoItem else { return }
            isImportingCustomBackground = true
            defer {
                isImportingCustomBackground = false
                customBackgroundPhotoItem = nil
            }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    customBackgroundError = "That photo could not be loaded. Try a different picture."
                    return
                }
                try theme.importCustomBackground(data: data)
            } catch {
                customBackgroundError = (error as? LocalizedError)?.errorDescription
                    ?? "That photo could not be imported as a background."
            }
        }
#endif
    }

#if os(iOS)
    /// Bundled Home Screen icon choices. Pandora is Luna's
    /// primary icon; the other five are alternate icons compiled into
    /// the asset catalog, switched with `setAlternateIconName`.
    private struct LunaAppIconChoice: Identifiable {
        /// Alternate icon name, or nil for the primary icon.
        let alternateName: String?
        let title: String
        /// Regular imageset preview. Alternate appiconsets are not
        /// loadable with UIImage(named:) and actool does not reliably
        /// emit loose PNGs for single-size alternate icons, which is
        /// why previews showed the purple placeholder.
        let previewName: String
        var id: String { alternateName ?? "AppIcon" }
    }

    private static let appIconChoices: [LunaAppIconChoice] = [
        LunaAppIconChoice(alternateName: nil, title: "Pandora", previewName: "AppIconPreviewPandora"),
        LunaAppIconChoice(alternateName: "AppIconSleepingFox", title: "Sleeping Fox", previewName: "AppIconPreviewSleepingFox"),
        LunaAppIconChoice(alternateName: "AppIconPagoda", title: "Pagoda", previewName: "AppIconPreviewPagoda"),
        LunaAppIconChoice(alternateName: "AppIconGoldFox", title: "Gold Fox", previewName: "AppIconPreviewGoldFox"),
        LunaAppIconChoice(alternateName: "AppIconBlueFox", title: "Blue Fox", previewName: "AppIconPreviewBlueFox"),
        LunaAppIconChoice(alternateName: "AppIconSakuraFox", title: "Sakura Fox", previewName: "AppIconPreviewSakuraFox")
    ]

    private var appIconSection: some View {
        Section {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 62), spacing: 14)],
                spacing: 14
            ) {
                ForEach(Self.appIconChoices) { choice in
                    appIconChoiceButton(choice)
                }
            }
            .padding(.vertical, 6)
            .accessibilityIdentifier("settings.appearance.appIcon.picker")
        } header: {
            Text("APP ICON")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .tracking(1.2)
                .foregroundStyle(KitsuneVisualTheme.kitsune.accent)
        } footer: {
            Text(UIApplication.shared.supportsAlternateIcons
                ? "Pandora is Luna's main icon. Tap another design to use it on your Home Screen; iOS will ask you to confirm."
                : "This device does not support alternate app icons.")
                .font(.caption)
                .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
        }
    }

    private func appIconChoiceButton(_ choice: LunaAppIconChoice) -> some View {
        let isSelected = currentAlternateIconName == choice.alternateName
        return Button {
            selectAppIcon(choice)
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    appIconPreview(choice)
                        .frame(width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(
                                    isSelected
                                        ? KitsuneVisualTheme.kitsune.accent
                                        : Color.white.opacity(0.18),
                                    lineWidth: isSelected ? 2.4 : 0.8
                                )
                        )
                        .shadow(
                            color: isSelected
                                ? KitsuneVisualTheme.kitsune.accent.opacity(0.45)
                                : .clear,
                            radius: 7
                        )
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(KitsuneVisualTheme.kitsune.accent)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                            .offset(x: 5, y: 5)
                    }
                }
                Text(choice.title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(isSelected
                        ? KitsuneVisualTheme.kitsune.accent
                        : KitsuneVisualTheme.kitsune.primaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .background(
                LunaLiquidGlassSurface(
                    shape: RoundedRectangle(cornerRadius: 18, style: .continuous),
                    tint: isSelected
                        ? KitsuneVisualTheme.kitsune.accent.opacity(0.16)
                        : Color.white.opacity(0.05),
                    realGlass: true
                )
            )
        }
        .buttonStyle(.plain)
        .disabled(isChangingAppIcon || !UIApplication.shared.supportsAlternateIcons)
        .accessibilityIdentifier("settings.appearance.appIcon.\(choice.id)")
        .accessibilityLabel("\(choice.title) app icon")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    @ViewBuilder
    private func appIconPreview(_ choice: LunaAppIconChoice) -> some View {
        if let image = UIImage(named: choice.previewName) ?? Self.bundledAppIconPreview(named: choice.id) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Image(systemName: "app.fill")
                .font(.title)
                .foregroundColor(accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.white.opacity(0.06))
        }
    }

    /// Preview from the compiled asset catalog, falling back to the
    /// icon files actool places in the app bundle.
    private static func bundledAppIconPreview(named name: String) -> UIImage? {
        if let image = UIImage(named: name) {
            return image
        }
        for candidate in ["\(name)60x60@3x", "\(name)60x60@2x", "\(name)76x76@2x", name] {
            if let path = Bundle.main.path(forResource: candidate, ofType: "png"),
               let image = UIImage(contentsOfFile: path) {
                return image
            }
        }
        return nil
    }

    private func selectAppIcon(_ choice: LunaAppIconChoice) {
        guard !isChangingAppIcon else { return }
        guard UIApplication.shared.supportsAlternateIcons else {
            appIconError = "This device does not support alternate app icons."
            return
        }
        // Trust iOS, not cached state, before deciding it is a no-op.
        currentAlternateIconName = UIApplication.shared.alternateIconName
        guard currentAlternateIconName != choice.alternateName else { return }
        isChangingAppIcon = true
        UIApplication.shared.setAlternateIconName(choice.alternateName) { error in
            DispatchQueue.main.async {
                if let error {
                    isChangingAppIcon = false
                    currentAlternateIconName = UIApplication.shared.alternateIconName
                    appIconError = "The app icon could not be changed. \(error.localizedDescription)"
                    return
                }
                // alternateIconName can lag the completion handler
                // (and cancelling the iOS confirmation completes
                // without applying). Poll briefly, then state shows
                // only what iOS actually applied.
                verifyAppIconApplied(choice.alternateName, attempt: 0)
            }
        }
    }

    private func verifyAppIconApplied(_ expected: String?, attempt: Int) {
        let actual = UIApplication.shared.alternateIconName
        if actual == expected {
            currentAlternateIconName = actual
            isChangingAppIcon = false
            return
        }
        guard attempt < 4 else {
            currentAlternateIconName = actual
            isChangingAppIcon = false
            appIconError = "The app icon was not changed. Tap the icon again and confirm the iOS prompt."
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            verifyAppIconApplied(expected, attempt: attempt + 1)
        }
    }
#endif

#if !os(tvOS)
    /// Import a personal photo as the app-wide backdrop. The image is
    /// copied into Luna's container (never referenced in place), the
    /// selection persists per profile, and removing/resetting returns
    /// to the Pandora theme background.
    private var customBackgroundSection: some View {
        Section {
            HStack(spacing: 12) {
                if theme.hasCustomBackgroundImage, let preview = theme.customBackgroundImage {
                    preview
                        .resizable()
                        .scaledToFill()
                        .frame(width: 54, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    KitsuneVisualTheme.kitsune.border,
                                    lineWidth: 0.8
                                )
                        )
                } else {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.title3)
                        .foregroundColor(accent)
                        .frame(width: 54, height: 72)
                        .background(
                            LunaLiquidGlassSurface(
                                shape: RoundedRectangle(cornerRadius: 10, style: .continuous),
                                tint: Color.white.opacity(0.06),
                                realGlass: true
                            )
                        )
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Custom Background")
                        .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                        .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
                    Text(customBackgroundStatusText)
                        .font(KitsuneVisualTheme.kitsune.descriptionFont)
                        .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                if isImportingCustomBackground {
                    ProgressView()
                }
            }
            .padding(.vertical, 4)
            .accessibilityIdentifier("settings.appearance.customBackground.status")

            PhotosPicker(
                selection: $customBackgroundPhotoItem,
                matching: .images,
                photoLibrary: .shared()
            ) {
                Label(
                    theme.hasCustomBackgroundImage ? "Change Photo…" : "Import from Photos…",
                    systemImage: "photo.badge.plus"
                )
            }
            .disabled(isImportingCustomBackground)
            .accessibilityIdentifier("settings.appearance.customBackground.photos")

            Button {
                showCustomBackgroundFileImporter = true
            } label: {
                Label("Import from Files…", systemImage: "folder.badge.plus")
            }
            .disabled(isImportingCustomBackground)
            .accessibilityIdentifier("settings.appearance.customBackground.files")

            if theme.hasCustomBackgroundImage {
                Toggle("Use Custom Background", isOn: $theme.customBackgroundEnabled)
                    .accessibilityIdentifier("settings.appearance.customBackground.toggle")

                if theme.customBackgroundEnabled {
                    Button {
                        theme.resetToThemeBackground()
                    } label: {
                        Label(
                            "Reset to Pandora Background",
                            systemImage: "arrow.uturn.backward"
                        )
                    }
                    .accessibilityIdentifier("settings.appearance.customBackground.reset")
                }

                Button(role: .destructive) {
                    theme.removeCustomBackground()
                } label: {
                    Label("Remove Custom Background", systemImage: "trash")
                }
                .accessibilityIdentifier("settings.appearance.customBackground.remove")
            }
        } header: {
            Text("CUSTOM BACKGROUND")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .tracking(1.2)
                .foregroundStyle(KitsuneVisualTheme.kitsune.accent)
        } footer: {
            Text("Your picture is copied into Luna and centre-cropped to cover the screen. It replaces the Pandora backdrop until you reset or remove it.")
                .font(.caption)
                .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
        }
    }

    private var customBackgroundStatusText: String {
        if theme.usesCustomBackground {
            return "Your imported picture is the app background."
        }
        if theme.hasCustomBackgroundImage {
            return "Imported picture saved. Turn on Use Custom Background to show it."
        }
        return "Use your own picture instead of the Pandora background."
    }

    private func handleCustomBackgroundFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            // User cancellation surfaces as an error on some OS
            // versions; only report real failures.
            if (error as NSError).code != NSUserCancelledError {
                customBackgroundError = "That file could not be imported as a background."
            }
        case .success(let urls):
            guard let url = urls.first else { return }
            isImportingCustomBackground = true
            Task {
                defer { isImportingCustomBackground = false }
                do {
                    let data = try await Task.detached(priority: .userInitiated) { () throws -> Data in
                        let accessed = url.startAccessingSecurityScopedResource()
                        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                        return try Data(contentsOf: url)
                    }.value
                    try theme.importCustomBackground(data: data)
                } catch {
                    customBackgroundError = (error as? LocalizedError)?.errorDescription
                        ?? "That file could not be imported as a background."
                }
            }
        }
    }

#endif

    private var performanceSection: some View {
        Section {
            toggleRow(
                title: "App Performance Overlay",
                description: "Show live CPU, RAM, thermal state, and background quality diagnostics throughout Luna. While visible, sparse samples and CPU spikes are added to Performance logs. Sampling and logging pause when the app is inactive or playback covers the interface.",
                isOn: $appPerformanceOverlayEnabled
            )
            .id(AppearanceSettingsSearchTarget.appPerformanceOverlay.anchorID)
        } header: {
            Text("Performance")
                .font(KitsuneVisualTheme.kitsune.sectionHeadingFont)
                .foregroundStyle(KitsuneVisualTheme.kitsune.accent)
        }
    }

    private var layoutAndDetailsSection: some View {
        Section {
            NavigationLink {
                AppearanceSettingsSubpage(title: "Detail Pages", sectionKey: "details", initialSearchTarget: initialSearchTarget) {
                    detailPagesSection
                }
            } label: {
                appearanceCategoryLabel(
                    title: "Detail Pages",
                    description: "Season menus, episode lists, and title artwork.",
                    systemImage: "text.below.photo"
                )
            }

            NavigationLink {
                AppearanceSettingsSubpage(title: "Library", sectionKey: "library", initialSearchTarget: initialSearchTarget) {
                    librarySection
                }
            } label: {
                appearanceCategoryLabel(
                    title: "Library",
                    description: "Choose which sections appear and how collections are arranged.",
                    systemImage: "books.vertical"
                )
            }

            NavigationLink {
                AppearanceSettingsSubpage(title: "Media Detail Layout", sectionKey: "mediaDetailLayout", initialSearchTarget: initialSearchTarget) {
                    mediaDetailSection
                }
            } label: {
                appearanceCategoryLabel(
                    title: "Media Detail Layout",
                    description: "Choose and order sections on media detail pages.",
                    systemImage: "rectangle.3.group"
                )
            }
        } header: {
            Text("Layout & Details")
                .font(KitsuneVisualTheme.kitsune.sectionHeadingFont)
                .foregroundStyle(KitsuneVisualTheme.kitsune.accent)
        }
    }

    private var episodeCardColorBinding: Binding<Color> {
        Binding(
            get: {
                guard !episodeCardColorData.isEmpty,
                      let archived = try? PortableColorArchive.color(from: episodeCardColorData) else {
                    return Color.white.opacity(0.07)
                }
#if os(macOS)
                return Color(nsColor: archived)
#else
                return Color(uiColor: archived)
#endif
            },
            set: { color in
#if os(macOS)
                let archived = NSColor(color)
#else
                let archived = UIColor(color)
#endif
                if let data = try? PortableColorArchive.data(for: archived, requiringSecureCoding: true) {
                    episodeCardColorData = data
                }
            }
        )
    }

    private var detailPagesSection: some View {
        Section {
            toggleRow(
                title: "Image Data Saver",
                description: "Load smaller TMDB artwork throughout the app on this device. Applies to newly loaded images; provider artwork keeps its original quality.",
                isOn: $imageDataSaverEnabled
            )
            .id(AppearanceSettingsSearchTarget.dataSaver.anchorID)
            toggleRow(
                title: "Alternative Season Menu",
                description: "Dropdown menus instead of horizontal scrolls for seasons, specials and OVAs.",
                isOn: $useSeasonMenu
            )
            .id(AppearanceSettingsSearchTarget.alternativeSeasonMenu.anchorID)
            toggleRow(
                title: "Horizontal Episode List",
                description: "Use a horizontal instead of vertical episode list.",
                isOn: $horizontalEpisodeList
            )
            .id(AppearanceSettingsSearchTarget.horizontalEpisodeList.anchorID)
            ColorPicker("Episode Card Color", selection: episodeCardColorBinding, supportsOpacity: true)
                .id(AppearanceSettingsSearchTarget.episodeCardColor.anchorID)
            Text("Episode cards use the selected tint in portrait, horizontal and iPad layouts.")
                .font(.caption)
                .foregroundColor(.secondary)
            Text("Portrait Detail Page").font(.subheadline.weight(.semibold))
            sliderRow(
                title: "Title Logo Vertical Position",
                description: "Adjust the title logo position only in portrait detail pages.",
                value: $titleLogoVerticalPosition,
                range: MediaDetailTitleLogoPositionSettings.supportedRange,
                step: MediaDetailTitleLogoPositionSettings.step
            )
            .id(AppearanceSettingsSearchTarget.titleLogoPosition.anchorID)
            sliderRow(
                title: "Title Logo Size",
                description: "Adjust title logo size only in portrait detail pages.",
                value: $titleLogoSize,
                range: MediaDetailTitleLogoAppearanceSettings.sizeRange,
                step: 0.05
            )
            .id(AppearanceSettingsSearchTarget.titleLogoSize.anchorID)
            sliderRow(
                title: "Title Logo Weight",
                description: "Adjust title logo weight only in portrait detail pages.",
                value: $titleLogoWeight,
                range: MediaDetailTitleLogoAppearanceSettings.weightRange,
                step: 0.05
            )
            .id(AppearanceSettingsSearchTarget.titleLogoWeight.anchorID)
            sliderRow(
                title: "Action Buttons Vertical Position",
                description: "Adjust action button position only in portrait detail pages.",
                value: $heroActionsOffset,
                range: MediaDetailHeroContentPositionSettings.supportedRange,
                step: MediaDetailHeroContentPositionSettings.step
            )
            .id(AppearanceSettingsSearchTarget.heroActionPosition.anchorID)
            sliderRow(
                title: "Synopsis Vertical Position",
                description: "Adjust synopsis position only in portrait detail pages.",
                value: $heroSynopsisOffset,
                range: MediaDetailHeroContentPositionSettings.supportedRange,
                step: MediaDetailHeroContentPositionSettings.step
            )
            .id(AppearanceSettingsSearchTarget.heroSynopsisPosition.anchorID)
            sliderRow(
                title: "Portrait Ratings & Notes Position",
                description: "Adjust the Ratings & Notes section independently in portrait detail pages.",
                value: $portraitRatingNotesOffset,
                range: MediaDetailRatingNotesPositionSettings.supportedRange,
                step: MediaDetailRatingNotesPositionSettings.step
            )
            sliderRow(
                title: "Portrait Hero Color Bleed Intensity",
                description: "Set how strongly the detail-page hero color extends down the page in portrait mode.",
                value: $portraitHeroBleedIntensity,
                range: 0...2,
                step: 0.05
            )
            .id(AppearanceSettingsSearchTarget.portraitHeroBleedIntensity.anchorID)

            Divider()
            Text("Landscape Detail Page").font(.subheadline.weight(.semibold))
            sliderRow(title: "Landscape Title Logo Vertical Position", description: "Move the title logo independently in landscape detail pages.", value: $landscapeTitleLogoPosition, range: LandscapeMediaDetailAppearanceSettings.logoPositionRange, step: 0.05)
                .id(AppearanceSettingsSearchTarget.landscapeTitleLogoPosition.anchorID)
            sliderRow(title: "Landscape Title Logo Horizontal Position", description: "Move the title logo left or right independently in landscape detail pages.", value: $landscapeTitleLogoHorizontalPosition, range: LandscapeMediaDetailAppearanceSettings.logoHorizontalPositionRange, step: LandscapeMediaDetailAppearanceSettings.logoHorizontalPositionStep)
                .id(AppearanceSettingsSearchTarget.landscapeTitleLogoHorizontalPosition.anchorID)
            sliderRow(title: "Landscape Title Logo Size", description: "Change title logo size only in landscape detail pages.", value: $landscapeTitleLogoSize, range: LandscapeMediaDetailAppearanceSettings.logoSizeRange, step: 0.05)
                .id(AppearanceSettingsSearchTarget.landscapeTitleLogoSize.anchorID)
            sliderRow(title: "Landscape Title Logo Weight", description: "Change title logo weight only in landscape detail pages.", value: $landscapeTitleLogoWeight, range: LandscapeMediaDetailAppearanceSettings.logoWeightRange, step: 0.05)
                .id(AppearanceSettingsSearchTarget.landscapeTitleLogoWeight.anchorID)
            sliderRow(title: "Landscape Action Buttons Vertical Position", description: "Move action buttons independently in landscape detail pages.", value: $landscapeHeroActionsOffset, range: LandscapeMediaDetailAppearanceSettings.offsetRange, step: LandscapeMediaDetailAppearanceSettings.offsetStep)
                .id(AppearanceSettingsSearchTarget.landscapeHeroActionPosition.anchorID)
            sliderRow(title: "Landscape Synopsis Vertical Position", description: "Move the synopsis independently in landscape detail pages.", value: $landscapeHeroSynopsisOffset, range: LandscapeMediaDetailAppearanceSettings.offsetRange, step: LandscapeMediaDetailAppearanceSettings.offsetStep)
                .id(AppearanceSettingsSearchTarget.landscapeHeroSynopsisPosition.anchorID)
            sliderRow(title: "Landscape Content Horizontal Position", description: "Move the genre, action buttons, ratings, notes and episode content left or right on landscape detail pages.", value: $landscapeContentHorizontalOffset, range: LandscapeMediaDetailAppearanceSettings.contentHorizontalOffsetRange, step: LandscapeMediaDetailAppearanceSettings.contentHorizontalOffsetStep)
                .id(AppearanceSettingsSearchTarget.landscapeContentHorizontalPosition.anchorID)
            sliderRow(
                title: "Landscape Ratings & Notes Position",
                description: "Adjust the Ratings & Notes section independently in landscape detail pages.",
                value: $landscapeRatingNotesOffset,
                range: MediaDetailRatingNotesPositionSettings.supportedRange,
                step: MediaDetailRatingNotesPositionSettings.step
            )
            sliderRow(
                title: "Landscape Hero Color Bleed Intensity",
                description: "Adjust the strength of the artwork color fade at the bottom of the landscape detail hero.",
                value: $landscapeHeroBleedIntensity,
                range: 0...3.5,
                step: 0.05
            )
            .id(AppearanceSettingsSearchTarget.landscapeHeroBleedIntensity.anchorID)
        }
    }

    private var librarySection: some View {
        Section {
            toggleRow(
                title: "Show Bookmarks",
                description: "Keep the Bookmarks section visible in Library. Hiding it does not remove any saved bookmarks.",
                isOn: $showsBookmarksSection
            )
            .id(AppearanceSettingsSearchTarget.libraryBookmarks.anchorID)

#if os(tvOS)
            settingRow(
                title: "Collection Layout",
                description: "Show collections in a horizontal row or a vertical grid."
            ) {
                Picker("", selection: $collectionLayoutRaw) {
                    ForEach(LibraryCollectionLayout.allCases) { layout in
                        Text(layout.displayName).tag(layout.rawValue)
                    }
                }
                .pickerStyle(.menu)
            }
            .id(AppearanceSettingsSearchTarget.libraryCollectionLayout.anchorID)
#endif
        }
    }

    private var resetSection: some View {
        Section {
            Button(action: resetAppearance) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset Appearance")
                            .font(.subheadline)
                            .fontWeight(.medium)
                        Text("Restore the default Pandora appearance and detail display values.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer()
                    Image(systemName: "arrow.counterclockwise")
                        .foregroundColor(accent)
                }
            }
        } footer: {
            Text("Resets appearance, app experience, and per-catalog overrides to their defaults.")
        }
    }

    private var mediaDetailSection: some View {
        Section {
#if os(tvOS)
            ForEach(Array(tvMediaDetailElements.enumerated()), id: \.element.id) { index, element in
                HStack(spacing: 18) {
                    mediaDetailElementRow(element)
                    VStack(spacing: 8) {
                        Button {
                            moveMediaDetailElement(at: index, by: -1)
                        } label: {
                            Label("Move Up", systemImage: "chevron.up")
                                .labelStyle(.iconOnly)
                        }
                        .disabled(index == 0)

                        Button {
                            moveMediaDetailElement(at: index, by: 1)
                        } label: {
                            Label("Move Down", systemImage: "chevron.down")
                                .labelStyle(.iconOnly)
                        }
                        .disabled(index == tvMediaDetailElements.count - 1)
                    }
                }
            }
#else
            ForEach(mediaDetailElements) { element in
                if element == .similarTitles {
                    mediaDetailElementRow(element)
                        .id(AppearanceSettingsSearchTarget.similarTitles.anchorID)
                } else {
                    mediaDetailElementRow(element)
                }
            }
            .onMove(perform: moveMediaDetailElements)
#endif

            toggleRow(
                title: "Show Age Rating",
                description: "Display the available content age rating in the media detail layout.",
                isOn: $mediaDetailAgeRatingEnabled
            )
            .id(AppearanceSettingsSearchTarget.ageRating.anchorID)

            toggleRow(
                title: "Hide episodes with unknown air dates",
                description: "Remove episodes without a known air date from show and anime episode lists.",
                isOn: $hideEpisodesWithUnknownAirDates
            )
            .accessibilityIdentifier("mediaDetail.hideEpisodesWithUnknownAirDates")
            .id(AppearanceSettingsSearchTarget.hideEpisodesWithUnknownAirDates.anchorID)

            toggleRow(
                title: "Hide episodes that have not released yet",
                description: "Remove future episodes from show and anime episode lists until they are released.",
                isOn: hideUnreleasedEpisodesBinding
            )
            .accessibilityIdentifier("mediaDetail.hideUnreleasedEpisodes")
            .id(AppearanceSettingsSearchTarget.showUnairedEpisodes.anchorID)

            Button(action: resetMediaDetailElements) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset Media Detail Layout")
                            .font(.subheadline)
                            .fontWeight(.medium)
                        Text("Restore the default order and visibility.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer()
                    Image(systemName: "arrow.counterclockwise")
                        .foregroundColor(accent)
                }
            }
        } header: {
            Text("Media Detail Page")
                .font(KitsuneVisualTheme.kitsune.sectionHeadingFont)
                .foregroundStyle(KitsuneVisualTheme.kitsune.accent)
        } footer: {
#if os(tvOS)
            Text("Use the arrow buttons to change section order. Hidden rows will not appear on media detail pages.")
#else
            Text("Drag rows to change their order. Hidden rows will not appear on media detail pages. Episodes only appear for series. Stills and Trailers appear on detail pages.")
#endif
        }
#if !os(tvOS) && !os(macOS)
        .environment(\.editMode, .constant(.active))
#endif
    }

#if os(tvOS)
    private var tvMediaDetailElements: [MediaDetailElement] {
        mediaDetailElements.filter { $0 != .trailers }
    }

#endif

    private func appearanceCategoryLabel(
        title: String,
        description: String,
        systemImage: String
    ) -> some View {
        HStack(spacing: 12) {
            KitsuneSettingsIcon(icon: systemImage)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                    .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
                Text(description)
                    .font(KitsuneVisualTheme.kitsune.descriptionFont)
                    .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(.vertical, 2)
    }

    private func settingRow<Trailing: View>(
        title: String,
        description: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                    .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
                Text(description)
                    .font(KitsuneVisualTheme.kitsune.descriptionFont)
                    .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                    .multilineTextAlignment(.leading)
            }
            Spacer()
            trailing()
        }
    }

    private func toggleRow(title: String, description: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                    .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
                Text(description)
                    .font(KitsuneVisualTheme.kitsune.descriptionFont)
                    .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                    .multilineTextAlignment(.leading)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .accessibilityLabel(title)
                .tint(accent)
        }
    }

    private func sliderRow(
        title: String,
        description: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline)
                        .fontWeight(.medium)
                    Text(description)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }
#if os(tvOS)
            HStack(spacing: 18) {
                Button {
                    value.wrappedValue = max(range.lowerBound, value.wrappedValue - step)
                } label: {
                    Label("Decrease", systemImage: "minus")
                }
                .disabled(value.wrappedValue <= range.lowerBound)

                Button {
                    value.wrappedValue = min(range.upperBound, value.wrappedValue + step)
                } label: {
                    Label("Increase", systemImage: "plus")
                }
                .disabled(value.wrappedValue >= range.upperBound)
            }
#else
            Slider(value: value, in: range, step: step)
                .tint(accent)
#endif
        }
        .padding(.vertical, 2)
    }

    private func mediaDetailElementRow(_ element: MediaDetailElement) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(element.displayName)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Text(element.settingsDescription)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.leading)
                Text(isMediaDetailElementVisible(element) ? "Visible" : "Hidden")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { isMediaDetailElementVisible(element) },
                set: { setMediaDetailElement(element, visible: $0) }
            ))
            .labelsHidden()
#if os(tvOS)
            .accessibilityLabel(element.displayName)
#endif
            .tint(accent)
        }
        .padding(.vertical, 4)
    }

    private func reloadMediaDetailElements() {
        mediaDetailElements = MediaDetailElement.orderedElements()
        hiddenMediaDetailElements = MediaDetailElement.hiddenElements()
    }

    private func moveMediaDetailElements(from source: IndexSet, to destination: Int) {
        mediaDetailElements.move(fromOffsets: source, toOffset: destination)
        MediaDetailElement.saveOrder(mediaDetailElements)
    }

    private func moveMediaDetailElement(at index: Int, by offset: Int) {
        let destination = index + offset
#if os(tvOS)
        let elements = tvMediaDetailElements
        guard elements.indices.contains(index), elements.indices.contains(destination),
              let sourceIndex = mediaDetailElements.firstIndex(of: elements[index]),
              let destinationIndex = mediaDetailElements.firstIndex(of: elements[destination]) else { return }
        mediaDetailElements.swapAt(sourceIndex, destinationIndex)
#else
        guard mediaDetailElements.indices.contains(index), mediaDetailElements.indices.contains(destination) else { return }
        mediaDetailElements.swapAt(index, destination)
#endif
        MediaDetailElement.saveOrder(mediaDetailElements)
    }

    private func setMediaDetailElement(_ element: MediaDetailElement, visible: Bool) {
        if element == .similarTitles {
            mediaDetailSimilarTitlesEnabled = visible
        }

        if visible {
            hiddenMediaDetailElements.remove(element)
        } else {
            hiddenMediaDetailElements.insert(element)
        }
        MediaDetailElement.saveHiddenElements(hiddenMediaDetailElements)
    }

    private func isMediaDetailElementVisible(_ element: MediaDetailElement) -> Bool {
        if element == .similarTitles {
            return mediaDetailSimilarTitlesEnabled && !hiddenMediaDetailElements.contains(element)
        }
        return !hiddenMediaDetailElements.contains(element)
    }

    private func resetMediaDetailElements() {
#if os(tvOS)
        var defaults = MediaDetailElement.defaultOrder.filter { $0 != .trailers }.makeIterator()
        mediaDetailElements = mediaDetailElements.map { element in
            element == .trailers ? element : (defaults.next() ?? element)
        }
        hiddenMediaDetailElements = MediaDetailElement.defaultHiddenElements.union([.trailers])
#else
        mediaDetailElements = MediaDetailElement.defaultOrder
        hiddenMediaDetailElements = MediaDetailElement.defaultHiddenElements
#endif
        mediaDetailSimilarTitlesEnabled = MediaDetailSimilarTitlesSettings.defaultEnabled
        MediaDetailElement.saveOrder(mediaDetailElements)
        MediaDetailElement.saveHiddenElements(hiddenMediaDetailElements)
    }

    private func resetAppearance() {
        experimentalDesignPreset = ExperimentalMediaDesignPreset.defaultValue.rawValue
        experimentalHeroHeightScale = ExperimentalVisualTuning.defaultHeroHeightScale
        experimentalSectionSpacingScale = ExperimentalVisualTuning.defaultSectionSpacingScale
        experimentalCardRadiusScale = ExperimentalVisualTuning.defaultCardRadiusScale
        experimentalMediaCardScale = ExperimentalVisualTuning.defaultMediaCardScale
        experimentalGlassStrength = ExperimentalVisualTuning.defaultGlassStrength
        appPerformanceOverlayEnabled = AppPerformanceOverlaySettings.defaultEnabled
        mediaDetailAgeRatingEnabled = MediaDetailAgeRatingSettings.defaultEnabled
        showUnairedEpisodes = MediaDetailEpisodeVisibilitySettings.defaultShowUnairedEpisodes
        hideEpisodesWithUnknownAirDates = MediaDetailEpisodeVisibilitySettings.defaultHideEpisodesWithUnknownAirDates
        episodeCardColorData = Data()
        mediaDetailSimilarTitlesEnabled = MediaDetailSimilarTitlesSettings.defaultEnabled
        showsBookmarksSection = LibraryDisplaySettings.defaultShowBookmarksSection
        collectionLayoutRaw = LibraryCollectionLayout.defaultValue.rawValue
    }
}

private struct AppearanceSettingsSubpage<Content: View>: View {
    let title: String
    let sectionKey: String
    let initialSearchTarget: AppearanceSettingsSearchTarget?
    private let content: Content

    init(
        title: String,
        sectionKey: String,
        initialSearchTarget: AppearanceSettingsSearchTarget?,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.sectionKey = sectionKey
        self.initialSearchTarget = initialSearchTarget
        self.content = content()
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            List {
                LunaScrollingPageHeading(title)
                    .lunaSettingsHeadingRow()
                content
            }
            // One unified card per subject section, like the first
            // Settings page (user, 2026-12-31).
            .lunaExperimentalSettingsRows()
            .onAppear {
                AppPerformanceRuntimeContext.shared.setSurface("settings.\(sectionKey)")
                guard let initialSearchTarget,
                      initialSearchTarget.sectionKey == sectionKey else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    withAnimation(.easeInOut(duration: 0.28)) {
                        scrollProxy.scrollTo(initialSearchTarget.anchorID, anchor: .center)
                    }
                }
            }
            .onDisappear {
                AppPerformanceRuntimeContext.shared.setSurface("settings.appearance")
            }
        }
        .lunaPageTitle(title)
        .lunaSettingsStyle()
    }
}


