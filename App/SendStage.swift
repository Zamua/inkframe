import InkframeCore
import SwiftUI

/// The whole send on one screen: line the frame up with its outline, watch
/// the picture pour out of the polaroid into the frame's corner, and see how
/// it ended. While Core NFC's sheet covers the bottom of the screen,
/// everything that moves stays in the top part: the frame's real-size
/// outline in the top-left corner and the card under it.
struct SendStage: View {
    let run: SendRun
    let start: () -> Void
    let close: () -> Void

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme
    /// Set as the stage starts to slide away: the guide and the close button
    /// fade first, so no glass rides down over the studio.
    @State private var leaving = false

    var body: some View {
        GeometryReader { geometry in
            let hold = Hold(displayScale: displayScale)
            let layout = StageLayout(size: geometry.size)
            TimelineView(.animation(paused: !run.isMoving)) { timeline in
                ZStack(alignment: .topLeading) {
                    Paper()
                    FrameGuide(hold: hold, ink: ink, found: isConnected)
                        .opacity(isFinished || leaving ? 0 : 1)
                    card
                        .frame(width: layout.size.width)
                        .offset(y: layout.cardTop)
                    Canvas { context, _ in
                        drawRipples(in: context, hold: hold, now: timeline.date)
                        drawStream(in: context, to: hold.spot, from: layout.polaroidPicture, now: timeline.date)
                    }
                    .allowsHitTesting(false)
                    cornerLabel
                        .offset(x: hold.corner.x + 12, y: hold.corner.y + 6)
                        .opacity(isFinished ? 0 : 1)
                    bottom(layout)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                // The guide is drawn mostly off the screen: keep it there
                // while the stage slides down.
                .clipped()
            }
        }
        .ignoresSafeArea()
        .statusBarHidden()
        .tint(inkRed)
        .overlay(alignment: .topTrailing) {
            if (run.phase == .align || isFinished) && !leaving {
                Button("Close", systemImage: "xmark", action: leave)
                    .labelStyle(.iconOnly)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .padding(.trailing, 20)
                    .padding(.top, 8)
            }
        }
        .animation(.smooth(duration: 0.5), value: run.phase)
        // Under the scan sheet, `SheetHaptics` taps instead: these come
        // once it has gone.
        .sensoryFeedback(trigger: run.phase) { old, new in
            switch (old, new) {
            case (_, .finished(.shown)): .success
            case (_, .finished(.interrupted)): .warning
            default: nil
            }
        }
    }

    /// Fades the guide and the close button, then closes the stage.
    private func leave() {
        guard !leaving else { return }
        withAnimation(.easeOut(duration: Self.fadeBeforeLeaving)) { leaving = true }
        Task {
            try? await Task.sleep(for: .seconds(Self.fadeBeforeLeaving))
            close()
        }
    }

    private static let fadeBeforeLeaving = 0.15

    private var isFinished: Bool {
        if case .finished = run.phase { true } else { false }
    }

    /// From the phone finding the frame to the end of the send.
    private var isConnected: Bool {
        switch run.phase {
        case .found, .sending, .drawing: true
        default: false
        }
    }

    /// The found state's green, dark enough for white text in either mode.
    static let foundGreen = Color(red: 0.12, green: 0.52, blue: 0.27)

    /// The studio's warm ink, light at night.
    private var ink: Color {
        scheme == .dark ? Color(red: 0.93, green: 0.9, blue: 0.86) : Color(red: 0.24, green: 0.2, blue: 0.19)
    }

    /// Points at the outline's corner until the phone finds the frame, then
    /// says so where the scan sheet cannot cover it.
    @ViewBuilder private var cornerLabel: some View {
        if isConnected {
            Label(FrameScanner.foundMessage, systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Self.foundGreen, in: .capsule)
                .fixedSize()
                // Level with the corner, clear of the outline and the card.
                .offset(x: 16, y: -22)
                .transition(.scale(scale: 0.6, anchor: .topLeading).combined(with: .opacity))
        } else {
            Label("Frame's bottom-left corner", systemImage: "arrow.up.left")
                .font(.caption.weight(.semibold))
                .foregroundStyle(ink.opacity(0.75))
                .fixedSize()
                .transition(.opacity)
        }
    }

    // MARK: The picture pouring into the frame

    private static let flight = 1.1
    /// At most one ripple this often, however fast the packets land.
    private static let rippleGap = 0.4
    private static let rippleLife = 1.8

    /// Hairline rings spreading on the frame's glass where the pixels land,
    /// one per burst, settling once the last ones are in.
    private func drawRipples(in context: GraphicsContext, hold: Hold, now: Date) {
        guard run.isMoving else { return }
        var landings: [Date] = []
        for sent in run.packetTimes {
            let landing = sent.addingTimeInterval(Self.flight)
            if landing > now { break }
            if let last = landings.last, landing.timeIntervalSince(last) < Self.rippleGap { continue }
            landings.append(landing)
        }
        var pane = context
        pane.clip(to: hold.outline)
        for landing in landings.reversed() {
            let progress = now.timeIntervalSince(landing) / Self.rippleLife
            if progress > 1 { break }
            let radius = 5 + 52 * (1 - pow(1 - progress, 3))
            let ring = Path(ellipseIn: CGRect(x: hold.spot.x - radius, y: hold.spot.y - radius,
                                              width: radius * 2, height: radius * 2))
            pane.stroke(ring, with: .color(ink.opacity(0.34 * pow(1 - progress, 1.6))),
                        lineWidth: 1 - 0.5 * progress)
        }
    }

    /// A few pixels of each packet's rows flying from the polaroid into the
    /// reader's spot, in the colors they have on the panel.
    private func drawStream(in context: GraphicsContext, to spot: CGPoint, from picture: CGRect, now: Date) {
        let times = run.packetTimes
        let total: Int
        switch run.phase {
        case let .sending(_, count): total = count
        case .drawing: total = times.count
        default: return
        }
        let side = picture.width
        let edge = ink.opacity(0.22)
        for index in stride(from: times.count - 1, through: 0, by: -1) {
            let age = now.timeIntervalSince(times[index])
            if age > Self.flight { break }
            let row = min(VidaBayScreen.height - 1, index * VidaBayScreen.height / max(total, 1))
            for dot in 0..<7 {
                let column = (index * 97 + dot * 61 + dot * dot * 29) % VidaBayScreen.width
                let color = run.screen.pixels[row * VidaBayScreen.width + column].appearance
                let start = CGPoint(x: picture.minX + side * CGFloat(column) / CGFloat(VidaBayScreen.width),
                                    y: picture.minY + side * CGFloat(row) / CGFloat(VidaBayScreen.height))
                let control = CGPoint(x: (start.x + spot.x) / 2 + 20, y: min(start.y, spot.y) - 30)
                let u = min(1, max(0, (age - Double(dot) * 0.03) / Self.flight))
                let t = u * u * (3 - 2 * u)
                let point = CGPoint(
                    x: (1 - t) * (1 - t) * start.x + 2 * (1 - t) * t * control.x + t * t * spot.x,
                    y: (1 - t) * (1 - t) * start.y + 2 * (1 - t) * t * control.y + t * t * spot.y)
                let size = 6.5 - 3.5 * t
                let square = Path(roundedRect: CGRect(x: point.x - size / 2, y: point.y - size / 2,
                                                      width: size, height: size), cornerRadius: 1.2)
                let fade = 1 - 0.7 * t * t
                context.fill(square, with: .color(Color(red: Double(color.red) / 255, green: Double(color.green) / 255,
                                                        blue: Double(color.blue) / 255).opacity(fade)))
                context.stroke(square, with: .color(edge.opacity(fade)), lineWidth: 0.5)
            }
        }
    }

    // MARK: The card

    private var card: some View {
        PolaroidCard {
            picture
                .frame(width: StageLayout.pictureSide, height: StageLayout.pictureSide)
        }
        .overlay(alignment: .bottom) { caption.padding(.bottom, 18) }
        .overlay(alignment: .bottomTrailing) { badge.offset(x: 14, y: 12) }
        .rotationEffect(.degrees(-2))
    }

    /// The polaroid empties top down as the packets go, and stays empty once
    /// the picture is in the frame: the frame does the developing, not the
    /// app. A send that didn't get there leaves the picture where it was.
    @ViewBuilder private var picture: some View {
        switch run.phase {
        case .align, .waiting, .found, .finished(.interrupted), .finished(.unsupported), .finished(.noNFC):
            ScreenImage(image: run.preview)
        case .sending:
            ScreenImage(image: run.preview)
                .overlay(alignment: .top) { Drain(sent: run.sent) }
        case .drawing, .finished(.shown), .finished(.ask):
            EmptyFilm()
        }
    }

    @ViewBuilder private var caption: some View {
        let text: String? = switch run.phase {
        case .waiting: "Waiting for your frame…"
        case .found: "Keep still…"
        case .sending: "Sending to your frame…"
        case .drawing: "Drawing on your frame…"
        default: nil
        }
        if let text {
            HStack(spacing: 8) {
                if case .drawing = run.phase { ProgressView().controlSize(.small) }
                Text(text)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(EmptyFilm.ink)
            .tint(EmptyFilm.ink)
            .transition(.opacity)
        }
    }

    @ViewBuilder private var badge: some View {
        switch run.phase {
        case .finished(.shown): StageBadge(symbol: "checkmark", tint: .green)
        case .finished(.ask): StageBadge(symbol: "questionmark", tint: .blue)
        case .finished(.interrupted): StageBadge(symbol: "hand.raised", tint: .orange)
        case .finished(.unsupported): StageBadge(symbol: "questionmark.square.dashed", tint: Color(white: 0.45))
        case .finished(.noNFC): StageBadge(symbol: "antenna.radiowaves.left.and.right.slash", tint: Color(white: 0.45))
        default: EmptyView()
        }
    }

    // MARK: The bottom

    @ViewBuilder private func bottom(_ layout: StageLayout) -> some View {
        switch run.phase {
        case .align:
            VStack(spacing: 22) {
                Spacer()
                HStack(alignment: .center, spacing: 14) {
                    FrontHoldDiagram(preview: run.preview, ink: ink)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Hold your frame behind the phone")
                            .font(.headline)
                        Text("Picture facing you, tilted, its bottom-left corner on the outline's corner.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 24)
                wideButton("Start", prominent: true, action: start)
            }
            .padding(.bottom, 44)
            .frame(width: layout.size.width, height: layout.size.height)
            .transition(.opacity)
        case let .finished(ending):
            endingView(ending)
                .padding(.top, layout.textTop)
                .padding(.bottom, 44)
                .frame(width: layout.size.width, height: layout.size.height)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        default:
            EmptyView()
        }
    }

    private func endingView(_ ending: SendRun.Ending) -> some View {
        VStack(spacing: 10) {
            Text(title(ending))
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            if let message = message(ending) {
                Text(message)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Spacer()
            VStack(spacing: 10) {
                switch ending {
                case .shown:
                    wideButton("Done", prominent: true, action: leave)
                case .ask:
                    wideButton("Yes, it's there", prominent: true) { run.confirmShown() }
                    wideButton("Send again", prominent: false) { run.lineUpAgain() }
                case .interrupted:
                    wideButton("Try again", prominent: true) { run.lineUpAgain() }
                    wideButton("Not now", prominent: false, action: leave)
                case .unsupported, .noNFC:
                    wideButton("OK", prominent: true, action: leave)
                }
            }
        }
    }

    private func title(_ ending: SendRun.Ending) -> String {
        switch ending {
        case .shown: "It's on your frame"
        case .ask: "Is your picture on the frame?"
        case .interrupted: "The picture didn't go through"
        case .unsupported: "This frame isn't supported yet"
        case .noNFC: "This phone can't reach frames"
        }
    }

    private func message(_ ending: SendRun.Ending) -> String? {
        switch ending {
        case .shown:
            return "You can take your phone away."
        case .ask:
            return nil
        case .interrupted:
            return "The phone and the frame lost touch, so the frame didn't change. Line it up again and keep still."
        case .unsupported(.unknown):
            return "It didn't answer the way Snap frames do, so nothing was written."
        case .unsupported(.vidaBayHeaderless):
            return "This Snap has a chip (26 52) that inkframe can't write to yet. Nothing was written."
        case let .unsupported(.vidaBay(info)):
            return "inkframe draws \(VidaBayScreen.width) x \(VidaBayScreen.height) pictures, and this frame "
                + "reports a \(info.screen) screen. Nothing was written."
        case .noNFC:
            return "Sending a picture needs an iPhone with NFC."
        }
    }

    @ViewBuilder private func wideButton(_ title: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) { Text(title).fontWeight(.semibold).frame(maxWidth: .infinity) }
            .controlSize(.extraLarge)
            .padding(.horizontal, 28)
        if prominent {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.glass).foregroundStyle(.primary)
        }
    }
}

/// Where the stage puts things. The card sits high enough to stay above
/// Core NFC's sheet.
struct StageLayout {
    static let pictureSide: CGFloat = 176
    let size: CGSize

    var cardTop: CGFloat { size.height * 0.215 }

    /// The picture on the polaroid, in the stage's coordinates.
    var polaroidPicture: CGRect {
        CGRect(x: (size.width - Self.pictureSide) / 2, y: cardTop + Polaroid.margin,
               width: Self.pictureSide, height: Self.pictureSide)
    }

    /// Under the card, where a result's words start.
    var textTop: CGFloat {
        cardTop + Polaroid.margin + Self.pictureSide + Polaroid.strip + 34
    }
}

/// The real frame where it sits behind the phone, at its real size and
/// mostly off the screen: a pane of glass with a hairline edge.
private struct FrameGuide: View {
    let hold: Hold
    let ink: Color
    /// The phone has found the frame: the outline turns green.
    let found: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .glassEffect(.regular, in: Outline(path: hold.outline))
            Outline(path: hold.outline)
                .stroke(found ? SendStage.foundGreen : ink.opacity(0.35), lineWidth: found ? 3 : 1)
            Outline(path: hold.picture)
                .stroke(ink.opacity(0.16), lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A path already in the view's coordinates.
private struct Outline: Shape {
    let path: Path
    func path(in rect: CGRect) -> Path { path }
}

/// The polaroid once its picture has gone: blank film.
private struct EmptyFilm: View {
    /// Dark enough to read on the card in either mode.
    static let ink = Color(red: 0.36, green: 0.32, blue: 0.29)

    var body: some View {
        LinearGradient(colors: [Color(red: 0.91, green: 0.89, blue: 0.85), Color(red: 0.87, green: 0.85, blue: 0.81)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// The part of the polaroid already sent, emptied to blank film, with a soft
/// edge where the next rows leave.
private struct Drain: View {
    let sent: Double

    var body: some View {
        VStack(spacing: 0) {
            EmptyFilm()
                .frame(height: StageLayout.pictureSide * sent)
            LinearGradient(colors: [Color(red: 0.88, green: 0.86, blue: 0.82), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 12)
            Spacer(minLength: 0)
        }
    }
}

/// A round sticker on the card's corner, in the card's own white so it
/// reads the same in light and dark mode.
private struct StageBadge: View {
    let symbol: String
    let tint: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.title2.bold())
            .foregroundStyle(tint)
            .frame(width: 54, height: 54)
            .background(Polaroid.paper, in: .circle)
            .overlay { Circle().stroke(.black.opacity(0.08), lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .transition(.scale.combined(with: .opacity))
    }
}

/// The hold seen from the screen side, small and to scale: the frame behind
/// the phone's top-left corner, tilted, its picture facing you, and the
/// part the phone hides drawn as a dashed line.
struct FrontHoldDiagram: View {
    let preview: CGImage
    let ink: Color

    private static let scale: CGFloat = 0.69
    /// An iPhone 17 Pro, in millimetres.
    private static let phoneSize = CGSize(width: 71.9, height: 150)
    private static let phoneOrigin = CGPoint(x: 50, y: 78)

    var body: some View {
        Canvas { context, _ in
            let s = Self.scale
            let phone = CGRect(origin: Self.phoneOrigin,
                               size: CGSize(width: Self.phoneSize.width * s, height: Self.phoneSize.height * s))
            let corner = CGPoint(x: phone.minX + Hold.tip.width * s, y: phone.minY + Hold.tip.height * s)
            let placement = Hold.placement(corner: corner, scale: s)
            let outline = Hold.outline(placement)
            let card = Polaroid.paper

            context.fill(outline, with: .color(card))
            context.stroke(outline, with: .color(ink.opacity(0.3)), lineWidth: 0.75)
            var inside = context
            inside.concatenate(placement)
            inside.draw(Image(decorative: preview, scale: 1),
                        in: CGRect(x: SnapFrame.margin, y: SnapFrame.margin,
                                   width: SnapFrame.picture, height: SnapFrame.picture))

            let body = Path(roundedRect: phone, cornerRadius: 8)
            let glass = Path(roundedRect: phone.insetBy(dx: 2, dy: 2), cornerRadius: 6.5)
            context.fill(body, with: .color(Color(white: 0.2)))
            context.fill(glass, with: .color(Color(white: 0.32)))
            context.stroke(body, with: .color(ink.opacity(0.35)), lineWidth: 0.75)
            context.fill(Path(roundedRect: CGRect(x: phone.midX - 7, y: phone.minY + 5, width: 14, height: 4),
                              cornerRadius: 2), with: .color(Color(white: 0.08)))

            var behind = context
            behind.clip(to: glass)
            behind.stroke(outline, with: .color(.white.opacity(0.6)),
                          style: StrokeStyle(lineWidth: 0.75, dash: [2.5, 2]))
        }
        .frame(width: 112, height: 190)
        .accessibilityElement()
        .accessibilityLabel("The frame behind the phone's top-left corner, tilted, its picture facing you.")
    }
}
