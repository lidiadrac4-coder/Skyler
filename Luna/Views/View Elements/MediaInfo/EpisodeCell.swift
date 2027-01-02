//
//  EpisodeCell.swift
//  Sora
//
//  Created by Francesco on 07/08/25.
//

import SwiftUI
import Kingfisher

struct EpisodeCell: View {
    let episode: TMDBEpisode
    let showId: Int
    let showTitle: String
    let showPosterURL: String?
    let progress: Double
    let isSelected: Bool
    let onTap: () -> Void
    let onMarkWatched: () -> Void
    let onResetProgress: () -> Void
    var onDownload: (() -> Void)? = nil
    var playbackContext: EpisodePlaybackContext? = nil
    var isAnimeContent: Bool = false
    var showsSpanishDubBadge: Bool = false
    var episodeClassification: AnimeEpisodeClassification = .unknown
    var showsWatchProgress: Bool = true
    var dubLanguages: Set<String> = []
    var englishDubColor: Color = .blue
    var spanishDubColor: Color = .orange

    private var resolvedDubLanguages: Set<String> {
        var languages = dubLanguages
        if episode.isEnglishDubbed == true { languages.insert("english") }
        if episode.isSpanishDubbed == true { languages.insert("spanish") }
        return languages
    }

    /// Dub status belongs in the language badges, never in the episode title.
    /// Strip only known provider-added presentation prefixes.
    private var displayEpisodeTitle: String {
        let title = episode.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["EN Dub ·", "ES Dub ·", "English Dub ·", "Spanish Dub ·"]
        for prefix in prefixes where title.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil {
            return String(title.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return title
    }

    /// Language badges as clear-glass gold-lined capsules with
    /// gold serif letters — no solid colour fills on episode
    /// cards (Pandora redesign). englishDubColor/spanishDubColor
    /// remain in the API for call-site compatibility.
    @ViewBuilder
    private var dubLanguageBadges: some View {
        if (isAnimeContent || showsSpanishDubBadge) && !resolvedDubLanguages.isEmpty {
            HStack(spacing: 4) {
                if resolvedDubLanguages.contains("english") {
                    dubBadge("EN")
                }
                if resolvedDubLanguages.contains("spanish") {
                    dubBadge("ES")
                }
            }
        }
    }

    private func dubBadge(_ text: String) -> some View {
        Text(text)
            .font(KitsuneVisualTheme.kitsune.headingFont(size: 10))
            .fontWeight(.bold)
            .tracking(1.0)
            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .lunaPandoraGlass(
                in: Capsule(style: .continuous),
                tint: Color.clear,
                interactive: false,
                realGlass: false,
                lining: .gold
            )
    }

    private var showsClassificationBadge: Bool {
        playbackContext?.unitProjection == nil && (episodeClassification == .filler || episodeClassification == .mixed)
    }

    private var featureMovieID: Int? {
        guard playbackContext?.hasTrustedUnitProjection(showID: showId) == true else { return nil }
        return playbackContext?.unitProjection?.tmdbMovieID
    }

    @State private var isWatched: Bool = false
    @State private var isDownloaded: Bool = false
#if !os(tvOS)
    @State private var activeDownloadStatus: DownloadStatus?
#endif

    @State private var downloadStateRefreshTask: Task<Void, Never>?
    @State private var progressValue: Double = 0
    @AppStorage(MediaDetailPlatformDefaults.horizontalEpisodeListKey) private var horizontalEpisodeList = MediaDetailPlatformDefaults.prefersHorizontalEpisodes
    @ObservedObject private var theme = LunaTheme.shared

    private var horizontalCellWidth: CGFloat {
#if os(macOS)
        280
#else
        240 * iPadScaleSmall
#endif
    }
    private var horizontalImageHeight: CGFloat {
#if os(macOS)
        157.5
#else
        135 * iPadScaleSmall
#endif
    }
    private var horizontalTitleHeight: CGFloat { 18 }
    // Title row, episode title and a two-line synopsis.
    private var horizontalDetailsHeight: CGFloat { 88 }

    /// Real episode synopsis only (TMDB/AniList overview carried
    /// on the episode); nil hides the block — never fabricated.
    private var episodeSynopsis: String? {
        let trimmed = episode.overview?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    @ViewBuilder
    private func synopsisText(size: CGFloat, lineLimit: Int) -> some View {
        if let episodeSynopsis {
            Text(episodeSynopsis)
                .font(KitsuneVisualTheme.kitsune.headingFont(size: size))
                .foregroundColor(KitsuneVisualTheme.kitsune.primaryText.opacity(0.84))
                .lineSpacing(2)
                .lineLimit(lineLimit)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    private var horizontalCellHeight: CGFloat { horizontalImageHeight + 8 + horizontalDetailsHeight }

    private struct EpisodePlayButtonModifier: ViewModifier {
        @ViewBuilder
        func body(content: Content) -> some View {
#if os(tvOS)
            content.buttonStyle(TVMediaCardButtonStyle())
#else
            content.buttonStyle(PlainButtonStyle())
#endif
        }
    }

    var body: some View {
#if os(macOS)
        if horizontalEpisodeList {
            horizontalLayout
        } else {
            iPadGridLayout
        }
#else
        if horizontalEpisodeList {
            horizontalLayout
        } else if isIPad {
            iPadGridLayout
        } else {
            verticalLayout
        }
#endif
    }

    @MainActor private var iPadGridLayout: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .topTrailing) {
                    KFImage(URL(string: episode.fullStillURL ?? ""))

                        .setProcessor(DownsamplingImageProcessor(size: mediaImageDecodeSize(width: 420, height: 236)))
                        .placeholder {
                            Rectangle()
                                .fill(Color.white.opacity(0.08))
                                .overlay(
                                    Image(systemName: "tv")
                                        .font(.title2)
                                        .foregroundColor(.white.opacity(0.65))
                                )
                        }
                        .resizable()
                        .aspectRatio(16/9, contentMode: .fill)
                        .frame(maxWidth: .infinity)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                    if isWatched {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .heavy))
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                            .frame(width: 25, height: 25)
                            .background {
                                LunaPandoraGlassSurface(
                                    shape: Circle(),
                                    tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                                    lining: .gold,
                                    realGlass: true
                                )
                            }
                            .padding(9)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isDownloaded {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                            .frame(width: 25, height: 25)
                            .background {
                                LunaPandoraGlassSurface(
                                    shape: Circle(),
                                    tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                                    lining: .gold,
                                    realGlass: true
                                )
                            }
                            .padding(9)
                    }
                }
                .overlay(alignment: .bottom) {
                    if showsWatchProgress && progressValue > 0 && progressValue < 0.85 {
                        ProgressView(value: progressValue)
                            .progressViewStyle(LinearProgressViewStyle(tint: KitsuneVisualTheme.kitsune.accent))
                            .frame(height: 4)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 7)
                    }
                }
                .overlay(
                    // Gold lining around each episode still;
                    // stronger solid gold when selected.
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            isSelected
                                ? AnyShapeStyle(KitsuneVisualTheme.kitsune.accent)
                                : AnyShapeStyle(LunaGlassLining.gold.gradient),
                            lineWidth: isSelected ? 2 : 0.9
                        )
                )
                .shadow(color: .black.opacity(0.26), radius: 8, x: 0, y: 4)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Text("EPISODE \(episode.episodeNumber)")
                            .font(KitsuneVisualTheme.kitsune.headingFont(size: 12))
                            .fontWeight(.bold)
                            .tracking(1.8)
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent)

                        dubLanguageBadges

                        if showsClassificationBadge {
                            fillerBadge
                        }

                        Spacer(minLength: 8)

                        if let runtime = episode.runtime, runtime > 0 {
                            HStack(spacing: 4) {
                                Image(systemName: "clock")
                                    .font(.system(size: 11))
                                Text(episode.runtimeFormatted)
                                    .font(KitsuneVisualTheme.kitsune.headingFont(size: 13))
                                    .italic()
                            }
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent.opacity(0.92))
                        }
                    }
                    .font(.caption2)

                    if !displayEpisodeTitle.isEmpty {
                        Text(displayEpisodeTitle)
                            .font(KitsuneVisualTheme.kitsune.headingFont(size: 18))
                            .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    synopsisText(size: 14, lineLimit: 3)
                }
                .padding(.horizontal, 2)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(12)
            // Clear/uncoloured real liquid glass with the single
            // continuous gold lining surrounding the card (no
            // colour tint), radius 24 matching the Anime Filters
            // section surface it sits inside.
            .lunaPandoraGlass(
                in: RoundedRectangle(cornerRadius: 24, style: .continuous),
                tint: Color.clear,
                interactive: false,
                realGlass: true,
                lining: .gold
            )
            .contentShape(Rectangle())
        }
        .modifier(EpisodePlayButtonModifier())
#if !os(tvOS)
        .contextMenu {
            episodeContextMenu
        }
#endif
        .onAppear {
            progressValue = progress
            loadEpisodeProgress()
            refreshDownloadState()
        }
        .onReceive(ProgressManager.shared.$episodeProgressList) { entries in
            handleEpisodeProgressListChange(entries)
        }
        .onReceive(ProgressManager.shared.$movieProgressList) { _ in
            if featureMovieID != nil { loadEpisodeProgress() }
        }
#if !os(tvOS)
        .onReceive(DownloadManager.shared.availability.$revision) { _ in
            scheduleDownloadStateRefresh()
        }
#endif
        .preferredColorScheme(.dark)
    }

    @MainActor private var horizontalLayout: some View {
        Group {
            VStack(alignment: .leading, spacing: isTvOS ? 10 : 0) {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    KFImage(URL(string: episode.fullStillURL ?? ""))

                        .setProcessor(DownsamplingImageProcessor(size: mediaImageDecodeSize(width: horizontalCellWidth, height: horizontalImageHeight)))
                        .placeholder {
                            Rectangle()
                                .fill(Color.white.opacity(0.08))
                                .overlay(
                                    Image(systemName: "tv")
                                        .font(.title2)
                                        .foregroundColor(.white.opacity(0.7))
                                )
                        }
                        .resizable()
                        .aspectRatio(16/9, contentMode: .fill)
                        .frame(width: horizontalCellWidth, height: horizontalImageHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            // Gold lining around each episode still;
                            // stronger solid gold when selected.
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(
                                    isSelected
                                        ? AnyShapeStyle(KitsuneVisualTheme.kitsune.accent)
                                        : AnyShapeStyle(LunaGlassLining.gold.gradient),
                                    lineWidth: isSelected ? 2 : 0.9
                                )
                        )

                    if showsWatchProgress && progressValue > 0 && progressValue < 0.85 {
                        VStack {
                            Spacer()
                            ProgressView(value: progressValue)
                                .progressViewStyle(LinearProgressViewStyle(tint: KitsuneVisualTheme.kitsune.accent))
                                .frame(height: 3)
                                .padding(.horizontal, 4)
                                .padding(.bottom, 4)
                        }
                        .frame(width: horizontalCellWidth, height: horizontalImageHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }

                    if isDownloaded || isWatched {
                        HStack {
                            if isDownloaded {
                                VStack {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                                        .shadow(radius: 2)
                                    Spacer()
                                }
                            }
                            Spacer()
                            if isWatched {
                                VStack {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                                        .shadow(radius: 2)
                                    Spacer()
                                }
                            }
                        }
                        .padding(6)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("EPISODE \(episode.episodeNumber)")
                            .font(KitsuneVisualTheme.kitsune.headingFont(size: 11))
                            .fontWeight(.bold)
                            .tracking(1.8)
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent)

                        dubLanguageBadges

                        if showsClassificationBadge {
                            fillerBadge
                        }

                        Spacer()

                        HStack {
                            HStack(spacing: 4) {
                                if let runtime = episode.runtime, runtime > 0 {
                                    Image(systemName: "clock")
                                        .font(.system(size: 10))
                                    Text(episode.runtimeFormatted)
                                        .font(KitsuneVisualTheme.kitsune.headingFont(size: 12))
                                        .italic()
                                }
                            }
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent.opacity(0.92))
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        // Clear-glass runtime capsule with the
                        // same single gold lining.
                        .lunaLiquidGlass(
                            in: Capsule(style: .continuous),
                            tint: Color.clear,
                            fallbackMaterial: .ultraThinMaterial,
                            interactive: false,
                            showsLining: true,
                            realGlass: true
                        )
                    }

                    if !displayEpisodeTitle.isEmpty {
                        Text(displayEpisodeTitle)
                            .font(KitsuneVisualTheme.kitsune.headingFont(size: 16))
                            .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                            .lineLimit(1)
                            .frame(height: horizontalTitleHeight, alignment: .top)
                    } else {
                        Color.clear
                            .frame(height: horizontalTitleHeight)
                    }

                    synopsisText(size: 13, lineLimit: 2)
                }
                .frame(width: horizontalCellWidth, height: horizontalDetailsHeight, alignment: .topLeading)
            }
            .frame(width: horizontalCellWidth, height: horizontalCellHeight, alignment: .topLeading)
            .padding(10)
            // Each episode is an independent clear/uncoloured
            // glass card with its own continuous gold lining
            // (was silver — silver is posters/Downloads only),
            // radius 24 matching the section surface.
            .lunaPandoraGlass(
                in: RoundedRectangle(cornerRadius: 24, style: .continuous),
                tint: Color.clear,
                interactive: false,
                realGlass: true,
                lining: .gold
            )
            .contentShape(Rectangle())
        }
        .modifier(EpisodePlayButtonModifier())
#if os(tvOS)
        .contextMenu {
            episodeContextMenu
        }
#endif
            }
        }
#if !os(tvOS)
        .contextMenu {
            episodeContextMenu
        }
#endif
        .onAppear {
            progressValue = progress
            loadEpisodeProgress()
            refreshDownloadState()
        }
        .onReceive(ProgressManager.shared.$episodeProgressList) { entries in
            handleEpisodeProgressListChange(entries)
        }
        .onReceive(ProgressManager.shared.$movieProgressList) { _ in
            if featureMovieID != nil { loadEpisodeProgress() }
        }
#if !os(tvOS)
        .onReceive(DownloadManager.shared.availability.$revision) { _ in
            scheduleDownloadStateRefresh()
        }
#endif
        .preferredColorScheme(.dark)
    }

    @MainActor private var verticalLayout: some View {
        Group {
            VStack(alignment: .leading, spacing: isTvOS ? 10 : 0) {
        Button(action: onTap) {
            // Pandora episode card: clear-glass number orb left,
            // gold serif title, clock + italic runtime, synopsis
            // (real overview, ~3 lines), circular glass play orb
            // right, all inside one clear-glass card with the
            // continuous gold lining. Downloaded/watched marks
            // preserved in gold/cream.
            HStack(alignment: .top, spacing: isTvOS ? 24 : 16) {
                ZStack(alignment: .topTrailing) {
                    Text("\(episode.episodeNumber)")
                        .font(KitsuneVisualTheme.kitsune.headingFont(size: isTvOS ? 34 : 22))
                        .fontWeight(.bold)
                        .foregroundColor(isSelected
                            ? Color(red: 0.10, green: 0.07, blue: 0.02)
                            : KitsuneVisualTheme.kitsune.accent)
                        .frame(width: isTvOS ? 84 : 56, height: isTvOS ? 84 : 56)
                        .background {
                            if isSelected {
                                Circle().fill(
                                    LinearGradient(
                                        colors: [
                                            Color(red: 0.98, green: 0.86, blue: 0.55),
                                            KitsuneVisualTheme.kitsune.accent,
                                            Color(red: 0.72, green: 0.52, blue: 0.22)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                            } else {
                                LunaPandoraGlassSurface(
                                    shape: Circle(),
                                    tint: Color.clear,
                                    lining: .gold,
                                    realGlass: false
                                )
                            }
                        }
                        .overlay {
                            Circle()
                                .strokeBorder(KitsuneVisualTheme.kitsune.border.opacity(0.35), lineWidth: 0.7)
                                .padding(3)
                                .allowsHitTesting(false)
                        }
                    if isDownloaded {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                            .offset(x: 4, y: -4)
                    } else if isWatched {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                            .offset(x: 4, y: -4)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    if !displayEpisodeTitle.isEmpty {
                        Text(displayEpisodeTitle)
                            .font(KitsuneVisualTheme.kitsune.headingFont(size: isTvOS ? 30 : 19))
                            .fontWeight(isSelected ? .bold : .medium)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .foregroundColor(isSelected
                                ? KitsuneVisualTheme.kitsune.accent
                                : KitsuneVisualTheme.kitsune.primaryText)
                    }
                    HStack(spacing: 8) {
                        if let runtime = episode.runtime, runtime > 0 {
                            HStack(spacing: 4) {
                                Image(systemName: "clock")
                                    .font(.system(size: isTvOS ? 18 : 12))
                                Text(episode.runtimeFormatted)
                                    .font(KitsuneVisualTheme.kitsune.headingFont(size: isTvOS ? 22 : 14))
                                    .italic()
                            }
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent.opacity(0.92))
                        }
                        dubLanguageBadges
                        if showsClassificationBadge {
                            fillerBadge
                        }
                    }
                    synopsisText(size: isTvOS ? 20 : 14, lineLimit: 3)
                    if showsWatchProgress && progressValue > 0 && progressValue < 0.85 {
                        ProgressView(value: progressValue)
                            .progressViewStyle(LinearProgressViewStyle(tint: KitsuneVisualTheme.kitsune.accent))
                            .frame(height: 3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "play.fill")
                    .font(.system(size: isTvOS ? 22 : 15, weight: .bold))
                    .foregroundColor(isSelected
                        ? Color(red: 0.10, green: 0.07, blue: 0.02)
                        : KitsuneVisualTheme.kitsune.primaryText)
                    .offset(x: 1)
                    .frame(width: isTvOS ? 72 : 50, height: isTvOS ? 72 : 50)
                    .background {
                        if isSelected {
                            Circle().fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.98, green: 0.86, blue: 0.55),
                                        KitsuneVisualTheme.kitsune.accent,
                                        Color(red: 0.72, green: 0.52, blue: 0.22)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        } else {
                            LunaPandoraGlassSurface(
                                shape: Circle(),
                                tint: Color.clear,
                                lining: .gold,
                                realGlass: false
                            )
                        }
                    }
                    .overlay {
                        Circle()
                            .strokeBorder(KitsuneVisualTheme.kitsune.border.opacity(0.35), lineWidth: 0.7)
                            .padding(3)
                            .allowsHitTesting(false)
                    }
                    .accessibilityHidden(true)
            }
            .padding(isTvOS ? 24 : 18)
            // Clear/uncoloured glass card with the single
            // continuous gold lining surrounding it, radius 24
            // matching the Anime Filters section surface. The
            // blur-free glass texture (realGlass: false) keeps
            // long-season scrolling at full frame rate: a live
            // glassEffect backdrop pass on every row was the
            // scroll-lag cause; the sheen + lining still read as
            // liquid glass over the section surface.
            .lunaPandoraGlass(
                in: RoundedRectangle(cornerRadius: 24, style: .continuous),
                tint: Color.clear,
                interactive: false,
                realGlass: false,
                lining: .gold
            )
        }
        .modifier(EpisodePlayButtonModifier())
#if os(tvOS)
        .contextMenu {
            episodeContextMenu
        }
#endif
            }
        }
#if !os(tvOS)
        .contextMenu {
            episodeContextMenu
        }
#endif
        .onAppear {
            progressValue = progress
            loadEpisodeProgress()
            refreshDownloadState()
        }
        .onReceive(ProgressManager.shared.$episodeProgressList) { entries in
            handleEpisodeProgressListChange(entries)
        }
        .onReceive(ProgressManager.shared.$movieProgressList) { _ in
            if featureMovieID != nil { loadEpisodeProgress() }
        }
#if !os(tvOS)
        .onReceive(DownloadManager.shared.availability.$revision) { _ in
            scheduleDownloadStateRefresh()
        }
#endif
        .preferredColorScheme(.dark)
    }

    private var fillerBadge: some View {
        Text((episodeClassification == .mixed ? "Mixed" : "Filler").uppercased())
            .font(KitsuneVisualTheme.kitsune.headingFont(size: 10))
            .fontWeight(.bold)
            .tracking(1.0)
            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .lunaPandoraGlass(
                in: Capsule(style: .continuous),
                tint: Color.clear,
                interactive: false,
                realGlass: false,
                lining: .gold
            )
            .accessibilityLabel(episodeClassification == .mixed ? "Mixed canon and filler episode" : "Filler episode")
    }

    private var episodeContextMenu: some View {
        Group {
            Button(action: onTap) {
                Label("Play", systemImage: "play.fill")
            }

#if !os(tvOS)
            if let onDownload = onDownload {
                let completedDownload = DownloadManager.shared.completedEpisodeDownloadItem(
                    tmdbId: showId,
                    seasonNumber: episode.seasonNumber,
                    episodeNumber: episode.episodeNumber,
                    playbackContext: playbackContext
                )
                let activeDownload = DownloadManager.shared.activeEpisodeDownloadItem(
                    tmdbId: showId,
                    seasonNumber: episode.seasonNumber,
                    episodeNumber: episode.episodeNumber,
                    playbackContext: playbackContext
                )

                if let completedDownload {
                    Button(role: .destructive, action: {
                        DownloadManager.shared.removeDownload(
                            id: completedDownload.id,
                            deleteFile: true
                        )
                    }) {
                        Label("Remove Download", systemImage: "trash")
                    }
                } else if activeDownloadStatus == nil && activeDownload == nil {
                    Button(action: onDownload) {
                        Label("Download", systemImage: "arrow.down.circle")
                    }
                }
            }
#endif

            if episode.episodeNumber > 1 {
                Button(action: {
                    ProgressManager.shared.markPreviousEpisodesAsWatched(
                        showId: showId,
                        seasonNumber: episode.seasonNumber,
                        episodeNumber: episode.episodeNumber,
                        playbackContext: playbackContext,
                        isAnime: isAnimeContent
                    )
                    refreshProgressState()
                }) {
                    Label("Mark Previous as Watched", systemImage: "chevron.left.slash.chevron.right")
                }

                Button(action: {
                    ProgressManager.shared.markPreviousEpisodesAsUnwatched(
                        showId: showId,
                        seasonNumber: episode.seasonNumber,
                        episodeNumber: episode.episodeNumber,
                        playbackContext: playbackContext
                    )
                    refreshProgressState()
                }) {
                    Label("Mark Previous as Not Watched", systemImage: "arrow.uturn.backward")
                }
            }

            if isWatched {
                Button(action: {
                    if featureMovieID == nil {
                        ProgressManager.shared.markEpisodeAsUnwatched(
                            showId: showId,
                            seasonNumber: episode.seasonNumber,
                            episodeNumber: episode.episodeNumber,
                            playbackContext: playbackContext
                        )
                    }
                    onResetProgress()
                    isWatched = false
                    refreshProgressState()
                }) {
                    Label("Mark as Not Watched", systemImage: "eye.slash")
                }
            } else {
                Button(action: {
                    onMarkWatched()
                    isWatched = true
                    progressValue = 1
                }) {
                    Label("Mark as Watched", systemImage: "checkmark.circle")
                }
            }

            if progressValue > 0 {
                Button(action: {
                    if featureMovieID == nil {
                        ProgressManager.shared.resetEpisodeProgress(
                            showId: showId,
                            seasonNumber: episode.seasonNumber,
                            episodeNumber: episode.episodeNumber,
                            playbackContext: playbackContext
                        )
                    }
                    onResetProgress()
                    isWatched = false
                    progressValue = 0
                }) {
                    Label("Reset Progress", systemImage: "arrow.counterclockwise")
                }
            }
        }
    }

    private func loadEpisodeProgress() {
        refreshProgressState()
        let newProgress = featureMovieID.map {
            ProgressManager.shared.getMovieProgress(movieId: $0, title: episode.name)
        } ?? ProgressManager.shared.getEpisodeProgress(
            showId: showId,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            playbackContext: playbackContext
        )
        if abs(progressValue - newProgress) > 0.001 {
            progressValue = newProgress
        }
    }

    private func handleEpisodeProgressListChange(_ entries: [EpisodeProgressEntry]) {
        let hasRelevantEntry = entries.contains {
            $0.showId == showId &&
            $0.seasonNumber == episode.seasonNumber &&
            $0.episodeNumber == episode.episodeNumber
        }
        guard hasRelevantEntry || isWatched || progressValue > 0 else { return }
        loadEpisodeProgress()
    }

    private func refreshProgressState() {
        let newValue = featureMovieID.map {
            ProgressManager.shared.isMovieWatched(movieId: $0)
        } ?? ProgressManager.shared.isEpisodeWatched(
            showId: showId,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            playbackContext: playbackContext
        )
        if isWatched != newValue {
            isWatched = newValue
        }
    }

    private func refreshDownloadState() {

#if !os(tvOS)
        let present = DownloadManager.shared.completedEpisodeDownloadItem(
            tmdbId: showId,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            playbackContext: playbackContext
        ) != nil
        activeDownloadStatus = DownloadManager.shared.activeEpisodeDownloadItem(
            tmdbId: showId,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            playbackContext: playbackContext
        )?.status
#else

        let present = false
#endif
        if isDownloaded != present {
            isDownloaded = present
        }
    }

    private func scheduleDownloadStateRefresh() {
        downloadStateRefreshTask?.cancel()
        downloadStateRefreshTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            refreshDownloadState()
        }
    }
}
