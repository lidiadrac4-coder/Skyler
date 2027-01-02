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
        // Observatory Ledger DETAILS chapter (2027-01-02):
        // open on the backdrop, ghost numeral, ledger rows.
        // No surface at all when there is no movie to describe.
        if let movie {
            VStack(alignment: .leading, spacing: 0) {
                PandoraChapterHeader(numeral: "VII", title: "Details")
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
            .padding(.leading, 78)
            .padding(.trailing, 20)
            .padding(.vertical, 10)
            }
            .environment(\.lunaGlassLining, .gold)
        }
    }

    private func getAgeRating(from releaseDates: TMDBReleaseDates?) -> String? {
        releaseDates?.preferredCertification?.displayValue
    }
}
