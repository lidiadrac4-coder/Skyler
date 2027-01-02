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
    case showUnairedEpisodes
    case hideEpisodesWithUnknownAirDates
    case ageRating
    case similarTitles
    case libraryBookmarks
    case libraryCollectionLayout

    var anchorID: String {
        "appearance-settings-search-\(rawValue)"
    }

    var sectionKey: String {
        switch self {
        // These rows live directly in the main Appearance card
        // (Show Bookmarks moved out of its separate Library page,
        // user 2027-01-02), so the main page itself scrolls to
        // them; only Media Detail Layout is still a subpage.
        case .appPerformanceOverlay, .libraryBookmarks, .libraryCollectionLayout:
            return "appearance"
        case .ageRating, .similarTitles, .showUnairedEpisodes, .hideEpisodesWithUnknownAirDates:
            return "mediaDetailLayout"
        }
    }
}


struct AlternativeUIView: View {
    let initialSearchTarget: AppearanceSettingsSearchTarget?

    @AppStorage(MediaDetailEpisodeVisibilitySettings.showUnairedEpisodesKey, store: ProfileSettingsStore.active) private var showUnairedEpisodes = MediaDetailEpisodeVisibilitySettings.defaultShowUnairedEpisodes
    @AppStorage(MediaDetailEpisodeVisibilitySettings.hideEpisodesWithUnknownAirDatesKey) private var hideEpisodesWithUnknownAirDates = MediaDetailEpisodeVisibilitySettings.defaultHideEpisodesWithUnknownAirDates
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

    @ObservedObject private var theme = LunaTheme.shared
    @State private var didScrollToInitialSearchTarget = false
    @State private var mediaDetailElements = MediaDetailElement.orderedElements()
    @State private var hiddenMediaDetailElements = MediaDetailElement.hiddenElements()

    // Gold for icons/headings. The lavender toggleTint is only
    // the toggle track colour (toggles are unchanged); using it
    // as the page accent made the Custom Background icon and
    // reset icons purple (repeat, 2026-12-31).
    private var accent: Color {
        KitsuneVisualTheme.kitsune.accent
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
        // ScrollViewReader so a settings-search target whose row
        // lives in this main card (Show Bookmarks, App Performance
        // Overlay) is scrolled into view, like the subpages do.
        ScrollViewReader { scrollProxy in
        // Structurally the Anime Filters page: ScrollView whose
        // subject group is ONE GlassSection surface with the gold
        // lining surrounding the whole card. The previous List
        // drew glass + outline per row via listRowBackground,
        // which read as separate rows/pills on device (repeat
        // 2027-01-02). ONE unified card for the whole page (user
        // rule for deeper pages); subject headings are gold serif
        // rows inside the card; no setting added or removed, and
        // the first Settings page is untouched.
        LunaSettingsGlassPage {
            LunaScrollingPageHeading("Appearance")
            GlassSection {
                VStack(alignment: .leading, spacing: 0) {
#if !os(tvOS)
                    LunaSettingsGroupHeader("Custom Background")
                    customBackgroundRows
#endif
                    LunaSettingsGroupHeader("Performance")
                    performanceRows
                    LunaSettingsGroupHeader("Layout & Details")
                    layoutAndDetailsRows
                    GlassDivider(leadingInset: 18)
                    resetRows
                }
            }
        }
        .lunaHideScrollIndicators()
        .lunaPageTitle("Appearance")
        .accessibilityIdentifier("tv.settings.appearance.screen")
        .lunaSettingsStyle()
        .lunaSilverSettingsLining()
        .tint(KitsuneVisualTheme.kitsune.accent)
        .onAppear {
            KitsuneThemeAppearance.apply()
            AppPerformanceRuntimeContext.shared.setSurface("settings.appearance")
            reloadMediaDetailElements()
            // Main-card search targets only; Media Detail Layout
            // targets scroll inside that subpage instead. Once,
            // so returning from the subpage does not re-scroll.
            guard !didScrollToInitialSearchTarget,
                  let initialSearchTarget,
                  initialSearchTarget.sectionKey == "appearance" else { return }
            didScrollToInitialSearchTarget = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                withAnimation(.easeInOut(duration: 0.28)) {
                    scrollProxy.scrollTo(initialSearchTarget.anchorID, anchor: .center)
                }
            }
        }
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
    }

#if !os(tvOS)
    /// Import a personal photo as the app-wide backdrop. The image is
    /// copied into Luna's container (never referenced in place), the
    /// selection persists per profile, and removing/resetting returns
    /// to the Pandora theme background.
    @ViewBuilder
    private var customBackgroundRows: some View {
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
                                    LunaGlassLining.gold.gradient,
                                    lineWidth: LunaGlassLining.gold.lineWidth
                                )
                        )
                } else {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.title3)
                        .foregroundColor(accent)
                        .frame(width: 54, height: 72)
                        .background(
                            // Dark indigo glass with gold lining
                            // like the settings icon discs; the old
                            // white 0.06 tint rendered as a big flat
                            // pale tile (repeat, 2027-01-01).
                            LunaPandoraGlassSurface(
                                shape: RoundedRectangle(cornerRadius: 10, style: .continuous),
                                tint: Color(red: 0.11, green: 0.11, blue: 0.25).opacity(0.55),
                                lining: .gold,
                                realGlass: true
                            )
                        )
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Custom Background")
                        .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                        .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
                    if !customBackgroundStatusText.isEmpty {
                        Text(customBackgroundStatusText)
                            .font(KitsuneVisualTheme.kitsune.descriptionFont)
                            .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
                if isImportingCustomBackground {
                    ProgressView()
                        .tint(accent)
                }
            }
            .lunaSettingsGlassRow()
            .accessibilityIdentifier("settings.appearance.customBackground.status")

            GlassDivider(leadingInset: 18)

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
            .buttonStyle(.plain)
            .lunaSettingsGlassRow()
            .disabled(isImportingCustomBackground)
            .accessibilityIdentifier("settings.appearance.customBackground.photos")

            GlassDivider(leadingInset: 18)

            Button {
                showCustomBackgroundFileImporter = true
            } label: {
                Label("Import from Files…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.plain)
            .lunaSettingsGlassRow()
            .disabled(isImportingCustomBackground)
            .accessibilityIdentifier("settings.appearance.customBackground.files")

            if theme.hasCustomBackgroundImage {
                GlassDivider(leadingInset: 18)

                Toggle("Use Custom Background", isOn: $theme.customBackgroundEnabled)
                    .lunaSettingsGlassRow()
                    .accessibilityIdentifier("settings.appearance.customBackground.toggle")

                if theme.customBackgroundEnabled {
                    GlassDivider(leadingInset: 18)

                    Button {
                        theme.resetToThemeBackground()
                    } label: {
                        Label(
                            "Reset to Pandora Background",
                            systemImage: "arrow.uturn.backward"
                        )
                    }
                    .buttonStyle(.plain)
                    .lunaSettingsGlassRow()
                    .accessibilityIdentifier("settings.appearance.customBackground.reset")
                }

                GlassDivider(leadingInset: 18)

                Button(role: .destructive) {
                    theme.removeCustomBackground()
                } label: {
                    Label("Remove Custom Background", systemImage: "trash")
                }
                .buttonStyle(.plain)
                .lunaSettingsGlassRow()
                .accessibilityIdentifier("settings.appearance.customBackground.remove")
            }
    }

    private var customBackgroundStatusText: String {
        if theme.usesCustomBackground {
            return "Your imported picture is the app background."
        }
        if theme.hasCustomBackgroundImage {
            return "Imported picture saved. Turn on Use Custom Background to show it."
        }
        // No description sentence: only status is shown.
        return ""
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

    @ViewBuilder
    private var performanceRows: some View {
        // Standard perfect toggle via toggleRow (Toggle("") +
        // labelsHidden); it only looked different because it sat
        // alone in a detached pill section.
        toggleRow(
            title: "App Performance Overlay",
            isOn: $appPerformanceOverlayEnabled
        )
        .id(AppearanceSettingsSearchTarget.appPerformanceOverlay.anchorID)
    }

    @ViewBuilder
    private var layoutAndDetailsRows: some View {
        // Show Bookmarks lives directly in this main Appearance
        // card under Layout & Details, not on a separate Library
        // page (user 2027-01-02). Same toggleRow (Toggle("") +
        // labelsHidden, single label), same persisted key/default
        // the Library tab reads; no description. The tvOS-only
        // Collection Layout picker that shared that page moves
        // with it so no setting is dropped.
        toggleRow(
            title: "Show Bookmarks",
            isOn: $showsBookmarksSection
        )
        .id(AppearanceSettingsSearchTarget.libraryBookmarks.anchorID)

#if os(tvOS)
        GlassDivider(leadingInset: 18)

        settingRow(
            title: "Collection Layout"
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

        GlassDivider(leadingInset: 18)

        NavigationLink {
            AppearanceSettingsSubpage(title: "Media Detail Layout", sectionKey: "mediaDetailLayout", initialSearchTarget: initialSearchTarget) {
                mediaDetailSection
            }
        } label: {
            HStack(spacing: 12) {
                appearanceCategoryLabel(
                    title: "Media Detail Layout",
                    systemImage: "rectangle.3.group"
                )
                Spacer(minLength: 12)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.3))
            }
            .lunaSettingsGlassRow()
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var resetRows: some View {
            Button(action: resetAppearance) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset Appearance")
                            .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                            .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
                    }
                    Spacer()
                    Image(systemName: "arrow.counterclockwise")
                        .foregroundColor(accent)
                }
            }
            .buttonStyle(.plain)
            .lunaSettingsGlassRow()
    }

    private var mediaDetailSection: some View {
        GlassSection {
            VStack(alignment: .leading, spacing: 0) {
            // Group heading INSIDE the one GlassSection card (like
            // Appearance and Anime Filters), never a List section
            // header: that collapsed the subpage top layout, title
            // overlapping the status bar and back orb over this
            // heading (repeat 2027-01-01 21:59 screenshot).
            LunaSettingsGroupHeader("Media Detail Page")
            // Reorder is explicit up/down buttons on every
            // platform (the tvOS construction): List onMove only
            // exists inside a List, and the per-row List card is
            // what did not follow Pandora. Same move/save path.
            ForEach(Array(mediaDetailDisplayElements.enumerated()), id: \.element.id) { index, element in
                if index > 0 { GlassDivider(leadingInset: 18) }
                HStack(spacing: 18) {
                    mediaDetailElementRow(element)
                    VStack(spacing: 8) {
                        Button {
                            moveMediaDetailElement(at: index, by: -1)
                        } label: {
                            Label("Move Up", systemImage: "chevron.up")
                                .labelStyle(.iconOnly)
                                .foregroundColor(accent)
                        }
                        .buttonStyle(.plain)
                        .disabled(index == 0)

                        Button {
                            moveMediaDetailElement(at: index, by: 1)
                        } label: {
                            Label("Move Down", systemImage: "chevron.down")
                                .labelStyle(.iconOnly)
                                .foregroundColor(accent)
                        }
                        .buttonStyle(.plain)
                        .disabled(index == mediaDetailDisplayElements.count - 1)
                    }
                }
                .lunaSettingsGlassRow()
                .id(element == .similarTitles
                    ? AppearanceSettingsSearchTarget.similarTitles.anchorID
                    : "media-detail-element-\(element.id)")
            }

            GlassDivider(leadingInset: 18)

            toggleRow(
                title: "Show Age Rating",
                isOn: $mediaDetailAgeRatingEnabled
            )
            .id(AppearanceSettingsSearchTarget.ageRating.anchorID)

            GlassDivider(leadingInset: 18)

            toggleRow(
                title: "Hide episodes with unknown air dates",
                isOn: $hideEpisodesWithUnknownAirDates
            )
            .accessibilityIdentifier("mediaDetail.hideEpisodesWithUnknownAirDates")
            .id(AppearanceSettingsSearchTarget.hideEpisodesWithUnknownAirDates.anchorID)

            GlassDivider(leadingInset: 18)

            toggleRow(
                title: "Hide episodes that have not released yet",
                isOn: hideUnreleasedEpisodesBinding
            )
            .accessibilityIdentifier("mediaDetail.hideUnreleasedEpisodes")
            .id(AppearanceSettingsSearchTarget.showUnairedEpisodes.anchorID)

            GlassDivider(leadingInset: 18)

            Button(action: resetMediaDetailElements) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset Media Detail Layout")
                            .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                            .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
                    }
                    Spacer()
                    Image(systemName: "arrow.counterclockwise")
                        .foregroundColor(accent)
                }
            }
            .buttonStyle(.plain)
            .lunaSettingsGlassRow()
            }
        }
    }

    /// Elements shown for reordering: tvOS hides Trailers (its
    /// long-standing behaviour); other platforms show all.
    private var mediaDetailDisplayElements: [MediaDetailElement] {
#if os(tvOS)
        tvMediaDetailElements
#else
        mediaDetailElements
#endif
    }

#if os(tvOS)
    private var tvMediaDetailElements: [MediaDetailElement] {
        mediaDetailElements.filter { $0 != .trailers }
    }

#endif

    private func appearanceCategoryLabel(
        title: String,
        systemImage: String
    ) -> some View {
        HStack(spacing: 12) {
            KitsuneSettingsIcon(icon: systemImage)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                    .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
            }
        }
    }

    private func settingRow<Trailing: View>(
        title: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                    .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
            }
            Spacer()
            trailing()
        }
        .lunaSettingsGlassRow()
    }

    private func toggleRow(title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                    .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .accessibilityLabel(title)
                .tint(KitsuneVisualTheme.kitsune.toggleTint)
        }
        .lunaSettingsGlassRow()
    }

    private func sliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                        .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
                }
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(.caption)
                    .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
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
                .tint(KitsuneVisualTheme.kitsune.accent)
#endif
        }
        .padding(.vertical, 2)
    }

    private func mediaDetailElementRow(_ element: MediaDetailElement) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(element.displayName)
                    .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                    .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
                Text(isMediaDetailElementVisible(element) ? "Visible" : "Hidden")
                    .font(.caption)
                    .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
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
            .tint(KitsuneVisualTheme.kitsune.toggleTint)
        }
    }

    private func reloadMediaDetailElements() {
        mediaDetailElements = MediaDetailElement.orderedElements()
        hiddenMediaDetailElements = MediaDetailElement.hiddenElements()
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
            // Anime Filters construction: ScrollView + GlassSection
            // cards. The heading is in-flow below the navigation
            // bar (safe area), with extra top padding so Media
            // Detail Layout's title clears the status bar and the
            // back orb never overlaps the heading (repeat
            // 2027-01-01: in a List it overlapped both).
            LunaSettingsGlassPage {
                LunaScrollingPageHeading(title)
                    .padding(.top, 28)
                content
            }
            .lunaHideScrollIndicators()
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
        .lunaSilverSettingsLining()
    }
}


