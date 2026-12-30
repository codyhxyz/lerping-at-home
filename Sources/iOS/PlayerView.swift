import SwiftUI

/// The whole app: one look filling the screen, and a bar that gets out of its way.
struct PlayerView: View {
    let stage: Stage
    @Environment(\.horizontalSizeClass) private var width
    @State private var showsBar = true
    @State private var showsLibrary = false
    @State private var showsTuning = false
    @State private var video = LoopVideo()
    /// Counts what the person has done, so that each thing restarts the wait.
    @State private var touches = 0

    private static let linger: Duration = .seconds(4)
    private var isWide: Bool { width == .regular }

    var body: some View {
        StageView(stage: stage) { withAnimation(.smooth) { showsBar.toggle() }; touches += 1 }
            .ignoresSafeArea()
            .overlay(alignment: .topLeading) { if showsBar { title.transition(.opacity) } }
            .overlay(alignment: .top) { readout }
            .overlay(alignment: .topTrailing) {
                if showsTuning && isWide {
                    TuningView(stage: stage)
                        .frame(width: 340)
                        .glassEffect(.regular, in: .rect(cornerRadius: 28))
                        .padding([.top, .horizontal])
                        .padding(.bottom, 84) // the bar's
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottom) {
                if showsBar { bar.transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .background(.black)
            .sheet(isPresented: Binding { showsTuning && !isWide } set: { showsTuning = $0 }) {
                TuningView(stage: stage)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .presentationDetents([.fraction(0.4), .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.4)))
            }
            .sheet(isPresented: $showsLibrary) {
                LibraryView(stage: stage).presentationSizing(.page)
            }
            .sheet(item: $video.finished) { ShareSheet(url: $0.url) }
            .alert("Couldn’t make the video", isPresented: $video.failed) {}
            .task(id: touches) {
                try? await Task.sleep(for: Self.linger)
                guard !Task.isCancelled, !showsTuning, !showsLibrary, !video.isWorking else { return }
                withAnimation(.smooth) { showsBar = false }
            }
            .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(stage.shader.cardTitle).font(.title2.weight(.semibold))
            if let look = stage.entry.preset { Text(look).foregroundStyle(.secondary) }
        }
        .shadow(color: .black.opacity(0.6), radius: 8)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .allowsHitTesting(false)
    }

    @ViewBuilder private var readout: some View {
        if !stage.readout.isEmpty {
            HStack(spacing: 20) {
                ForEach(stage.readout) { item in
                    HStack(spacing: 8) {
                        Text(item.label).foregroundStyle(.secondary)
                        Text(item.value).monospacedDigit()
                    }
                }
            }
            .font(.callout)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .glassEffect()
            .padding(.top, 12)
            .allowsHitTesting(false)
        }
    }

    private var bar: some View {
        HStack(spacing: isWide ? 12 : 2) {
            button("Library", "square.grid.2x2") { showsLibrary = true }
            button("Previous", "chevron.left") { stage.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            button(stage.isPlaying ? "Pause" : "Play", stage.isPlaying ? "pause.fill" : "play.fill") {
                stage.togglePlaying()
            }.keyboardShortcut(.space, modifiers: [])
            button("Next", "chevron.right") { stage.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            button("Shuffle", "shuffle", isOn: stage.isShuffling) { stage.toggleShuffle() }
            button("Tune", "slider.horizontal.3", isOn: showsTuning) { withAnimation(.smooth) { showsTuning.toggle() } }
            if video.isWorking {
                Button { video.cancel() } label: {
                    ProgressView(value: video.progress).progressViewStyle(.circular).frame(width: 48, height: 48)
                }
                .accessibilityLabel("Cancel video")
            } else {
                button("Share video", "square.and.arrow.up") { video.make(from: stage) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .glassEffect(.regular.interactive())
        .padding(.bottom, 12)
    }

    private func button(_ name: String, _ symbol: String, isOn: Bool = false,
                        action: @escaping () -> Void) -> some View {
        Button { action(); touches += 1 } label: {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(isOn ? Color.accentColor : .primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 48, height: 48)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .accessibilityLabel(name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
