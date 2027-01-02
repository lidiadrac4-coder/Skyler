//
//  DetailRow.swift
//  Sora
//
//  Created by Francesco on 07/08/25.
//

import SwiftUI

/// Observatory Ledger chapter header (detail redesign,
/// 2027-01-02): ghost numeral rail, italic serif title,
/// hairline to the trailing edge. Detail-only; Settings
/// sections never use it.
struct PandoraChapterHeader: View {
    let numeral: String
    let title: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(numeral)
                .font(KitsuneVisualTheme.kitsune.headingFont(size: 40))
                .foregroundColor(KitsuneVisualTheme.kitsune.accent.opacity(0.28))
                .frame(width: 44, alignment: .leading)
                .accessibilityHidden(true)
            Text(title)
                .font(KitsuneVisualTheme.kitsune.headingFont(size: 26))
                .italic()
                .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Rectangle()
                .fill(LunaGlassLining.gold.gradient.opacity(0.45))
                .frame(height: 0.6)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
    }
}

struct DetailRow: View {
    let title: String
    let value: String

    var body: some View {
        // Ledger row: small-caps gold label, dotted leader
        // hairline, cream value right-aligned. No surface.
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title.uppercased())
                .font(KitsuneVisualTheme.kitsune.headingFont(size: 13))
                .tracking(1.6)
                .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                .fixedSize(horizontal: true, vertical: false)

            Rectangle()
                .fill(KitsuneVisualTheme.kitsune.accent.opacity(0.30))
                .frame(height: 0.6)
                .frame(maxWidth: .infinity)
                .offset(y: -3)

            Text(value)
                .font(KitsuneVisualTheme.kitsune.headingFont(size: 15))
                .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                .multilineTextAlignment(.trailing)
        }
        .preferredColorScheme(.dark)
    }
}
