//
//  LibraryView.swift
//  Sora
//
//  Created by Francesco on 07/08/25.
//

import SwiftUI

import Kingfisher

#if !os(tvOS)
import UniformTypeIdentifiers

struct LibraryReorderDropDelegate: DropDelegate {
    let targetId: String
    let orderedIds: () -> [String]
    let draggingId: () -> String?
    let clearDragging: () -> Void
    let move: (_ from: Int, _ to: Int) -> Void

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func dropEntered(info: DropInfo) {
        guard let dragId = draggingId(), dragId != targetId else { return }
        let ids = orderedIds()
        guard let fromIndex = ids.firstIndex(of: dragId),
              let toIndex = ids.firstIndex(of: targetId) else { return }
        let destination = toIndex > fromIndex ? toIndex + 1 : toIndex
        withAnimation(.default) {
            move(fromIndex, destination)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        clearDragging()
        return true
    }
}
#endif

struct LibraryView: View {
    @State private var showingCreateSheet = false
    @State private var kidsBlockedLibraryIds: Set<LibraryIdentity> = []

    @State private var kidsFilterResolved = false

    @State private var kidsFilterTask: Task<Void, Never>?

    private struct LibraryIdentity: Hashable {
        let isMovie: Bool
        let id: Int

        init(_ result: TMDBSearchResult) {
            self.isMovie = result.isMovie
            self.id = result.id
        }
    }

    private func visibleToProfile(_ items: [LibraryItem]) -> [LibraryItem] {
        guard ProfileManager.shared.isKidsModeActive else { return items }
        guard kidsFilterResolved else { return [] }
        return items.filter { !kidsBlockedLibraryIds.contains(LibraryIdentity($0.searchResult)) }
    }

    private func refreshKidsLibraryFilter() {
        kidsFilterTask?.cancel()
        guard ProfileManager.shared.isKidsModeActive else {
            kidsBlockedLibraryIds = []
            kidsFilterResolved = true
            return
        }
        kidsFilterResolved = false
        let results = libraryManager.collections.flatMap { $0.items.map(\.searchResult) }

        let initiatingProfileID = ProfileManager.shared.activeProfileID
        kidsFilterTask = Task { @MainActor in
            await TMDBContentFilter.shared.prepareMaturityRatings(for: results)
            guard !Task.isCancelled,
                  ProfileManager.shared.activeProfileID == initiatingProfileID else { return }
            let allowed = Set(TMDBContentFilter.shared.filterSearchResults(results).map(LibraryIdentity.init))
            kidsBlockedLibraryIds = Set(results.map(LibraryIdentity.init)).subtracting(allowed)
            kidsFilterResolved = true
        }
    }
    @State private var isEditing = false
    @State private var draggingId: String?
    /// Measured Library content width, used to size bookmark posters in
    /// their horizontal shelf exactly as the old vertical grid did.
    @State private var bookmarksShelfContainerWidth: CGFloat = 0
    @AppStorage(LibraryDisplaySettings.showBookmarksSectionKey)
    private var showsBookmarksSection = LibraryDisplaySettings.defaultShowBookmarksSection
    @AppStorage(LibraryDisplaySettings.collectionLayoutKey)
    private var collectionLayoutRaw = LibraryCollectionLayout.defaultValue.rawValue

#if os(tvOS)
    private enum TVCollectionFocus: Hashable {
        case open(UUID)
        case rename(UUID)
        case delete(UUID)
        case create
    }

    @FocusState private var tvCollectionFocus: TVCollectionFocus?

    @State private var tvCollectionPendingDeletion: LibraryCollection?
    @State private var tvCollectionPendingRename: LibraryCollection?
    @State private var tvRenameText = ""

    private var tvDeleteConfirmationPresented: Binding<Bool> {
        Binding(
            get: { tvCollectionPendingDeletion != nil },
            set: { if !$0 { tvCollectionPendingDeletion = nil } }
        )
    }
#endif

    @ObservedObject private var libraryManager = LibraryManager.shared

    @ObservedObject private var contentFilter = TMDBContentFilter.shared
    @Environment(\.heroNamespace) private var heroNamespace

    var body: some View {
        gatedBody
            .onAppear { refreshKidsLibraryFilter() }
            .onDisappear { kidsFilterTask?.cancel() }
            .onChangeComp(of: libraryManager.collections.count) { _, _ in refreshKidsLibraryFilter() }
            .onChangeComp(of: contentFilter.isKidsProfileActive) { _, _ in refreshKidsLibraryFilter() }
            .onChangeComp(of: contentFilter.maturityRatingRevision) { _, _ in refreshKidsLibraryFilter() }

            .onReceive(NotificationCenter.default.publisher(for: .libraryDataDidChange)) { _ in
                refreshKidsLibraryFilter()
            }

            .onReceive(NotificationCenter.default.publisher(for: .activeProfileDidChange)) { _ in
                refreshKidsLibraryFilter()
            }
    }

    @ViewBuilder
    private var gatedBody: some View {
#if os(tvOS)
        libraryContent
#else
        if #available(iOS 16.0, *) {
            NavigationStack {
                libraryContent
            }
            .tint(KitsuneVisualTheme.kitsune.accent)
        } else {
            NavigationView {
                libraryContent
            }
            .tint(KitsuneVisualTheme.kitsune.accent)
            .providerNavigationStyle()
        }
#endif
    }

    private var libraryContent: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 28) {
                // In-flow heading: scrolls away with the content
                // instead of following over the posters.
                LunaScrollingPageHeading("Library", large: true)
                if showsBookmarksSection {
                    bookmarksSection
                }
                collectionsSection
            }
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .lunaNoScrollEdgeBlur()
        .background(SettingsGradientBackground().ignoresSafeArea())
        // Custom large Pandora serif heading; the system large title
        // rendered bold sans.
        .lunaLargePageTitle("Library")
        .toolbar(.visible, for: .navigationBar)

#if !os(tvOS)
        .toolbar {
            ToolbarItem(placement: .lunaTrailing) {
                HStack(spacing: 12) {
                    if hasReorderableContent {
                        Button {
                            withAnimation { isEditing.toggle() }
                            if !isEditing { draggingId = nil }
                        } label: {
                            Image(systemName: isEditing ? "checkmark" : "arrow.up.arrow.down")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                                .frame(width: 40, height: 40)
                                .lunaLiquidGlass(in: Circle(), tint: Color.white.opacity(0.10), interactive: true)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(isEditing ? "Finish reordering" : "Reorder collections")
                        .accessibilityLabel(isEditing ? "Finish reordering" : "Reorder collections")
                    }
                    Button { showingCreateSheet = true } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                            .frame(width: 40, height: 40)
                            .lunaLiquidGlass(in: Circle(), tint: Color.white.opacity(0.10), interactive: true)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Create collection")
                    .accessibilityLabel("Create collection")
                }
            }
            .lunaHideSharedToolbarBackground()
        }
#endif
        .sheet(isPresented: $showingCreateSheet) {
            CreateCollectionView()
        }
    }

    private var hasReorderableContent: Bool {
        let bookmarks = showsBookmarksSection
            ? libraryManager.collections.first(where: { $0.name == "Bookmarks" })?.items.count ?? 0
            : 0
        let collections = libraryManager.collections.filter { $0.name != "Bookmarks" }.count
        return bookmarks > 1 || collections > 1
    }

    private var collectionLayout: LibraryCollectionLayout {
        LibraryCollectionLayout(rawValue: collectionLayoutRaw) ?? .defaultValue
    }

    private var reorderGripOverlay: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 11, weight: .bold))
            .foregroundColor(.white)
            .padding(5)
            .background(Circle().fill(Color.black.opacity(0.55)))
            .padding(6)
    }

    private var bookmarksSection: some View {
        VStack(alignment: .leading, spacing: 16) {
#if os(tvOS)
            tvSectionHeader(title: "Bookmarks")
            .padding(.horizontal)
#else
            LunaSectionHeader(title: "Bookmarks")
            .padding(.horizontal)
#endif

            if let bookmarksCollection = libraryManager.collections.first(where: { $0.name == "Bookmarks" }),
               !visibleToProfile(bookmarksCollection.items).isEmpty {
#if os(tvOS)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 40) {
                        ForEach(visibleToProfile(bookmarksCollection.items), id: \.searchResult.stableIdentity) { item in
                            bookmarkCell(item: item, collection: bookmarksCollection)
                        }
                    }
                    .padding(.horizontal)
                }
#else
                // Bookmarks run horizontally in a single scrolling shelf,
                // not a vertical grid. Poster size is unchanged: the
                // width replicates one column of the previous adaptive
                // grid at this container width (173.5 x 260.25pt on a
                // 393pt phone), with the same spacing and padding.
                let posterWidth = UnifiedPosterGridLayout.posterWidth(
                    forContainerWidth: bookmarksShelfContainerWidth > 0 ? bookmarksShelfContainerWidth : 393
                )
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: UnifiedPosterGridLayout.spacing) {
                        ForEach(visibleToProfile(bookmarksCollection.items), id: \.searchResult.stableIdentity) { item in
                            bookmarkCell(item: item, collection: bookmarksCollection)
                                .frame(width: posterWidth)
                        }
                    }
                    .padding(.horizontal, UnifiedPosterGridLayout.horizontalPadding)
                    // Room for the poster shadow so the shelf does not
                    // clip it at the top/bottom edges.
                    .padding(.vertical, 8)
                }
                .frame(height: posterWidth / UnifiedPosterGridLayout.aspectRatio + 16)
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { bookmarksShelfContainerWidth = proxy.size.width }
                            .onChangeComp(of: proxy.size.width) { _, newWidth in
                                bookmarksShelfContainerWidth = newWidth
                            }
                    }
                )
#endif
            } else {
#if os(tvOS)
                tvEmptyState(
                    icon: "bookmark",
                    title: "No bookmarks yet",
                    message: "Bookmark items to see them here."
                )
#else
                LunaEmptyState(
                    icon: "bookmark",
                    title: "No bookmarks yet",
                    message: "Bookmark items to see them here."
                )
#endif
            }
        }
    }

    @ViewBuilder
    private func bookmarkCell(item: LibraryItem, collection bookmarksCollection: LibraryCollection) -> some View {
        let heroID = "library-bookmark-\(item.searchResult.stableIdentity)"
#if !os(tvOS)
        if isEditing {
            BookmarkItemCard(item: item, heroID: heroID)
                .overlay(reorderGripOverlay, alignment: .topTrailing)
                .opacity(draggingId == item.searchResult.stableIdentity ? 0.4 : 1)
                .onDrag {
                    draggingId = item.searchResult.stableIdentity
                    return NSItemProvider(object: item.searchResult.stableIdentity as NSString)
                }
                .onDrop(of: [.text], delegate: LibraryReorderDropDelegate(
                    targetId: item.searchResult.stableIdentity,
                    orderedIds: { bookmarksCollection.items.map { $0.searchResult.stableIdentity } },
                    draggingId: { draggingId },
                    clearDragging: { draggingId = nil },
                    move: { from, to in
                        LibraryManager.shared.moveItem(in: bookmarksCollection.id, from: IndexSet(integer: from), to: to)
                    }
                ))
        } else {
            NavigationLink(destination: MediaDetailView(searchResult: item.searchResult)
                .heroDestination(id: heroID, namespace: heroNamespace)
            ) {
                BookmarkItemCard(item: item, heroID: heroID)
            }
            .buttonStyle(PlainButtonStyle())
        }
#else
        NavigationLink(destination: MediaDetailView(searchResult: item.searchResult)
            .heroDestination(id: heroID, namespace: heroNamespace)
        ) {
            BookmarkItemCard(item: item, heroID: heroID)
        }
        .buttonStyle(TVMediaCardButtonStyle())
#endif
    }

    private var collectionsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
#if os(tvOS)
            tvSectionHeader(title: "Collections")
            .padding(.horizontal)
#else
            LunaSectionHeader(title: "Collections")
            .padding(.horizontal)
#endif

#if os(tvOS)

            Button {
                showingCreateSheet = true
            } label: {
                Label("New Collection", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .focused($tvCollectionFocus, equals: .create)
            .accessibilityIdentifier("tv.library.newCollection")
            .padding(.horizontal)
#endif

            let nonBookmarkCollections = libraryManager.collections.filter { $0.name != "Bookmarks" }

            if !nonBookmarkCollections.isEmpty {
#if os(tvOS)
                if collectionLayout == .horizontal {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 40) {
                            ForEach(nonBookmarkCollections) { collection in
                                collectionCard(for: collection, among: nonBookmarkCollections)
                            }
                        }
                        .padding(.horizontal)
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 40)], alignment: .leading, spacing: 40) {
                        ForEach(nonBookmarkCollections) { collection in
                            collectionCard(for: collection, among: nonBookmarkCollections)
                        }
                    }
                    .padding(.horizontal)
                }
#else
                LazyVGrid(columns: UnifiedPosterGridLayout.columns, alignment: .center, spacing: UnifiedPosterGridLayout.spacing) {
                    ForEach(nonBookmarkCollections) { collection in
                        collectionCard(for: collection, among: nonBookmarkCollections)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, UnifiedPosterGridLayout.horizontalPadding)
#endif
            } else {
#if os(tvOS)
                tvEmptyState(
                    icon: "folder.badge.plus",
                    title: "No collections yet",
                    message: "Create collections to organize your media."
                )
#else
                LunaEmptyState(
                    icon: "folder.badge.plus",
                    title: "No collections yet",
                    message: "Create collections to organize your media."
                )
#endif
            }
        }
#if os(tvOS)
        .alert(
            "Delete Collection",
            isPresented: tvDeleteConfirmationPresented,
            presenting: tvCollectionPendingDeletion
        ) { collection in
            Button("Delete", role: .destructive) {
                deleteCollectionAndRestoreFocus(
                    collection,
                    from: libraryManager.collections.filter { $0.name != "Bookmarks" }
                )
            }
            Button("Cancel", role: .cancel) { }
        } message: { collection in
            Text("\"\(collection.name)\" and its saved items will be removed from your library.")
        }
        .sheet(item: $tvCollectionPendingRename) { collection in
            NavigationView {
                Form {
                    Section {
                        TextField("Collection Name", text: $tvRenameText)
                            .textFieldStyle(.plain)
                            .padding(12)
                            .background(Color.white.opacity(0.08))
                            .cornerRadius(8)
                            .accessibilityIdentifier("tv.library.renameCollection.name")
                    }

                    Section {
                        Button("Save") {
                            LibraryManager.shared.renameCollection(collection, name: tvRenameText)
                            tvCollectionPendingRename = nil
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(tvRenameText.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("tv.library.renameCollection.save")

                        Button("Cancel") { tvCollectionPendingRename = nil }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("tv.library.renameCollection.cancel")
                    }
                }
                .navigationTitle("Rename Collection")
            }
            .providerNavigationStyle()
        }
#endif
    }

    @ViewBuilder
    private func collectionCard(
        for collection: LibraryCollection,
        among collections: [LibraryCollection]
    ) -> some View {
#if os(tvOS)
        VStack(spacing: 10) {
            NavigationLink(destination: CollectionDetailView(collection: collection)) {
                CollectionCard(collection: collection, visibleItems: visibleToProfile)
            }
            .buttonStyle(TVMediaCardButtonStyle())
            .focused($tvCollectionFocus, equals: .open(collection.id))

            HStack(spacing: 12) {
                Button {
                    tvRenameText = collection.name
                    tvCollectionPendingRename = collection
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .focused($tvCollectionFocus, equals: .rename(collection.id))

                Button(role: .destructive) {
                    tvCollectionPendingDeletion = collection
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .focused($tvCollectionFocus, equals: .delete(collection.id))
            }
        }
#else
        if isEditing {
            CollectionCard(collection: collection, visibleItems: visibleToProfile, isLandscape: true)
                .overlay(reorderGripOverlay, alignment: .topTrailing)
                .opacity(draggingId == collection.id.uuidString ? 0.4 : 1)
                .onDrag {
                    draggingId = collection.id.uuidString
                    return NSItemProvider(object: collection.id.uuidString as NSString)
                }
                .onDrop(of: [.text], delegate: LibraryReorderDropDelegate(
                    targetId: collection.id.uuidString,
                    orderedIds: { libraryManager.collections.filter { $0.name != "Bookmarks" }.map { $0.id.uuidString } },
                    draggingId: { draggingId },
                    clearDragging: { draggingId = nil },
                    move: { from, to in
                        libraryManager.moveCollections(from: IndexSet(integer: from), to: to)
                    }
                ))
        } else {
            NavigationLink(destination: CollectionDetailView(collection: collection)) {
                CollectionCard(collection: collection, visibleItems: visibleToProfile, isLandscape: true)
            }
            .buttonStyle(PlainButtonStyle())
        }
#endif
    }

#if os(tvOS)
    private func tvSectionHeader(title: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(title)
                .font(true
                    ? KitsuneVisualTheme.kitsune.headingFont(size: 34)
                    : .system(size: 34, weight: .semibold))
                .foregroundColor(true
                    ? KitsuneVisualTheme.kitsune.primaryText
                    : .white)
                .lineLimit(1)

            Spacer(minLength: 0)
        }
    }

    private func tvEmptyState(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 18) {
            Image(systemName: icon)
                .font(.system(size: 64, weight: .regular))
                .foregroundColor(.white.opacity(0.5))

            Text(title)
                .font(.system(size: 31, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)

            Text(message)
                .font(.system(size: 27))
                .foregroundColor(.white.opacity(0.6))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 60)
        .padding(.vertical, 40)
    }

    private func deleteCollectionAndRestoreFocus(
        _ collection: LibraryCollection,
        from collections: [LibraryCollection]
    ) {
        guard let removedIndex = collections.firstIndex(where: { $0.id == collection.id }) else { return }
        let survivingCollections = collections.filter { $0.id != collection.id }
        let nextFocus: TVCollectionFocus
        if survivingCollections.isEmpty {
            nextFocus = .create
        } else {
            let nearestCollectionID = survivingCollections[min(removedIndex, survivingCollections.count - 1)].id
            nextFocus = .open(nearestCollectionID)
        }

        LibraryManager.shared.deleteCollection(collection)

        DispatchQueue.main.async {
            tvCollectionFocus = nextFocus
        }
    }
#endif
}

struct BookmarkItemCard: View {
    let item: LibraryItem
    let heroID: String
    @Environment(\.heroNamespace) private var heroNamespace
    @State private var verifiedEnglishPosterURL: String?

    private var cardWidth: CGFloat { isTvOS ? 220 : 112 * iPadScale }
    private var cardHeight: CGFloat { cardWidth * 1.5 }

    @ViewBuilder
    var body: some View {
        if isTvOS {
            artwork
                .frame(width: cardWidth, height: cardHeight)
        } else {
            // Fixed 2:3 cell (same pattern as SearchResultCard): the
            // GeometryReader owns the geometry, artwork/placeholder are
            // framed to it and clipped, so loading can never expand
            // the cell or overlap neighbours.
            GeometryReader { geometry in
                artwork
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            }
            .aspectRatio(UnifiedPosterGridLayout.aspectRatio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .clipped()
        }
    }

    private var artwork: some View {
        ResilientArtworkImage(
            urls: (verifiedEnglishPosterURL ?? VerifiedPosterURLCache.cachedEnglishTitleURL(for: item.searchResult)).map { [$0] } ?? [],
            decodeSize: CGSize(width: 480, height: 720),
            contentMode: .fill
        ) {
            FallbackImageView(
                isMovie: item.searchResult.isMovie,
                size: CGSize(width: cardWidth, height: cardHeight),
                expandsToFillContainer: true
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(LinearGradient(
                        colors: [Color.white.opacity(0.95), Color(red: 0.72, green: 0.76, blue: 0.82).opacity(0.75), Color.white.opacity(0.55)],
                        startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2))
        .shadow(color: .black.opacity(0.22), radius: 8, x: 0, y: 4)
        .heroSource(id: heroID, namespace: heroNamespace)
        .task(id: item.searchResult.stableIdentity) {
            // Placeholder until a verified English poster is known: showing
            // an unverified candidate first caused a visible poster swap.
            verifiedEnglishPosterURL = await VerifiedPosterURLCache.resolveEnglishTitleURL(for: item.searchResult)
        }
    }
}

struct CollectionCard: View {
    @ObservedObject var collection: LibraryCollection
    @ObservedObject private var theme = LunaTheme.shared
    let visibleItems: ([LibraryItem]) -> [LibraryItem]
    var isLandscape: Bool = false
    @State private var showingRenameAlert = false
    @State private var renameText = ""
    @State private var titlelessCoverPosterURL: String?

    private var previewItems: [LibraryItem] { visibleItems(collection.items) }
    private var featuredItem: LibraryItem? {
        if let coverItemID = collection.coverItemID,
           let selected = previewItems.first(where: { $0.id == coverItemID }) {
            return selected
        }
        return previewItems.sorted(by: { $0.dateAdded < $1.dateAdded }).last
    }
    private var cardSide: CGFloat { isTvOS ? 320 : 160 * iPadScale }
    private var previewTileSide: CGFloat { isTvOS ? 158 : 78 * iPadScale }
    private var landscapeHeight: CGFloat { cardSide * 0.72 }

    /// Collection title centred in the middle of the card, in the
    /// Kitsune serif (cream-to-gold with a dark halo so it stays
    /// readable over any cover artwork).
    private var centredCollectionTitle: some View {
        Text(collection.name)
            .font(true
                ? KitsuneVisualTheme.kitsune.headingFont(size: isTvOS ? 30 : 21)
                : .system(size: isTvOS ? 28 : 17, weight: .semibold))
            .foregroundStyle(true
                ? LinearGradient(
                    colors: [
                        KitsuneVisualTheme.kitsune.primaryText,
                        KitsuneVisualTheme.kitsune.accent
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                : LinearGradient(colors: [.white, .white], startPoint: .top, endPoint: .bottom))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .shadow(color: .black.opacity(0.85), radius: 6, x: 0, y: 1)
            .shadow(color: .black.opacity(0.55), radius: 14, x: 0, y: 0)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    var body: some View {
        Group {
            if isLandscape {
                ZStack {
                    GeometryReader { geometry in
                        landscapeArtwork
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    }
                    // Soft dark band through the middle so the centred
                    // title stays readable over bright artwork.
                    LinearGradient(
                        colors: [.black.opacity(0.10), .black.opacity(0.52), .black.opacity(0.10)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    centredCollectionTitle
                }
                // Collection covers are posters too: same 2:3 size as
                // downloaded posters in the unified grid, with the
                // collection title centred over the artwork.
                .aspectRatio(UnifiedPosterGridLayout.aspectRatio, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(LinearGradient(
                        colors: [Color.white.opacity(0.95), Color(red: 0.72, green: 0.76, blue: 0.82).opacity(0.75), Color.white.opacity(0.55)],
                        startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2))
                .shadow(color: .black.opacity(0.22), radius: 8, x: 0, y: 4)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.08))
                        .frame(width: cardSide, height: cardSide).overlay(collectionPreview)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(LinearGradient(
                        colors: [Color.white.opacity(0.95), Color(red: 0.72, green: 0.76, blue: 0.82).opacity(0.75), Color.white.opacity(0.55)],
                        startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2))
                    LinearGradient(
                        colors: [.black.opacity(0.10), .black.opacity(0.52), .black.opacity(0.10)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: cardSide, height: cardSide)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    centredCollectionTitle
                        .frame(width: cardSide, height: cardSide)
                }
            }
        }
        .task(id: featuredItem?.searchResult.stableIdentity) {
            guard let featured = featuredItem else {
                titlelessCoverPosterURL = nil
                return
            }
            // Placeholder until the verified titleless poster resolves;
            // never show the titled library candidate first. A cached
            // titleless cover paints instantly, then resolution may
            // upgrade it titleless-for-titleless (TMDB Full/Ultra HD, or
            // Fanart textless artwork when TMDB lacks it).
            titlelessCoverPosterURL = VerifiedPosterURLCache.cachedTitlelessURL(for: featured.searchResult)
            // Retry a few times while the card is on screen so a
            // transient lookup failure does not leave a placeholder
            // cover until the next relaunch.
            for attempt in 0..<3 {
                if let resolved = await VerifiedPosterURLCache.resolveTitlelessURL(for: featured.searchResult) {
                    titlelessCoverPosterURL = resolved
                    break
                }
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: UInt64(attempt == 0 ? 15 : 45) * 1_000_000_000)
                    if Task.isCancelled { return }
                }
            }
        }
#if !os(tvOS)
        .contextMenu {
            if collection.name != "Bookmarks" {
                if !previewItems.isEmpty {
                    Menu("Collection Cover") {
                        ForEach(previewItems) { item in
                            Button {
                                collection.coverItemID = item.id
                            } label: {
                                if collection.coverItemID == item.id {
                                    Label(item.searchResult.displayTitle, systemImage: "checkmark")
                                } else {
                                    Text(item.searchResult.displayTitle)
                                }
                            }
                        }
                    }
                }
                Button { renameText = collection.name; showingRenameAlert = true } label: { Label("Rename", systemImage: "pencil") }
                Button(role: .destructive) { LibraryManager.shared.deleteCollection(collection) } label: { Label("Delete", systemImage: "trash") }
            }
        }
        .modifier(CollectionRenameAlertModifier(isPresented: $showingRenameAlert, text: $renameText) {
            LibraryManager.shared.renameCollection(collection, name: renameText)
        })
#endif
    }

    @ViewBuilder
    private var landscapeArtwork: some View {
        if let featured = featuredItem {
            ResilientArtworkImage(
                urls: (titlelessCoverPosterURL ?? VerifiedPosterURLCache.cachedTitlelessURL(for: featured.searchResult)).map { [$0] } ?? [],
                decodeSize: CGSize(width: 900, height: 1350),
                contentMode: .fill
            ) {
                FallbackImageView(isMovie: featured.searchResult.isMovie, size: CGSize(width: cardSide, height: landscapeHeight), expandsToFillContainer: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        } else {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.10))
                .overlay(Image(systemName: "folder").font(.system(size: 30)).foregroundColor(.white.opacity(0.6)))
        }
    }

    @ViewBuilder
    @MainActor
    private var collectionPreview: some View {
        if let featured = featuredItem {
            ResilientArtworkImage(
                urls: (titlelessCoverPosterURL ?? VerifiedPosterURLCache.cachedTitlelessURL(for: featured.searchResult)).map { [$0] } ?? [],
                decodeSize: CGSize(width: 900, height: 1350),
                contentMode: .fill
            ) {
                FallbackImageView(isMovie: featured.searchResult.isMovie, size: CGSize(width: cardSide, height: cardSide), expandsToFillContainer: true)
            }
            .aspectRatio(contentMode: .fill)
            .frame(width: cardSide, height: cardSide)
            .clipped()
            .id(featured.id)
        } else {
            VStack {
                Image(systemName: "folder").font(.system(size: 40)).foregroundColor(.secondary)
                Text("Empty").font(.caption).foregroundColor(.secondary)
            }
        }
    }
}

#if !os(tvOS)
private struct CollectionRenameAlertModifier: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var text: String
    let onSave: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.alert("Rename Collection", isPresented: $isPresented) {
                TextField("Collection Name", text: $text)
                Button("Cancel", role: .cancel) { }
                Button("Save", action: onSave)
            } message: {
                Text("Enter a new name for this collection.")
            }
        } else {
            content.background {
#if os(iOS)
                CollectionRenameAlertPresenter(isPresented: $isPresented, text: $text, onSave: onSave)
                    .frame(width: 0, height: 0)
#endif
            }
        }
    }
}

#if os(iOS)
private struct CollectionRenameAlertPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    @Binding var text: String
    let onSave: () -> Void

    func makeUIViewController(context: Context) -> Controller {
        Controller()
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.request = self
        controller.isPresentationRequested = isPresented
        controller.initialText = text
        DispatchQueue.main.async { [weak controller] in
            controller?.updatePresentation()
        }
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.request = nil
        controller.alert?.dismiss(animated: false)
    }

    final class Controller: UIViewController {
        var request: CollectionRenameAlertPresenter?
        var isPresentationRequested = false
        var initialText = ""
        weak var alert: UIAlertController?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            updatePresentation()
        }

        func updatePresentation() {
            guard request != nil else { return }
            guard isPresentationRequested else {
                alert?.dismiss(animated: true)
                return
            }
            guard viewIfLoaded?.window != nil, presentedViewController == nil, alert == nil else { return }
            let alert = UIAlertController(
                title: "Rename Collection",
                message: "Enter a new name for this collection.",
                preferredStyle: .alert
            )
            alert.addTextField { [initialText] in
                $0.placeholder = "Collection Name"
                $0.text = initialText
            }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
                self?.request?.isPresented = false
            })
            alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self, weak alert] _ in
                guard let request = self?.request else { return }
                request.text = alert?.textFields?.first?.text ?? request.text
                request.isPresented = false
                request.onSave()
            })
            self.alert = alert
            present(alert, animated: true)
        }
    }
}
#endif
#endif

#Preview {
    LibraryView()
}
