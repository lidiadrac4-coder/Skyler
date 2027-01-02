import Foundation
import SwiftUI

struct StarRatingView: View {
    let mediaId: Int
    let isMovie: Bool
    let isAnime: Bool
    let usesIPadAtmosphereStyle: Bool
    let seasonNumber: Int?
    let seasonTitle: String?
    let knownAniListID: Int?
    let knownMALID: Int?
    let ratingManager: UserRatingManager
    let allowsTMDBSeasonScope: Bool
    /// Diameter of the circular liquid-glass star button that sits in
    /// the detail action row (Collection / My List / Rating /
    /// Notifications). Compact hero/mac rows pass a smaller size.
    var buttonDiameter: CGFloat = 50
    var showsButtonLabel: Bool = true
    /// nil = circular button (detail action row); a value makes the
    /// button a rounded rectangle matching compact hero/mac actions.
    var buttonCornerRadius: CGFloat? = nil

    @AppStorage("ratingsFollowSeasonSelection") private var locksToSeason = true
    @ObservedObject private var profileManager = ProfileManager.shared
    @ObservedObject private var theme = LunaTheme.shared

    @State private var isExpanded = false
    @Namespace private var bubbleNamespace
    @State private var currentRating: Double = 0
    @State private var noteText = ""
    @State private var statusMessage: String?
    @State private var showingWholeShow = false
    @State private var loadedScopeKey = ""
    @State private var scopeAuthority: ProviderPlaybackScopeAuthority?
    @State private var legacyReview: UserRatingManager.Entry?


    init(mediaId: Int, isMovie: Bool, isAnime: Bool = false, usesIPadAtmosphereStyle: Bool = false, seasonNumber: Int? = nil, seasonTitle: String? = nil, knownAniListID: Int? = nil, knownMALID: Int? = nil, manager: UserRatingManager = .shared, allowsTMDBSeasonScope: Bool = false, buttonDiameter: CGFloat = 50, showsButtonLabel: Bool = true, buttonCornerRadius: CGFloat? = nil) {
        self.mediaId = mediaId
        self.isMovie = isMovie
        self.isAnime = isAnime
        self.usesIPadAtmosphereStyle = usesIPadAtmosphereStyle
        self.seasonNumber = seasonNumber
        self.seasonTitle = seasonTitle
        self.knownAniListID = knownAniListID
        self.knownMALID = knownMALID
        self.ratingManager = manager
        self.allowsTMDBSeasonScope = allowsTMDBSeasonScope
        self.buttonDiameter = buttonDiameter
        self.showsButtonLabel = showsButtonLabel
        self.buttonCornerRadius = buttonCornerRadius
    }

    var body: some View {
        // Rating & Notes is a liquid-glass star button in the detail
        // action row (between My List and Notifications), not a wide
        // card. Tapping it opens a liquid-glass bubble where the
        // rating and notes can be read and written; saving keeps the
        // existing immediate UserRatingManager writes.
        Button {
            isExpanded = true
        } label: {
            VStack(spacing: 7) {
                Image(systemName: currentRating > 0 ? "star.fill" : "star")
                    .font(.system(size: buttonDiameter * 0.4, weight: .semibold))
                    .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                    .frame(width: buttonDiameter, height: buttonDiameter)
                    .background { ratingButtonBackground }
                    .shadow(color: KitsuneVisualTheme.kitsune.accent.opacity(0.30), radius: 8, y: 2)
                if showsButtonLabel {
                    // Matches the other model action-orb labels,
                    // including the compact five-orb phone row.
                    Text("Rating")
                        .font(KitsuneVisualTheme.kitsune.headingFont(size: buttonDiameter >= 80 ? 20 : (buttonDiameter >= 60 ? 12 : 11)))
                        .tracking(buttonDiameter >= 60 ? 1.2 : 0.6)
                        .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .frame(width: buttonDiameter < 60 ? 64 : nil)
                }
            }
            .contentShape(Rectangle())
        }
#if os(tvOS)
        .buttonStyle(TVMediaCardButtonStyle())
#else
        .buttonStyle(.plain)
#endif
        .accessibilityLabel("Rating & Notes")
        .accessibilityValue(currentRating > 0 ? "\(ratingDisplayText) out of 10" : "No rating")
        .accessibilityHint("Opens your rating and notes.")
        .accessibilityIdentifier("ratings.expand")
        .ratingBubbleSource(namespace: bubbleNamespace)
        .sheet(isPresented: $isExpanded) {
            ratingBubble
        }
        .onAppear { loadScope() }
        .onChangeComp(of: scopeKey) { _, _ in loadScope() }
        .onChangeComp(of: seasonNumber) { _, _ in
            showingWholeShow = false
            loadScope()
        }
        .onReceive(NotificationCenter.default.publisher(for: .activeProfileDidChange).receive(on: DispatchQueue.main)) { _ in
            showingWholeShow = false
            loadScope()
        }
        .onReceive(NotificationCenter.default.publisher(for: .userRatingDataDidChange).receive(on: DispatchQueue.main)) { notification in
            guard UserRatingManager.notificationBelongsToActiveProfile(notification) else { return }
            loadScope()
        }
    }

    @ViewBuilder
    private var ratingButtonBackground: some View {
        // Real interactive liquid glass: the gold lining is part of
        // the glass shape, so it morphs with the button under a finger.
        // Exact Anime Filters indigo tint, matching the other
        // detail action orbs; gold lining from the surface.
        if let buttonCornerRadius {
            LunaLiquidGlassSurface(
                shape: RoundedRectangle(cornerRadius: buttonCornerRadius, style: .continuous),
                tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                interactive: true
            )
        } else {
            ZStack {
                LunaLiquidGlassSurface(
                    shape: Circle(),
                    tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                    interactive: true
                )
                // Faint inner ring of the Pandora icon discs.
                Circle()
                    .strokeBorder(KitsuneVisualTheme.kitsune.border.opacity(0.35), lineWidth: 0.7)
                    .padding(3)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The liquid-glass bubble opened by the star button.
    private var ratingBubble: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: currentRating > 0 ? "star.fill" : "star")
                        .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                        .frame(width: 44, height: 44)
                        .background {
                            LunaLiquidGlassSurface(
                                shape: Circle(),
                                tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                                interactive: true
                            )
                            .shadow(color: KitsuneVisualTheme.kitsune.accent.opacity(0.35), radius: 8)
                        }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("RATING & NOTES")
                            .font(KitsuneVisualTheme.kitsune.headingFont(size: 19))
                            .fontWeight(.bold)
                            .tracking(2.2)
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                        Text(currentRating > 0 ? "Your rating: \(ratingDisplayText)/10" : "Tap a star to rate")
                            .font(KitsuneVisualTheme.kitsune.headingFont(size: 13))
                            .italic()
                            .foregroundColor(KitsuneVisualTheme.kitsune.primaryText.opacity(0.85))
                    }

                    Spacer(minLength: 8)

                    Button {
                        isExpanded = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                            .frame(width: 36, height: 36)
                            .background {
                                LunaLiquidGlassSurface(
                                    shape: Circle(),
                                    tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                                    interactive: true
                                )
                            }
                    }
#if os(tvOS)
                    .buttonStyle(TVMediaCardButtonStyle())
#else
                    .buttonStyle(.plain)
#endif
                    .accessibilityLabel("Close rating and notes")
                }

                HStack(spacing: 10) {
                    LinearGradient(
                        colors: [.clear, KitsuneVisualTheme.kitsune.accent.opacity(0.75)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(height: 1)
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 7))
                        .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                    LinearGradient(
                        colors: [KitsuneVisualTheme.kitsune.accent.opacity(0.75), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(height: 1)
                }
                .accessibilityHidden(true)

                if ratingManager.hasUnreadableStore {
                    Text("Saved ratings could not be loaded. Restore a readable backup before editing ratings or notes. The previous file has been kept.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    scopeControls
                    if canEditScope {
                        ratingStars
                        legacyRatingMigration
                        notesEditor
                    } else {
                        Text(seasonNumber == nil ? "Choose a season to add its rating and notes, or select Whole Show." : "The selected anime entry is still being matched. Ratings and notes will be available when its exact identity is ready.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            .padding(20)
        }
        .background(expandedRatingBackground)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .ratingBubblePresentation(namespace: bubbleNamespace)
        .preferredColorScheme(.dark)
    }

    // User ratings belong to the whole TV show/anime, never an individual season.
    private var effectiveSeasonNumber: Int? { nil }

    private var storageAniListID: Int? {
        effectiveSeasonNumber != nil ? knownAniListID.flatMap { $0 > 0 ? $0 : nil } : nil
    }

    private var storageMALID: Int? {
        effectiveSeasonNumber != nil ? knownMALID.flatMap { $0 > 0 ? $0 : nil } : nil
    }

    private var scopeKey: String {
        let key = UserRatingManager.storageKey(tmdbID: mediaId, isMovie: isMovie,
            seasonNumber: effectiveSeasonNumber, aniListID: storageAniListID, malID: storageMALID)
        return "\(profileManager.activeProfileID):\(key)"
    }

    private var canEditScope: Bool {
        if !isMovie, locksToSeason, !showingWholeShow, seasonNumber == nil { return false }
        return !isAnime || isMovie || effectiveSeasonNumber == nil || storageAniListID != nil || storageMALID != nil || allowsTMDBSeasonScope
    }

    private var canMutate: Bool {
        canEditScope && loadedScopeKey == scopeKey && scopeAuthority?.isCurrent == true
            && !ratingManager.hasUnreadableStore
    }

    @ViewBuilder
    private var scopeControls: some View {
        if !isMovie {
            HStack {
                Text("WHOLE SHOW")
                    .font(KitsuneVisualTheme.kitsune.headingFont(size: 12))
                    .fontWeight(.bold)
                    .tracking(1.8)
                    .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                    .accessibilityIdentifier("ratings.scope")
                Spacer()
            }
        }
    }

    private var noteBinding: Binding<String> {
        let renderedKey = scopeKey
        let authority = scopeAuthority
        return Binding(get: { noteText }, set: { value in
            guard renderedKey == scopeKey, loadedScopeKey == renderedKey,
                  authority?.isCurrent == true, canMutate else { return }
            noteText = value
            ratingManager.setNote(value, for: mediaId, isMovie: isMovie,
                seasonNumber: effectiveSeasonNumber, aniListID: storageAniListID, malID: storageMALID)
        })
    }

    private func loadScope() {
        let authority = ProviderPlaybackScopeAuthority.capture()
        if canEditScope, effectiveSeasonNumber != nil {
            ratingManager.reconcileAnimeIdentity(tmdbID: mediaId, aniListID: storageAniListID, malID: storageMALID)
        }
        let rating = canEditScope ? ratingManager.rating(for: mediaId, isMovie: isMovie,
            seasonNumber: effectiveSeasonNumber, aniListID: storageAniListID, malID: storageMALID) ?? 0 : 0
        let note = canEditScope ? ratingManager.note(for: mediaId, isMovie: isMovie,
            seasonNumber: effectiveSeasonNumber, aniListID: storageAniListID, malID: storageMALID) : ""
        let legacyEntry = ratingManager.legacyEntry(for: mediaId)
        let scopeChanged = loadedScopeKey != scopeKey
        let valuesChanged = currentRating != rating || noteText != note || legacyReview != legacyEntry
        // Self-notification / duplicate onAppear+onChange calls land
        // here with identical values: writing state anyway (a fresh
        // authority every time) re-rendered the sheet and flickered
        // scrolling. Only refresh a stale authority in that case.
        guard scopeChanged || valuesChanged else {
            if scopeAuthority?.isCurrent != true {
                scopeAuthority = authority
            }
            return
        }
        scopeAuthority = authority
        loadedScopeKey = scopeKey
        if currentRating != rating { currentRating = rating }
        if noteText != note { noteText = note }
        if legacyReview != legacyEntry { legacyReview = legacyEntry }
        statusMessage = nil
    }

    @ViewBuilder
    private var legacyRatingMigration: some View {
        if !profileManager.isKidsModeActive,
           let entry = legacyReview {
            VStack(alignment: .leading, spacing: 6) {
                Text("A previous rating or note shares this number, but its title identity was not saved.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                if let legacyRating = entry.rating {
                    Text("Previous rating: \(legacyRating, specifier: "%.1f")/10")
                        .font(.caption)
                }
                if !entry.note.isEmpty {
                    Text(entry.note).font(.caption).lineLimit(4)
                }
                let authority = scopeAuthority
                let renderedKey = scopeKey
                Button(effectiveSeasonNumber != nil ? "Use for This Season" : (isMovie ? "Use for This Movie" : "Use for Whole Show")) {
                    guard !profileManager.isKidsModeActive, canMutate,
                          renderedKey == scopeKey, authority?.isCurrent == true,
                          let authority else { return }
                    if ratingManager.attachLegacyEntry(
                        entry, isMovie: isMovie, seasonNumber: effectiveSeasonNumber,
                        aniListID: storageAniListID, malID: storageMALID,
                        expectedProfileID: authority.profileID
                    ) {
                        loadScope()
                    } else {
                        statusMessage = "Could not attach the previous review. Existing ratings and notes have been kept."
                    }
                }
                .accessibilityIdentifier("ratings.attach-legacy")
            }
        }
    }

    @ViewBuilder
    private var expandedRatingBackground: some View {
        // Anime Filters glass bubble: exact indigo tint with the
        // single continuous gold lining surrounding it. Blur-free
        // texture: this surface scrolls with the sheet content, and a
        // live glassEffect backdrop pass re-rendered every scroll
        // frame (the Ratings & Notes scroll flicker).
        LunaPandoraGlassSurface(
            shape: RoundedRectangle(cornerRadius: 32, style: .continuous),
            tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
            lining: .gold,
            realGlass: false
        )
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }

    @ViewBuilder
    private var ratingStars: some View {
        HStack(spacing: 4) {
            ForEach(1...10, id: \.self) { star in
#if os(tvOS)
                Button {
                    updateRating(Double(star))
                } label: {
                    Image(systemName: starSymbol(for: star))
                        .font(.body)
                        .foregroundColor(starTint(for: star))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(star) out of 10")
                .accessibilityIdentifier("ratings.star.\(star)")
#else
                let starImage = Image(systemName: starSymbol(for: star))
                    .font(.body)
                    .foregroundColor(starTint(for: star))

                GeometryReader { proxy in
                    starImage
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onEnded { value in
                                    let isLeftHalf = value.location.x < proxy.size.width / 2
                                    updateRating(Double(star) - (isLeftHalf ? 0.5 : 0))
                                }
                        )
                }
                .frame(width: 20, height: 22)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(star) out of 10")
                .accessibilityIdentifier("ratings.star.\(star)")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { updateRating(Double(star)) }
                .animation(.easeInOut(duration: 0.15), value: currentRating)
#endif
            }

            Spacer(minLength: 8)

            Text(currentRating > 0 ? "\(ratingDisplayText)/10" : "No rating")
                .font(KitsuneVisualTheme.kitsune.headingFont(size: 13))
                .foregroundColor(KitsuneVisualTheme.kitsune.primaryText.opacity(0.85))
                .lineLimit(1)
                .accessibilityIdentifier("ratings.value")
        }
    }

    @ViewBuilder
    private var notesEditor: some View {
#if os(tvOS)
        TextField("Private notes", text: noteBinding)
            .accessibilityIdentifier("ratings.notes")
            .textFieldStyle(.plain)
            .padding(12)
            .foregroundColor(.white)
            .background {
                LunaPandoraGlassSurface(shape: RoundedRectangle(cornerRadius: 18, style: .continuous), tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38), lining: .gold, realGlass: false)
            }
#else
        TextEditor(text: noteBinding)
            .accessibilityIdentifier("ratings.notes")
            .frame(minHeight: 110)
            .padding(8)
            .foregroundColor(.white)
            .background {
                LunaPandoraGlassSurface(shape: RoundedRectangle(cornerRadius: 18, style: .continuous), tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38), lining: .gold, realGlass: false)
            }
            .lunaHideScrollBackground()
            .modifier(RatingNotesEditorScrollStabiliser())
#endif
    }

    private func updateRating(_ value: Double) {
        guard canMutate else { return }
        let rating = Self.normalizedRating(value)
        withAnimation(.easeInOut(duration: 0.15)) {
            if Self.ratingsAreEqual(currentRating, rating) {
                currentRating = 0
                ratingManager.removeRating(for: mediaId, isMovie: isMovie, seasonNumber: effectiveSeasonNumber, aniListID: storageAniListID, malID: storageMALID)
            } else {
                currentRating = rating
                ratingManager.setRating(rating, for: mediaId, isMovie: isMovie, seasonNumber: effectiveSeasonNumber, aniListID: storageAniListID, malID: storageMALID)
            }
        }
    }

    private var ratingDisplayText: String {
        Self.ratingDisplayString(currentRating)
    }

    private func starSymbol(for star: Int) -> String {
        let fullValue = Double(star)
        if currentRating >= fullValue {
            return "star.fill"
        }
        if currentRating >= fullValue - 0.5 {
            return "star.leadinghalf.filled"
        }
        return "star"
    }

    private func starTint(for star: Int) -> Color {
        currentRating >= Double(star) - 0.5 ? (KitsuneVisualTheme.kitsune.accent) : .white.opacity(0.3)
    }

    private static func normalizedRating(_ value: Double) -> Double {
        let finiteValue = value.isFinite ? value : 0.5
        let halfStepValue = (finiteValue * 2).rounded() / 2
        return max(0.5, min(10, halfStepValue))
    }

    private static func ratingsAreEqual(_ lhs: Double, _ rhs: Double) -> Bool {
        abs(lhs - rhs) < 0.001
    }

    private static func ratingDisplayString(_ rating: Double) -> String {
        let normalized = normalizedRating(rating)
        if normalized.truncatingRemainder(dividingBy: 1) == 0 {
            return String(Int(normalized))
        }
        return String(format: "%.1f", normalized)
    }
}


private extension View {
    /// Marks the star button as the bubble's morph source (iOS 18+
    /// zoom transition, like the tab-bar glass morph).
    @ViewBuilder
    func ratingBubbleSource(namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, tvOS 18.0, macOS 15.0, *) {
            self.matchedTransitionSource(id: "ratingNotesBubble", in: namespace)
        } else {
            self
        }
    }

    @ViewBuilder
    func ratingBubblePresentation(namespace: Namespace.ID) -> some View {
#if os(iOS)
        if #available(iOS 18.0, *) {
            self
                .navigationTransition(.zoom(sourceID: "ratingNotesBubble", in: namespace))
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(.clear)
                .presentationCornerRadius(36)
        } else if #available(iOS 16.4, *) {
            self
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(.clear)
        } else {
            self
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
#elseif os(macOS)
        self.frame(minWidth: 420, idealWidth: 480, minHeight: 360)
#else
        self
#endif
    }
}

/// The notes editor sits inside the bubble's ScrollView; its own
/// scroll indicator flashing over the glass read as flicker while
/// scrolling the sheet. Hide it (editor still scrolls internally).
private struct RatingNotesEditorScrollStabiliser: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            content.scrollIndicators(.hidden)
        } else {
            content
        }
    }
}
