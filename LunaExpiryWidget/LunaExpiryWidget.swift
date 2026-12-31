//
//  LunaExpiryWidget.swift
//  LunaExpiryWidget
//
//  Home-screen widget: days Luna has left before its sideload signing
//  (free-team certificate / provisioning profile) expires.
//
//  Data: Luna writes the earliest known expiry to the App Group suite
//  (see LunaExpiryShared, compiled into both targets). If the group
//  container is unavailable after re-signing, the widget falls back
//  to its own embedded provisioning profile. If neither is known it
//  asks the user to open Luna to refresh.
//

import SwiftUI
import WidgetKit
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Timeline

struct LunaExpiryEntry: TimelineEntry {
    let date: Date
    let expiry: Date?

    /// Whole days remaining, matching the in-app sideloading status.
    var daysLeft: Int? {
        guard let expiry else { return nil }
        return Calendar.current.dateComponents([.day], from: date, to: expiry).day
    }

    var isExpired: Bool {
        guard let expiry else { return false }
        return expiry <= date
    }
}

struct LunaExpiryProvider: TimelineProvider {
    func placeholder(in context: Context) -> LunaExpiryEntry {
        LunaExpiryEntry(
            date: Date(),
            expiry: Date().addingTimeInterval(5 * 24 * 3600)
        )
    }

    func getSnapshot(in context: Context,
                     completion: @escaping (LunaExpiryEntry) -> Void) {
        completion(LunaExpiryEntry(date: Date(),
                                   expiry: LunaExpiryShared.currentExpiry()))
    }

    func getTimeline(in context: Context,
                     completion: @escaping (Timeline<LunaExpiryEntry>) -> Void) {
        let now = Date()
        let expiry = LunaExpiryShared.currentExpiry()
        let calendar = Calendar.current

        // One entry now, then one at each midnight for the next week,
        // so the countdown ticks down daily even if Luna is not opened.
        var entries = [LunaExpiryEntry(date: now, expiry: expiry)]
        var nextMidnight = calendar.startOfDay(for: now).addingTimeInterval(24 * 3600)
        for _ in 0..<8 {
            entries.append(LunaExpiryEntry(date: nextMidnight, expiry: expiry))
            nextMidnight = nextMidnight.addingTimeInterval(24 * 3600)
        }

        // Ask for a fresh timeline just after the last entry, or in an
        // hour when expiry is unknown (Luna may write it meanwhile).
        let reloadDate = expiry == nil
            ? now.addingTimeInterval(3600)
            : nextMidnight
        completion(Timeline(entries: entries, policy: .after(reloadDate)))
    }
}

// MARK: - Kitsune styling

private enum KitsuneWidgetPalette {
    static let indigoDeep = Color(red: 0.05, green: 0.05, blue: 0.16)
    static let indigo = Color(red: 0.13, green: 0.12, blue: 0.32)
    static let lavender = Color(red: 0.72, green: 0.66, blue: 0.95)
    static let gold = Color(red: 0.92, green: 0.76, blue: 0.42)
    static let cream = Color(red: 0.98, green: 0.94, blue: 0.85)
    static let sakura = Color(red: 0.96, green: 0.62, blue: 0.74)
    static let ember = Color(red: 0.98, green: 0.45, blue: 0.32)
}

private struct KitsuneWidgetBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [KitsuneWidgetPalette.indigo,
                         KitsuneWidgetPalette.indigoDeep],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            // Moon glow, top-right.
            Circle()
                .fill(
                    RadialGradient(
                        colors: [KitsuneWidgetPalette.gold.opacity(0.55),
                                 KitsuneWidgetPalette.gold.opacity(0)],
                        center: .center,
                        startRadius: 2,
                        endRadius: 70
                    )
                )
                .frame(width: 140, height: 140)
                .offset(x: 62, y: -52)
            // Sakura wash, bottom-left.
            Circle()
                .fill(
                    RadialGradient(
                        colors: [KitsuneWidgetPalette.sakura.opacity(0.35),
                                 KitsuneWidgetPalette.sakura.opacity(0)],
                        center: .center,
                        startRadius: 2,
                        endRadius: 60
                    )
                )
                .frame(width: 120, height: 120)
                .offset(x: -66, y: 58)
        }
    }
}

private struct LunaExpiryWidgetView: View {
    var entry: LunaExpiryEntry
    @Environment(\.widgetFamily) private var family

    private var accent: Color {
        guard let days = entry.daysLeft, !entry.isExpired else {
            return entry.expiry == nil
                ? KitsuneWidgetPalette.lavender
                : KitsuneWidgetPalette.ember
        }
        return days <= 2 ? KitsuneWidgetPalette.ember : KitsuneWidgetPalette.gold
    }

    var body: some View {
        Group {
            if family == .systemMedium {
                mediumLayout
            } else {
                smallLayout
            }
        }
        .modifier(KitsuneContainerBackground())
    }

    // MARK: Layouts

    private var smallLayout: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            Spacer(minLength: 0)
            if let expiry = entry.expiry {
                daysHeadline
                Text(statusLine(expiry: expiry))
                    .font(.caption2)
                    .foregroundStyle(KitsuneWidgetPalette.cream.opacity(0.75))
                    .lineLimit(2)
            } else {
                unknownHeadline
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var mediumLayout: some View {
        HStack(spacing: 14) {
            // Gold-ring moon medallion, echoing the settings icons.
            ZStack {
                Circle()
                    .stroke(
                        LinearGradient(
                            colors: [KitsuneWidgetPalette.gold,
                                     KitsuneWidgetPalette.sakura],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 2
                    )
                    .frame(width: 74, height: 74)
                    .shadow(color: KitsuneWidgetPalette.gold.opacity(0.6),
                            radius: 6)
                Image(systemName: "moon.stars.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(KitsuneWidgetPalette.cream)
            }

            VStack(alignment: .leading, spacing: 4) {
                header
                if let expiry = entry.expiry {
                    daysHeadline
                    Text(statusLine(expiry: expiry))
                        .font(.caption)
                        .foregroundStyle(KitsuneWidgetPalette.cream.opacity(0.8))
                        .lineLimit(2)
                } else {
                    unknownHeadline
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: Pieces

    private var header: some View {
        HStack(spacing: 5) {
            Image(systemName: "moon.fill")
                .font(.caption2)
                .foregroundStyle(KitsuneWidgetPalette.gold)
            Text("LUNA")
                .font(.caption2.weight(.semibold))
                .tracking(2)
                .foregroundStyle(KitsuneWidgetPalette.cream.opacity(0.85))
        }
    }

    @ViewBuilder
    private var daysHeadline: some View {
        if entry.isExpired {
            Text("Expired")
                .font(.custom("Georgia", size: family == .systemMedium ? 34 : 28)
                    .weight(.bold))
                .foregroundStyle(accent)
        } else if let days = entry.daysLeft {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(max(days, 0))")
                    .font(.custom("Georgia", size: family == .systemMedium ? 46 : 40)
                        .weight(.bold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [KitsuneWidgetPalette.cream, accent],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                Text(days == 1 ? "day left" : "days left")
                    .font(.custom("Georgia", size: 15))
                    .foregroundStyle(KitsuneWidgetPalette.cream.opacity(0.9))
            }
        }
    }

    private var unknownHeadline: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Expiry unknown")
                .font(.custom("Georgia", size: 19).weight(.bold))
                .foregroundStyle(KitsuneWidgetPalette.cream)
            Text("Open Pandora to refresh")
                .font(.caption2)
                .foregroundStyle(KitsuneWidgetPalette.lavender)
        }
    }

    private func statusLine(expiry: Date) -> String {
        let formatted = expiry.formatted(date: .abbreviated, time: .omitted)
        if entry.isExpired {
            return "Signing expired \(formatted). Refresh Pandora to reopen it."
        }
        if let days = entry.daysLeft, days <= 2 {
            return "Expires \(formatted) — refresh Pandora now."
        }
        return "Signing valid until \(formatted)."
    }
}

/// `containerBackground` is iOS 17+; on iOS 16 the widget content
/// itself carries the Kitsune backdrop.
private struct KitsuneContainerBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.containerBackground(for: .widget) {
                KitsuneWidgetBackground()
            }
        } else {
            content
                .padding(14)
                .background(KitsuneWidgetBackground())
        }
    }
}

// MARK: - Widget

struct LunaExpiryWidget: Widget {
    let kind = "LunaExpiryWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: LunaExpiryProvider()) { entry in
            LunaExpiryWidgetView(entry: entry)
        }
        .configurationDisplayName("Pandora Expiry")
        .description("Days Pandora has left before its sideload signing expires.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct LunaExpiryWidgetBundle: WidgetBundle {
    var body: some Widget {
        LunaExpiryWidget()
    }
}
