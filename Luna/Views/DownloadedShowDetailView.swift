import SwiftUI
import Kingfisher
import AVKit

struct DownloadedShowDetailView: View {
    let showTitle: String
    let tmdbId: Int
    let posterURL: String?
    let seasons: [DownloadedSeasonGroup]

    @StateObject private var downloadManager = DownloadManager.shared

    @ObservedObject private var contentFilter = TMDBContentFilter.shared
    @ObservedObject private var theme = LunaTheme.shared
    @State private var showingDeleteConfirmation = false
    @State private var itemToDelete: DownloadItem?

    @State private var kidsAccessResolved = false
    @State private var kidsBlocked = false
    @State private var kidsFilterTask: Task<Void, Never>?
#if os(iOS)
    @Environment(\.lunaWindowSceneSessionIdentifier) private var presentationSceneIdentifier
#endif

    struct DownloadedSeasonGroup: Identifiable {
        var id: Int { seasonNumber }
        let seasonNumber: Int
        var episodes: [DownloadItem]
    }

    var body: some View {
        Group {
            if contentFilter.isKidsProfileActive && (kidsBlocked || !kidsAccessResolved) {
                kidsGateStatus(isResolving: !kidsAccessResolved)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        headerView

                        VStack(spacing: 16) {
                            ForEach(seasons) { season in
                                seasonSection(season)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                        .padding(.bottom, 32)
                    }
                }
                .lunaNoScrollEdgeBlur()
            }
        }
        .lunaPageTitle(showTitle)
        .background(SettingsGradientBackground(
            allowsAnimatedBackground: ProfileSettingsStore.active.object(forKey: AmbientBackgroundSettings.downloadsBackgroundKey) == nil ? true : ProfileSettingsStore.active.bool(forKey: AmbientBackgroundSettings.downloadsBackgroundKey)
        ).ignoresSafeArea())
        .onAppear { refreshKidsAccess() }
        .onDisappear {
            kidsFilterTask?.cancel()
            kidsFilterTask = nil
        }
        .onChangeComp(of: contentFilter.isKidsProfileActive) { _, _ in refreshKidsAccess() }
        .onChangeComp(of: contentFilter.maturityRatingRevision) { _, _ in refreshKidsAccess() }

        .onReceive(NotificationCenter.default.publisher(for: .activeProfileDidChange)) { _ in
            refreshKidsAccess()
        }
        .adaptiveConfirmationDialog(
            "Delete Episode",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            if let item = itemToDelete {
                Button("Delete", role: .destructive) {
                    downloadManager.removeDownload(id: item.id, deleteFile: true)
                }
            }
            Button("Cancel", role: .cancel) {
                itemToDelete = nil
            }
        } message: {
            Text("This downloaded episode will be permanently removed.")
        }
    }

    @ViewBuilder
    private func kidsGateStatus(isResolving: Bool) -> some View {
        VStack(spacing: 16) {
            if isResolving {
                LunaLoadingIndicator()
                    .scaleEffect(1.5)
                Text("Checking this title...")
                    .font(.callout)
                    .foregroundColor(.secondary)
            } else {
                Image(systemName: "lock.fill")
                    .font(.system(size: 48))
                    .foregroundColor(.secondary)
                Text("Not available on this profile")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func refreshKidsAccess() {
        kidsFilterTask?.cancel()
        guard ProfileManager.shared.isKidsModeActive else {
            kidsBlocked = false
            kidsAccessResolved = true
            return
        }
        kidsAccessResolved = false

        let persistedDetails = seasons.flatMap(\.episodes).compactMap(\.kidsPolicyDetails).first

        let initiatingProfileID = ProfileManager.shared.activeProfileID
        kidsFilterTask = Task { @MainActor in
            let allowed = await TMDBContentFilter.shared.kidsPolicyAllowsPlayback(
                isMovie: false,
                id: tmdbId,
                title: showTitle,
                persistedDetails: persistedDetails
            )
            guard !Task.isCancelled,
                  ProfileManager.shared.activeProfileID == initiatingProfileID else { return }
            kidsBlocked = !allowed
            kidsAccessResolved = true
        }
    }

    private var headerView: some View {
        HStack(spacing: 16) {
            KFImage(URL(string: posterURL ?? ""))
                .placeholder {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.gray.opacity(0.3))
                        .overlay(
                            Image(systemName: "film")
                                .font(.largeTitle)
                                .foregroundColor(.gray)
                        )
                }
                .resizable()
                .aspectRatio(2/3, contentMode: .fill)
                .frame(width: 120 * iPadScaleSmall, height: 180 * iPadScaleSmall)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    if theme.usesKitsuneTheme {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(KitsuneVisualTheme.kitsune.border.opacity(0.65), lineWidth: 0.9)
                            .allowsHitTesting(false)
                    }
                }
                .shadow(radius: 8)

            VStack(alignment: .leading, spacing: 8) {
                // The single visible title: Kitsune serif (cream-to-gold
                // gradient, as the former top heading) in the place the
                // regular bold title beside the poster used to occupy.
                Text(showTitle)
                    .font(theme.usesKitsuneTheme
                        ? KitsuneVisualTheme.kitsune.headingFont(size: 26)
                        : .title2.weight(.bold))
                    .foregroundStyle(
                        theme.usesKitsuneTheme
                            ? AnyShapeStyle(LinearGradient(
                                colors: [
                                    KitsuneVisualTheme.kitsune.primaryText,
                                    KitsuneVisualTheme.kitsune.accent
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ))
                            : AnyShapeStyle(Color.white)
                    )
                    .shadow(color: Color.black.opacity(theme.usesKitsuneTheme ? 0.75 : 0), radius: 5, x: 0, y: 2)
                    .shadow(color: Color(red: 0.05, green: 0.05, blue: 0.16).opacity(theme.usesKitsuneTheme ? 0.9 : 0), radius: 12, x: 0, y: 0)
                    .lineLimit(3)
                    .accessibilityAddTraits(.isHeader)

                let totalEps = seasons.reduce(0) { $0 + $1.episodes.count }
                let totalSeasons = seasons.count

                Text("\(totalSeasons) season\(totalSeasons == 1 ? "" : "s") • \(totalEps) episode\(totalEps == 1 ? "" : "s")")
                    .font(theme.usesKitsuneTheme ? KitsuneVisualTheme.kitsune.descriptionFont : .subheadline)
                    .foregroundColor(theme.usesKitsuneTheme ? KitsuneVisualTheme.kitsune.secondaryText : .secondary)

                let totalSize = seasons.flatMap(\.episodes).reduce(Int64(0)) { $0 + $1.totalBytes }
                Text(DownloadByteCountFormatter.string(fromByteCount: totalSize))
                    .font(.caption)
                    .foregroundColor(theme.usesKitsuneTheme ? KitsuneVisualTheme.kitsune.secondaryText : .secondary)

            }

            Spacer()
        }
        .padding(16)
    }

    private func seasonSection(_ season: DownloadedSeasonGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Always show the season label, including when only one season
            // has downloaded episodes in this show folder.
            Text("Season \(season.seasonNumber)")
                .font(theme.usesKitsuneTheme
                    ? KitsuneVisualTheme.kitsune.headingFont(size: 21)
                    : .headline.weight(.bold))
                .foregroundStyle(
                    theme.usesKitsuneTheme
                        ? AnyShapeStyle(LinearGradient(
                            colors: [
                                KitsuneVisualTheme.kitsune.primaryText,
                                KitsuneVisualTheme.kitsune.accent
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ))
                        : AnyShapeStyle(Color.white)
                )
                .shadow(color: Color.black.opacity(theme.usesKitsuneTheme ? 0.75 : 0), radius: 5, x: 0, y: 2)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)

            ForEach(orderedEpisodes(in: season)) { item in
                episodeCard(item)
            }
        }
    }

    private func orderedEpisodes(in season: DownloadedSeasonGroup) -> [DownloadItem] {
        season.episodes.sorted {
            let left = $0.episodeNumber ?? Int.max
            let right = $1.episodeNumber ?? Int.max
            if left != right { return left < right }
            return $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending
        }
    }

    private func episodeCard(_ item: DownloadItem) -> some View {
        let isComplete = item.status == .completed
        let kitsune = theme.usesKitsuneTheme
        let primaryText = kitsune ? KitsuneVisualTheme.kitsune.primaryText : Color.white
        let secondaryText = kitsune ? KitsuneVisualTheme.kitsune.secondaryText : Color.secondary
        return HStack(spacing: 12) {
            if isComplete {
                Button(action: { playDownloadedItem(item) }) {
                    episodeIcon("play.fill", fallback: "play.circle.fill", color: .white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play episode \(item.episodeNumber ?? 0)")
            } else {
                episodeIcon(
                    item.status == .paused ? "pause.fill" : "arrow.down",
                    fallback: item.status == .paused ? "pause.circle.fill" : "arrow.down.circle.fill",
                    color: item.status == .paused ? .orange : .blue
                )
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Episode \(item.episodeNumber ?? 0)")
                    .font(kitsune ? KitsuneVisualTheme.kitsune.headingFont(size: 17) : .subheadline.weight(.semibold))
                    .foregroundColor(primaryText)
                if let name = item.episodeName, !name.isEmpty {
                    Text(name)
                        .font(kitsune ? KitsuneVisualTheme.kitsune.descriptionFont : .caption)
                        .foregroundColor(secondaryText)
                        .lineLimit(1)
                }
                if isComplete {
                    Text(DownloadByteCountFormatter.string(fromByteCount: item.totalBytes))
                        .font(.caption2)
                        .foregroundColor(secondaryText)
                } else {
                    Text(item.status == .paused ? "Paused" : item.status == .queued ? "Queued" : "Downloading")
                        .font(.caption2)
                        .foregroundColor(secondaryText)
                    if item.status == .downloading || item.status == .paused {
                        ProgressView(value: item.progress)
                            .tint(kitsune ? KitsuneVisualTheme.kitsune.accent : (item.status == .paused ? .orange : .blue))
                        Text("\(Int(item.progress * 100))% • \(item.formattedSize)")
                            .font(.caption2)
                            .foregroundColor(secondaryText)
                    }
                }
            }
            Spacer(minLength: 8)
            Button(action: {
                itemToDelete = item
                showingDeleteConfirmation = true
            }) {
                episodeIcon("trash", fallback: "trash", color: .red.opacity(0.8), size: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete episode \(item.episodeNumber ?? 0)")
        }
        .padding(14)
        // Real liquid glass with the single gold lining (the flat
        // blur-free texture read as a plain transparent card).
        .applyLiquidGlassBackground(cornerRadius: 22, realGlass: kitsune)
        .contextMenu {
            if isComplete {
                Button(action: { playDownloadedItem(item) }) {
                    Label("Play", systemImage: "play.fill")
                }
            } else if item.status == .paused {
                Button(action: { downloadManager.resumeDownload(id: item.id) }) {
                    Label("Resume download", systemImage: "play.fill")
                }
            } else if item.status == .downloading || item.status == .queued {
                Button(action: { downloadManager.pauseDownload(id: item.id) }) {
                    Label("Pause download", systemImage: "pause.fill")
                }
            }
            Button(role: .destructive, action: {
                itemToDelete = item
                showingDeleteConfirmation = true
            }) {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    /// Gold-ring glass icon under Kitsune (not the plain blue/red
    /// system glyphs); Classic keeps the filled system symbols.
    @ViewBuilder
    private func episodeIcon(_ icon: String, fallback: String, color: Color, size: CGFloat = 38) -> some View {
        if theme.usesKitsuneTheme {
            KitsuneSettingsIcon(icon: icon, size: size)
        } else {
            Image(systemName: fallback)
                .font(.title2)
                .foregroundColor(color)
                .frame(width: 36, height: 36)
        }
    }

    private func episodeIsWatched(_ item: DownloadItem) -> Bool {
        let item = currentDownloadItem(item)
        return ProgressManager.shared.isEpisodeWatched(
            showId: item.tmdbId,
            seasonNumber: item.seasonNumber ?? 1,
            episodeNumber: item.episodeNumber ?? 1,
            playbackContext: item.episodePlaybackContext
        )
    }

    private func episodeProgress(_ item: DownloadItem) -> Double {
        let item = currentDownloadItem(item)
        return ProgressManager.shared.getEpisodeProgress(
            showId: item.tmdbId,
            seasonNumber: item.seasonNumber ?? 1,
            episodeNumber: item.episodeNumber ?? 1,
            playbackContext: item.episodePlaybackContext
        )
    }

    private func markAsWatched(_ item: DownloadItem) {
        let item = currentDownloadItem(item)
        ProgressManager.shared.markEpisodeAsWatched(
            showId: item.tmdbId,
            seasonNumber: item.seasonNumber ?? 1,
            episodeNumber: item.episodeNumber ?? 1,
            playbackContext: item.episodePlaybackContext,
            isAnime: item.isAnime
        )
    }

    private func markAsUnwatched(_ item: DownloadItem) {
        let item = currentDownloadItem(item)
        ProgressManager.shared.markEpisodeAsUnwatched(
            showId: item.tmdbId,
            seasonNumber: item.seasonNumber ?? 1,
            episodeNumber: item.episodeNumber ?? 1,
            playbackContext: item.episodePlaybackContext
        )
    }

    private func currentDownloadItem(_ item: DownloadItem) -> DownloadItem {
        downloadManager.downloads.first(where: { $0.id == item.id }) ?? item
    }

    private func playDownloadedItem(
        _ originalItem: DownloadItem,
        from presenter: LunaPresentationController? = nil,
        canonicalPlaybackContext: EpisodePlaybackContext? = nil
    ) {
        let item = currentDownloadItem(originalItem)
        guard let fileURL = downloadManager.localFileURL(for: item) else {
            Logger.shared.log("Downloaded file not found for: \(item.id)", type: "Download")
            return
        }

        guard let originatingPresenter = downloadPresentationController(explicit: presenter) else {
            Logger.shared.log("Downloaded playback has no presenter", type: "Player")
            return
        }
        let subtitles = downloadManager.localSubtitleURL(for: item).map { [$0.absoluteString] } ?? []
        let effectiveContext = canonicalPlaybackContext ?? item.episodePlaybackContext
        let isAnimeEpisode = !item.isMovie
            && (item.isAnime || effectiveContext?.hasAnimeMediaId == true)
        let effectiveMediaInfo: MediaInfo = {
            guard !item.isMovie, let effectiveContext else { return item.mediaInfo }
            return .episode(
                showId: item.tmdbId,
                seasonNumber: effectiveContext.localSeasonNumber,
                episodeNumber: effectiveContext.localEpisodeNumber,
                showTitle: item.playerTitleBase,
                showPosterURL: item.posterURL,
                isAnime: isAnimeEpisode
            )
        }()
        let nextEpisodeRequest: ((_ seasonNumber: Int, _ episodeNumber: Int) -> Void)? = item.isMovie || isAnimeEpisode ? nil : { [weak originatingPresenter] seasonNumber, episodeNumber in
            guard let originatingPresenter else { return }
            guard let nextItem = nextDownloadedEpisode(
                for: item.tmdbId,
                requestedSeasonNumber: seasonNumber,
                requestedEpisodeNumber: episodeNumber,
                currentItemId: item.id,
                allowNextAvailableFallback: false
            ) else {
                Logger.shared.log("NextEpisode: No downloaded next episode found for tmdbId=\(item.tmdbId) after \(item.id)", type: "Player")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                self.playDownloadedItem(nextItem, from: originatingPresenter)
            }
        }
        let resolvedNextEpisodeRequest: ((ResolvedNextEpisodeTarget) -> Void)? = isAnimeEpisode ? { [weak originatingPresenter] target in
            guard let originatingPresenter,
                  let nextItem = downloadManager.completedEpisodeDownloadItem(
                    tmdbId: target.showID,
                    seasonNumber: target.episode.seasonNumber,
                    episodeNumber: target.episode.episodeNumber,
                    playbackContext: target.playbackContext
                  ) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                self.playDownloadedItem(
                    nextItem,
                    from: originatingPresenter,
                    canonicalPlaybackContext: target.playbackContext
                )
            }
        } : nil
        let localNextEpisode: DownloadItem? = item.isMovie || isAnimeEpisode ? nil : nextDownloadedEpisode(
            for: item.tmdbId,
            requestedSeasonNumber: item.seasonNumber ?? 0,
            requestedEpisodeNumber: (item.episodeNumber ?? 0) + 1,
            currentItemId: item.id
        )
        let request = PlaybackRequest(
            url: fileURL,
            subtitles: subtitles,
            mediaInfo: effectiveMediaInfo,

            kidsPolicyDetails: item.kidsPolicyDetails,
            episodePlaybackContext: effectiveContext,
            title: item.playerTitleBase,
            subtitle: item.displayTitle,
            artworkURL: item.posterURL.flatMap(URL.init(string:)),
            isAnime: isAnimeEpisode,
            originalTMDBSeasonNumber: effectiveContext?.resolvedTMDBSeasonNumber,
            originalTMDBEpisodeNumber: effectiveContext?.resolvedTMDBEpisodeNumber,
            onRequestNextEpisode: nextEpisodeRequest,
            onRequestResolvedNextEpisode: resolvedNextEpisodeRequest,
            localNextEpisodeFallback: PlaybackEpisodeCoordinate(
                seasonNumber: localNextEpisode?.seasonNumber,
                episodeNumber: localNextEpisode?.episodeNumber
            )
        )
        PlaybackCoordinator.shared.present(request, from: originatingPresenter)
    }

    @MainActor
    private func downloadPresentationController(explicit: LunaPresentationController? = nil) -> LunaPresentationController? {
        if let explicit { return explicit }
#if os(iOS)
        return UIApplication.shared.lunaTopmostViewController(
            forSceneSessionIdentifier: presentationSceneIdentifier
        )
#elseif os(macOS)
        return LunaPresentation.current()
#else
        return UIApplication.shared.lunaTopmostViewController()
#endif
    }

    private func nextDownloadedEpisode(
        for tmdbId: Int,
        requestedSeasonNumber: Int,
        requestedEpisodeNumber: Int,
        currentItemId: String,
        allowNextAvailableFallback: Bool = true
    ) -> DownloadItem? {
        let episodes = downloadManager.completedDownloads
            .filter {
                !$0.isMovie &&
                $0.tmdbId == tmdbId &&
                $0.seasonNumber != nil &&
                $0.episodeNumber != nil &&
                downloadManager.localFileURL(for: $0) != nil
            }
            .sorted {
                if $0.seasonNumber == $1.seasonNumber {
                    return ($0.episodeNumber ?? 0) < ($1.episodeNumber ?? 0)
                }
                return ($0.seasonNumber ?? 0) < ($1.seasonNumber ?? 0)
            }

        if let requested = episodes.first(where: {
            $0.seasonNumber == requestedSeasonNumber && $0.episodeNumber == requestedEpisodeNumber
        }) {
            return requested
        }

        guard allowNextAvailableFallback else { return nil }

        guard let currentIndex = episodes.firstIndex(where: { $0.id == currentItemId }) else { return nil }
        let nextIndex = episodes.index(after: currentIndex)
        guard nextIndex < episodes.endIndex else { return nil }
        return episodes[nextIndex]
    }

    private func shareItem(_ item: DownloadItem) {
#if os(macOS)
        MacDownloadSharing.shared.share(item)
#elseif os(iOS)
        guard let fileURL = downloadManager.localFileURL(for: item) else { return }
        let activityVC = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        if let topmostVC = downloadPresentationController() {
            if let popover = activityVC.popoverPresentationController {
                popover.sourceView = topmostVC.view
                popover.sourceRect = CGRect(
                    x: topmostVC.view.bounds.midX,
                    y: topmostVC.view.bounds.midY,
                    width: 1,
                    height: 1
                )
                popover.permittedArrowDirections = []
            }
            topmostVC.present(activityVC, animated: true)
        }
#endif
    }
}
