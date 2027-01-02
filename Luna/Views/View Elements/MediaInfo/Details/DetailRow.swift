//
//  DetailRow.swift
//  Sora
//
//  Created by Francesco on 07/08/25.
//

import SwiftUI

struct DetailRow: View {
    let title: String
    let value: String

    var body: some View {
        // Pandora detail row, matching the redesigned detail
        // sections (Shows-Details / MediaDetailView): gold serif
        // label, cream value, on the surrounding GlassCardGroup
        // surface — no surface or lining of its own, no silver.
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(KitsuneVisualTheme.kitsune.headingFont(size: 15))
                .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 12)

            Text(value)
                .font(KitsuneVisualTheme.kitsune.headingFont(size: 15))
                .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                .multilineTextAlignment(.trailing)
        }
        .preferredColorScheme(.dark)
    }
}
