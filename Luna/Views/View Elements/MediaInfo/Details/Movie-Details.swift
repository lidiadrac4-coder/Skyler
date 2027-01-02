//
//  MovieDetails.swift
//  Sora
//
//  Created by Francesco on 07/08/25.
//

import SwiftUI

struct MovieDetailsSection: View {
    let movie: TMDBMovieDetail?
    var compactHeroMetadata: Bool = false
    @AppStorage(MediaDetailAgeRatingSettings.enabledKey) private var showsAgeRating = MediaDetailAgeRatingSettings.defaultEnabled
    @ObservedObject private var theme = LunaTheme.shared

    var body: some View {
        // One Anime Filters glass section (GlassCardGroup:
        // indigo tint 0.07/0.08/0.20 at 0.38, radius 24, real
        // liquid glass, continuous gold lining surrounding it),
        // gold serif heading with diamond marker and the exact
        // GlassSection divider — identical construction to
        // TVShowDetailsSection in Shows-Details.swift. No
        // surface at all when there is no movie to describe.
        if let movie {
            GlassCardGroup {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "diamond.fill")
                            .font(.system(size: 7))
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                            .accessibilityHidden(true)
                        Text("DETAILS")
                            .font(KitsuneVisualTheme.kitsune.headingFont(size: 20))
                            .fontWeight(.bold)
                            .tracking(3.2)
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 10)

                    Rectangle()
                        .fill(LunaGlassLining.gold.gradient.opacity(0.55))
                        .frame(height: 0.6)
                        .padding(.horizontal, 18)

                    VStack(spacing: 12) {
                        if let runtime = movie.runtime, runtime > 0 {
                            DetailRow(title: "Runtime", value: movie.runtimeFormatted)
                        }

                        if !compactHeroMetadata && !movie.genres.isEmpty {
                            DetailRow(title: "Genres", value: movie.genres.map { $0.name }.joined(separator: ", "))
                        }

                        if !compactHeroMetadata, let releaseDate = movie.releaseDate, !releaseDate.isEmpty {
                            DetailRow(title: "Release Date", value: releaseDate)
                        }

                        if !compactHeroMetadata && movie.voteAverage > 0 {
                            DetailRow(title: "Rating", value: String(format: "%.1f/10", movie.voteAverage))
                        }

                        if showsAgeRating, let ageRating = getAgeRating(from: movie.releaseDates) {
                            DetailRow(title: "Age Rating", value: ageRating)
                        }

                        if let tagline = movie.tagline, !tagline.isEmpty {
                            DetailRow(title: "Tagline", value: tagline)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                }
            }
            .pandoraReliquaryLining()
            .padding(.horizontal, 14)
            .environment(\.lunaGlassLining, .gold)
        }
    }

    private func getAgeRating(from releaseDates: TMDBReleaseDates?) -> String? {
        releaseDates?.preferredCertification?.displayValue
    }
}
