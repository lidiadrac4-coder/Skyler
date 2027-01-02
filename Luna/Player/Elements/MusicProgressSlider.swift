//
//  MusicProgressSlider.swift
//  Custom Seekbar
//
//  Created by Pratik on 08/01/23.
//
//  Thanks to pratikg29 for this code inside his open source project "https://github.com/pratikg29/Custom-Slider-Control?ref=iosexample.com"
//  I did edit some of the code for my liking (added a buffer indicator, etc.)

import SwiftUI

struct MusicProgressSlider<T: BinaryFloatingPoint>: View {
    @Binding var value: T
    let inRange: ClosedRange<T>
    let activeFillColor: Color
    let fillColor: Color
    let textColor: Color
    let emptyColor: Color
    let height: CGFloat
    let durationKnown: Bool
    let showRemainingTime: Bool
    let preciseAdjustment: Bool
    /// Kitsune scrubber: gold fill with a cream-ringed gold knob
    /// and cream Georgia elapsed / gold remaining times.
    let kitsuneStyle: Bool

    let segments: [(start: Double, end: Double)]
    let onEditingChanged: (Bool) -> Void

    @State private var localRealProgress: T = 0
    @State private var localTempProgress: T = 0
    @GestureState private var isActive: Bool = false
    @State private var progressDuration: T = 0

    init(
        value: Binding<T>,
        inRange: ClosedRange<T>,
        activeFillColor: Color,
        fillColor: Color,
        textColor: Color,
        emptyColor: Color,
        height: CGFloat,
        durationKnown: Bool = true,
        showRemainingTime: Bool = true,
        preciseAdjustment: Bool = false,
        kitsuneStyle: Bool = false,
        segments: [(start: Double, end: Double)] = [],
        onEditingChanged: @escaping (Bool) -> Void
    ) {
        self._value = value
        self.inRange = inRange
        self.activeFillColor = activeFillColor
        self.fillColor = fillColor
        self.textColor = textColor
        self.emptyColor = emptyColor
        self.height = height
        self.durationKnown = durationKnown
        self.showRemainingTime = showRemainingTime
        self.preciseAdjustment = preciseAdjustment
        self.kitsuneStyle = kitsuneStyle
        self.segments = segments
        self.onEditingChanged = onEditingChanged
    }

    var body: some View {
        GeometryReader { bounds in
            ZStack {
                Color.clear
                    .allowsHitTesting(false)
                VStack(spacing: 8) {
                    ZStack(alignment: .leading) {

                        Capsule()
                            .fill(emptyColor)

                        ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                            let segStart = CGFloat(max(0, min(seg.start, 1)))
                            let segEnd = CGFloat(max(0, min(seg.end, 1)))
                            let segWidth = max((segEnd - segStart) * bounds.size.width, 2)
                            Rectangle()
                                .fill(activeFillColor.opacity(0.55))
                                .frame(width: segWidth)
                                .offset(x: segStart * bounds.size.width)
                        }

                        Capsule()
                            .fill(isActive ? activeFillColor : fillColor)
                            .mask({
                                HStack {
                                    Rectangle()
                                        .frame(
                                            width: max(
                                                bounds.size.width * CGFloat(localRealProgress + localTempProgress),
                                                0
                                            ),
                                            alignment: .leading
                                        )
                                    Spacer(minLength: 0)
                                }
                            })
                    }
                    .clipShape(Capsule())
                    .overlay(alignment: .leading) {
                        if kitsuneStyle {
                            let fraction = CGFloat(max(0, min(localRealProgress + localTempProgress, 1)))
                            // Resting: glass circle a bit bigger with
                            // the Pandora rabbit visible untouched
                            // (user, 2027-01-02). Scrubbing: grows
                            // into a larger glass bubble with the
                            // rabbit and a dark time-tooltip pill.
                            PandoraRabbitThumb(
                                isActive: isActive,
                                tooltipText: timeString(from: progressDuration)
                            )
                            .frame(width: isActive ? 54 : 34, height: isActive ? 54 : 34)
                            .offset(x: max(0, min(fraction * bounds.size.width - (isActive ? 27 : 17), bounds.size.width - (isActive ? 54 : 34))))
                            .allowsHitTesting(false)
                        }
                    }

                    HStack {
                        Text(timeString(from: progressDuration))
                            .foregroundColor(textColor)
                        Spacer(minLength: 0)
                        Text(trailingTimeText)
                            .foregroundColor(kitsuneStyle ? activeFillColor : textColor)
                    }
                    .font(kitsuneStyle ? .custom("Georgia", size: 12.5) : .system(size: 12.5))
                }
                .frame(width: isActive ? bounds.size.width * 1.04 : bounds.size.width, alignment: .center)
                .animation(animation, value: isActive)
            }
            .frame(width: bounds.size.width, height: bounds.size.height, alignment: .center)
            .contentShape(Rectangle())
            #if !os(tvOS)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .updating($isActive) { _, state, _ in
                        state = true
                    }
                    .onChanged { gesture in
                        let adjustmentScale = preciseAdjustment ? 0.65 : 1.0
                        localTempProgress = T((gesture.translation.width / bounds.size.width) * adjustmentScale)
                        let prg = max(min((localRealProgress + localTempProgress), 1), 0)
                        progressDuration = inRange.upperBound * prg
                        value = max(min(getPrgValue(), inRange.upperBound), inRange.lowerBound)
                    }
                    .onEnded { _ in
                        localRealProgress = max(min(localRealProgress + localTempProgress, 1), 0)
                        localTempProgress = 0
                    }
            )
            #endif
            .onChangeComp(of: isActive) { _, newValue in
                value = max(min(getPrgValue(), inRange.upperBound), inRange.lowerBound)
                onEditingChanged(newValue)
            }
            .onAppear {
                localRealProgress = getPrgPercentage(value)
                progressDuration = inRange.upperBound * localRealProgress
            }
            .onChangeComp(of: value) { _, newValue in
                if !isActive {
                    localRealProgress = getPrgPercentage(newValue)
                    progressDuration = inRange.upperBound * localRealProgress
                }
            }
        }
        .frame(height: isActive ? height * 1.25 : height, alignment: .center)
    }

    private var animation: Animation {
        if isActive {
            return .spring()
        } else {
            return .spring(response: 0.5, dampingFraction: 0.5, blendDuration: 0.6)
        }
    }

    private var displayDurationIsKnown: Bool {
        let upper = Double(inRange.upperBound)
        return durationKnown && upper.isFinite && upper > 1.5
    }

    private var trailingTimeText: String {
        guard displayDurationIsKnown else { return "--:--" }
        if showRemainingTime {
            return "-" + timeString(from: (inRange.upperBound - progressDuration))
        }
        return timeString(from: inRange.upperBound)
    }

    private func getPrgPercentage(_ value: T) -> T {
        let range = inRange.upperBound - inRange.lowerBound
        let rangeDouble = Double(range)
        if !rangeDouble.isFinite || abs(rangeDouble) <= .ulpOfOne {
            Logger.shared.log("[MusicProgressSlider.math] invalid range in getPrgPercentage range=\(rangeDouble)", type: "Error")
            return 0
        }

        let correctedStartValue = value - inRange.lowerBound
        let percentage = correctedStartValue / range
        let clamped = max(min(percentage, 1), 0)
        let clampedDouble = Double(clamped)
        if !clampedDouble.isFinite {
            Logger.shared.log("[MusicProgressSlider.math] non-finite clamped percentage value=\(Double(value)) range=\(rangeDouble)", type: "Error")
            return 0
        }
        return clamped
    }

    private func getPrgValue() -> T {
        let candidate = ((localRealProgress + localTempProgress) * (inRange.upperBound - inRange.lowerBound)) + inRange.lowerBound
        let candidateDouble = Double(candidate)
        if !candidateDouble.isFinite {
            Logger.shared.log("[MusicProgressSlider.math] non-finite candidate localReal=\(Double(localRealProgress)) localTemp=\(Double(localTempProgress)) rangeEnd=\(Double(inRange.upperBound))", type: "Error")
            return inRange.lowerBound
        }
        return candidate
    }

    private func timeString(from value: T) -> String {
        let seconds = Double(value)
        guard seconds.isFinite,
              seconds > 0,
              let total = Int(exactly: seconds.rounded()) else { return "00:00" }
        let s = total % 60
        let m = (total / 60) % 60
        let h = total / 3600
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        } else {
            return String(format: "%02d:%02d", m, s)
        }
    }
}


/// Pandora scrubber thumb: resting glass circle (34pt) with the
/// Pandora rabbit visible even untouched (user, 2027-01-02:
/// "Make it appear even if the button is not touched. Make the
/// button when not touched a bit bigger so the rabbit is
/// visible"); while scrubbing it still grows into a larger
/// 54pt glass bubble with the rabbit and a small dark glass
/// time-tooltip pill above it.
private struct PandoraRabbitThumb: View {
    let isActive: Bool
    let tooltipText: String

    private var gold: Color { Color(red: 0.85, green: 0.69, blue: 0.42) }
    private var paleGold: Color { Color(red: 0.98, green: 0.88, blue: 0.62) }

    var body: some View {
        ZStack {
            // Resting rabbit, sized to the 34pt resting bubble;
            // the scrubbing rabbit in the overlay below is the
            // larger one. Gold dot only if the asset is missing
            // is not detectable in SwiftUI, so the asset (bundled
            // and verified in the repo) is drawn directly.
            if !isActive {
                Image("PandoraRabbitScrubber")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 19, height: 27)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .lunaLiquidGlass(
            in: Circle(),
            tint: Color(red: 0.03, green: 0.04, blue: 0.12).opacity(0.35),
            interactive: true
        )
        .overlay {
            if isActive {
                // Above the glass so the black rabbit stays crisp
                // and readable; sized to sit inside the 54pt
                // bubble with the ear tips clear of the rim.
                Image("PandoraRabbitScrubber")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 31, height: 44)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if isActive {
                Text(tooltipText)
                    .font(.custom("Georgia", size: 12.5))
                    .foregroundColor(Color(red: 0.98, green: 0.94, blue: 0.86))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background {
                        Capsule(style: .continuous)
                            .fill(Color(red: 0.02, green: 0.03, blue: 0.10).opacity(0.78))
                            .overlay {
                                Capsule(style: .continuous)
                                    .strokeBorder(gold.opacity(0.7), lineWidth: 0.8)
                            }
                    }
                    .fixedSize()
                    .offset(y: -34)
                    .allowsHitTesting(false)
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.78), value: isActive)
    }
}
