//
//  CreateCollectionView.swift
//  Sora
//
//  Created by Francesco on 08/09/25.
//

import SwiftUI

struct CreateCollectionView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject private var libraryManager = LibraryManager.shared

    @State private var name = ""
    @State private var description = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationView {
            Form {
                LunaScrollingPageHeading("New Collection")
                    .lunaSettingsHeadingRow()
                Section {
                    TextField("Collection Name", text: $name)
#if os(tvOS)
                        .textFieldStyle(.plain)
                        .padding(12)
                        .background(LunaPandoraGlassSurface(shape: RoundedRectangle(cornerRadius: 8, style: .continuous), tint: Color.white.opacity(0.08), lining: .silver, realGlass: true))
                        .cornerRadius(8)
                        .accessibilityIdentifier("tv.createCollection.name")
#endif
                    TextField("Description (optional)", text: $description)
#if os(tvOS)
                        .textFieldStyle(.plain)
                        .padding(12)
                        .background(LunaPandoraGlassSurface(shape: RoundedRectangle(cornerRadius: 8, style: .continuous), tint: Color.white.opacity(0.08), lining: .silver, realGlass: true))
                        .cornerRadius(8)
                        .accessibilityIdentifier("tv.createCollection.description")
#endif

                    if let errorMessage {
                        Text(errorMessage)
                            .font(isTvOS ? .body : .footnote)
                            .foregroundColor(.red)
                    }
                }
                .lunaSettingsCardRow()

#if os(tvOS)

                Section {
                    Button("Create") { createCollection() }
                        .buttonStyle(.borderedProminent)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("tv.createCollection.create")

                    Button("Cancel") { dismiss() }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("tv.createCollection.cancel")
                }
                .lunaSettingsCardRow()
#endif
            }
            // Unified silver-lined liquid-glass card like deeper
            // Settings: without the per-section card row the Form
            // drew an opaque dark grey grouped card with plain
            // system Cancel/Create (repeat, 2026-12-31).
            .lunaExperimentalSettingsRows()
            .lunaPageTitle("New Collection")
            .lunaSettingsStyle()
            .lunaSilverSettingsLining()
#if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .buttonStyle(.lunaPandoraSilverGlass)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .lunaHideSharedToolbarBackground()
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { createCollection() }
                        .buttonStyle(.lunaPandoraSilverGlassProminent)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .lunaHideSharedToolbarBackground()
            }
#endif
        }
.providerNavigationStyle()
        .background(KitsuneAppBackdrop())
    }

    private func createCollection() {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        guard !trimmedName.isEmpty else { return }
        let trimmedDescription = description.trimmingCharacters(in: .whitespaces)
        guard libraryManager.createCollection(
            name: trimmedName,
            description: trimmedDescription.isEmpty ? nil : trimmedDescription
        ) else {
            errorMessage = "\(LibraryManager.bookmarksCollectionName) is reserved for the pinned bookmarks collection. Pick another name."
            return
        }
        dismiss()
    }
}
