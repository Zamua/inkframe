import InkframeCore
import PhotosUI
import SwiftUI

/// The app's one screen: the picture on an instant-photo card, framed by
/// dragging and pinching, shown in the panel's colors, and sent from the
/// glass bar at the bottom.
struct StudioView: View {
    @State private var studio = Studio()
    @State private var scanner = FrameScanner()
    @State private var pickerItem: PhotosPickerItem?
    /// The send on screen, if any.
    @State private var run: SendRun?
    /// The hidden diagnostic on screen, if any.
    @State private var report: DiagnosticReport?
    /// The last send that reached a frame, for "Last send details". Kept in
    /// memory only.
    @State private var lastSend: DiagnosticReport?

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Spacer()
                PolaroidCard { picture }
                    .rotationEffect(.degrees(-2))
                    .padding(.horizontal, 40)
                underCard
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .background(Paper())
            .navigationTitle("inkframe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .onChange(of: pickerItem) {
                guard let item = pickerItem else { return }
                pickerItem = nil
                Task { await studio.pick(item) }
            }
        }
        .onOpenURL(perform: open)
        .tint(Accent.ink)
        .fullScreenCover(item: $run) { run in
            SendStage(run: run) {
                Task { await run.send(with: scanner) }
            } close: {
                lastSend = run.details ?? lastSend
                self.run = nil
            }
        }
        .sheet(item: $report) { DiagnosticReportView(report: $0) }
        #if DEBUG
        .task { showMockStage() }
        #endif
    }

    // MARK: The card

    @ViewBuilder private var picture: some View {
        if let photo = studio.photo {
            CropSurface(photo: photo, crop: Binding(get: { studio.crop }, set: { studio.adjust($0) }),
                        onEnd: studio.finishAdjusting)
                .overlay { developed }
                .animation(studio.previewIsCurrent ? .easeIn(duration: 0.6) : .easeOut(duration: 0.15),
                           value: studio.previewIsCurrent)
                .animation(.easeInOut(duration: 0.3), value: studio.previewVersion)
                .accessibilityElement()
                .accessibilityLabel("Your picture, as the frame will show it")
                .accessibilityHint("Drag to move it, pinch to zoom.")
        } else {
            // The label is built outside the main actor: read state first.
            let loading = studio.loading
            PhotosPicker(selection: $pickerItem, matching: .images) {
                ZStack {
                    Color(white: 0.92)
                    if loading {
                        ProgressView().controlSize(.large).tint(.secondary)
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "photo.badge.plus")
                                .font(.system(size: 40, weight: .light))
                            Text("Choose a photo")
                                .font(.headline)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                .aspectRatio(1, contentMode: .fit)
            }
            .buttonStyle(.plain)
        }
    }

    /// The picture in the panel's colors over the photo, faded out while the
    /// photo moves and back in, like an instant photo developing, once the
    /// new render is in.
    @ViewBuilder private var developed: some View {
        ZStack {
            if studio.previewIsCurrent, let preview = studio.preview {
                ScreenImage(image: preview)
                    .id(studio.previewVersion)
                    .transition(.opacity)
            }
            if studio.loading { ProgressView().controlSize(.large).tint(.secondary) }
        }
        .allowsHitTesting(false)
    }

    /// The look picker, then a hint, or Reset once the photo has been moved.
    @ViewBuilder private var underCard: some View {
        VStack(spacing: 12) {
            if studio.photo != nil {
                Picker("Look", selection: $studio.rendering) {
                    Text("Dots").tag(Rendering.dithered)
                    Text("Flat").tag(Rendering.posterized)
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
            }
            ZStack {
                hint.opacity(studio.isCropped ? 0 : 1)
                if studio.isCropped {
                    Button("Reset", systemImage: "arrow.counterclockwise") { studio.resetCrop() }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .buttonStyle(.glass)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .frame(height: 36)
            .animation(.spring(duration: 0.35, bounce: 0.4), value: studio.isCropped)
        }
    }

    private var hint: some View {
        Group {
            if studio.loadFailed {
                Text("That photo couldn't be opened. Try another one.")
            } else if studio.photo == nil {
                Text("Pick a photo to put on your frame")
            } else {
                Text("Drag and pinch the picture to frame it")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    // MARK: The bar

    /// The diagnostics, both read-only.
    @ViewBuilder private var diagnostics: some View {
        Button(IdentifyFrame.title, systemImage: "magnifyingglass") {
            Task { report = await IdentifyFrame.run(with: scanner) }
        }
        Button("Last send details", systemImage: "list.bullet.rectangle") { report = lastSend }
            .disabled(lastSend == nil)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .bottomBar) {
            PhotosPicker(selection: $pickerItem, matching: .images) {
                Label("Photos", systemImage: "photo.on.rectangle")
            }
            .tint(.primary)
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            // A long press offers the diagnostics, even with no photo: then
            // the button only looks off, and a tap does nothing.
            Button(action: startSend) { sendLabel }
                .buttonStyle(.glassProminent)
                .tint(sendFill)
                .contextMenu {
                    diagnostics
                } preview: {
                    // The bar lifts only the label off its glass: show the
                    // whole capsule instead.
                    sendLabel
                        .padding(.vertical, 12)
                        .padding(.horizontal, 14)
                        .background(sendFill, in: .capsule)
                }
                .accessibilityHint(studio.canSend ? "" : "Pick a photo first. Touch and hold for frame tools.")
        }
    }

    private var sendFill: Color { studio.canSend ? Accent.ink : Accent.offFill }

    private var sendLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "wave.3.right")
            Text("Send to frame")
        }
        .fontWeight(.semibold)
        .padding(.horizontal, 6)
        .foregroundStyle(studio.canSend ? Accent.onInk : Accent.onOffFill)
    }

    private func startSend() {
        guard studio.canSend, let screen = studio.screen, let preview = studio.preview else { return }
        run = SendRun(screen: screen, preview: preview)
    }

    /// Another app handed over a photo (Share → inkframe): it goes on the
    /// card. A report, or a send stage left from before, closes first; a
    /// stage with pixels in flight stays (the scan ends when the app leaves
    /// the screen, so it is not expected).
    private func open(_ url: URL) {
        guard url.isFileURL else { return }
        report = nil
        if let run, !run.isMoving {
            lastSend = run.details ?? lastSend
            self.run = nil
        }
        Task { await studio.open(url) }
    }

    #if DEBUG
    /// The send stage in the simulator, which has no NFC:
    /// `-mockStage <phase>` (see `SendRun.mock`), or `-mockIdentify YES` /
    /// `-mockLastSend YES` for a diagnostic's report.
    private func showMockStage() {
        if UserDefaults.standard.bool(forKey: "mockIdentify") {
            Task { report = await IdentifyFrame.mock() }
        }
        if UserDefaults.standard.bool(forKey: "mockLastSend") {
            Task {
                lastSend = await MockFrame.lastSend()
                report = lastSend
            }
        }
        guard let stage = UserDefaults.standard.string(forKey: "mockStage") else { return }
        Task {
            while !studio.canSend { try? await Task.sleep(for: .milliseconds(100)) }
            startSend()
            run?.mock(stage, ending: UserDefaults.standard.string(forKey: "mockEnding"))
        }

    }
    #endif
}
