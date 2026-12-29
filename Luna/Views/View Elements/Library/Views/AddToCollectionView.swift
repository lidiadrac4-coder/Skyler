//
//  AddToCollectionView.swift
//  Sora
//
//  Created by Francesco on 08/09/25.
//

import SwiftUI

struct AddToCollectionView: View {
    let searchResult: TMDBSearchResult
    @ObservedObject private var profiles = ProfileManager.shared
    @ObservedObject private var theme = LunaTheme.shared
    @Environment(\.dismiss) var dismiss

    @StateObject private var accentColorManager = AccentColorManager.shared
    @ObservedObject private var libraryManager = LibraryManager.shared
    @State private var showingCreateSheet = false
    @State private var authority = ProgressManager.shared.profileMutationAuthority()

    private var selectedCollectionIDs: Set<UUID> {
        let collections = libraryManager.collections
        let item = self.item
        let selectedIDs: [UUID] = collections.compactMap { collection in
            libraryManager.isItemInCollection(collection.id, item: item) ? collection.id : nil
        }
        return Set(selectedIDs)
    }

#if os(tvOS)
    private enum TVFocus: Hashable {
        case collection(UUID)
        case create
        case done
    }

    @FocusState private var tvFocus: TVFocus?
#endif

    var item: LibraryItem { LibraryItem(searchResult: searchResult) }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // ScrollView + glass card, not a List: the List's
                // opaque grouped background sat over the Kitsune
                // backdrop as a black card with plain rows
                // (screenshot 2026-12-29), the same flaw Extra
                // Source Settings had.
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        LunaScrollingPageHeading("Add to Collection")
                        localCollectionsSection
                    }
                    .padding(.bottom, 20)
                }
                .lunaNoScrollEdgeBlur()

                Button {
                    guard authority.map(ProgressManager.shared.profileMutationAuthorityIsCurrent) == true else { return }
                    showingCreateSheet = true
                } label: {
                    Label("Create New Collection", systemImage: "folder.badge.plus")
                        .font(theme.usesKitsuneTheme
                            ? KitsuneVisualTheme.kitsune.headingFont(size: 17)
                            : .body.weight(.semibold))
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 16)
#if os(tvOS)
                .buttonStyle(.borderedProminent)
                .focused($tvFocus, equals: .create)
#else
                .buttonStyle(.lunaLiquidGlassProminent)
#endif

#if os(tvOS)
                Button("Done") {
                    dismiss()
                }
                .padding(.bottom)
                .buttonStyle(.bordered)
                .focused($tvFocus, equals: .done)
                .accessibilityIdentifier("tv.addToCollection.done")
#endif
            }
            .lunaPageTitle("Add to Collection")
            .lunaSettingsStyle()
#if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .buttonStyle(.lunaLiquidGlass)
                }
                .lunaHideSharedToolbarBackground()
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .buttonStyle(.lunaLiquidGlassProminent)
                }
                .lunaHideSharedToolbarBackground()
            }
#endif
        }
.providerNavigationStyle()
        .background(KitsuneAppBackdrop())
        .disabled(profiles.isKidsModeActive)
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.activeProfileDidChange)) { _ in dismiss() }
        .sheet(isPresented: $showingCreateSheet) {
            CreateCollectionView()
        }
#if os(tvOS)
        .onAppear {
            tvFocus = libraryManager.collections.first.map { .collection($0.id) } ?? .create
        }
        .onChange(of: showingCreateSheet) { _, isPresented in
            if !isPresented {
                tvFocus = .create
            }
        }
#endif
    }

    private var localCollectionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Local")
                .font(theme.usesKitsuneTheme
                    ? KitsuneVisualTheme.kitsune.headingFont(size: 17)
                    : .subheadline.weight(.semibold))
                .foregroundColor(theme.usesKitsuneTheme
                    ? KitsuneVisualTheme.kitsune.accent
                    : theme.sectionHeaderColor)
                .padding(.leading, 6)
                .accessibilityAddTraits(.isHeader)

            // One liquid-glass card with the single gold lining
            // (GlassCardGroup -> LunaLiquidGlassSurface realGlass);
            // rows carry no background of their own.
            GlassCardGroup {
                VStack(spacing: 0) {
                    ForEach(Array(libraryManager.collections.enumerated()), id: \.element.id) { index, collection in
                        if index > 0 {
                            GlassDivider(leadingInset: 74)
                        }
                        collectionRow(collection)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .padding(.horizontal, 14)
    }

    private func collectionRow(_ collection: LibraryCollection) -> some View {
        let isSelected = selectedCollectionIDs.contains(collection.id)
        let isBookmarks = collection.name == "Bookmarks"

        return Button {
            toggleMembership(in: collection)
        } label: {
            HStack(spacing: 14) {
                // Gold-ring glass icon under Kitsune.
                GlassRowIcon(
                    icon: isBookmarks ? "bookmark.fill" : "folder",
                    iconColor: isBookmarks ? .yellow : .white
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(collection.name)
                        .font(theme.usesKitsuneTheme
                            ? KitsuneVisualTheme.kitsune.headingFont(size: isTvOS ? 26 : 17)
                            : .body.weight(isBookmarks ? .semibold : .regular))
                        .foregroundColor(isTvOS
                            ? Color.primary
                            : (theme.usesKitsuneTheme
                                ? KitsuneVisualTheme.kitsune.primaryText
                                : Color.white))

                    if let description = collection.description {
                        Text(description)
                            .font(theme.usesKitsuneTheme
                                ? KitsuneVisualTheme.kitsune.descriptionFont
                                : .caption)
                            .foregroundColor(isTvOS
                                ? Color.secondary
                                : (theme.usesKitsuneTheme
                                    ? KitsuneVisualTheme.kitsune.secondaryText
                                    : Color.white.opacity(0.5)))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: isTvOS ? 22 : 15, weight: .semibold))
                        .foregroundColor(theme.usesKitsuneTheme
                            ? KitsuneVisualTheme.kitsune.accent
                            : accentColorManager.currentAccentColor)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, isTvOS ? 18 : 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
#if os(tvOS)
        .buttonStyle(TVGlassRowButtonStyle())
        .focused($tvFocus, equals: .collection(collection.id))
#else
        .buttonStyle(.plain)
#endif
        .accessibilityLabel(collection.name)
        .accessibilityValue(isSelected ? "Included" : "Not included")
        .accessibilityHint("Toggles this title in the collection.")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func toggleMembership(in collection: LibraryCollection) {
        guard authority.map(ProgressManager.shared.profileMutationAuthorityIsCurrent) == true else { return }

        let isSelected = selectedCollectionIDs.contains(collection.id)
        if isSelected {
            libraryManager.removeItem(from: collection.id, item: item)
        } else {
            libraryManager.addItem(to: collection.id, item: item)
        }
    }
}
