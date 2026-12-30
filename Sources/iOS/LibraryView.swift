import SwiftUI

/// Every screensaver, on the Mac's shelves.
struct LibraryView: View {
    let stage: Stage
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var width
    @State private var search = ""

    private var cardWidth: CGFloat { width == .regular ? 176 : 124 }

    private var shelves: [(name: String, shaders: [LerpShader])] {
        LerpShaderCategory.shelves.compactMap { name in
            let shaders = stage.shaders.filter { $0.category == name }
            return shaders.isEmpty ? nil : (name, shaders)
        }
    }

    private var found: [LerpShader] {
        stage.shaders.filter { shader in
            shader.cardTitle.localizedStandardContains(search)
                || shader.presets.contains { $0.name.localizedStandardContains(search) }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if search.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 28) {
                        ForEach(shelves, id: \.name) { shelf in
                            VStack(alignment: .leading, spacing: 12) {
                                Text(shelf.name).font(.title3.weight(.semibold)).padding(.horizontal, 20)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(alignment: .top, spacing: 14) { cards(shelf.shaders) }
                                        .padding(.horizontal, 20)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 12)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth), spacing: 14, alignment: .top)],
                              spacing: 20) { cards(found) }
                        .padding(20)
                }
            }
            .overlay { if !search.isEmpty && found.isEmpty { ContentUnavailableView.search(text: search) } }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink { CreditsView() } label: { Label("Credits", systemImage: "info.circle") }
                }
            }
        }
    }

    private func cards(_ shaders: [LerpShader]) -> some View {
        ForEach(shaders, id: \.name) { shader in
            if let job = RotationThumbnails.cards(for: [shader]).first {
                Button { stage.play(job.entry); dismiss() } label: {
                    Card(job: job, stills: stage.stills, width: cardWidth, isCurrent: stage.entry.shader == shader.name)
                }
                .buttonStyle(.plain)
                .hoverEffect(.lift)
            }
        }
    }
}

private struct Card: View {
    let job: RotationThumbnails.Job
    let stills: RotationThumbnails
    let width: CGFloat
    let isCurrent: Bool
    @State private var still: LerpImage?

    /// One at a time, on a thread of its own. A picture decode blocks, and a
    /// screenful of them in tasks took every thread Swift's tasks share.
    private static let decoding = DispatchQueue(label: "lerping.cards", qos: .userInitiated)

    private static func decode(_ url: URL) async -> LerpImage? {
        await withCheckedContinuation { done in
            decoding.async { done.resume(returning: RotationThumbnails.decodedImage(at: url)) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color(white: 0.12)
                .overlay { if let still { Image(uiImage: still).resizable().scaledToFill().transition(.opacity) } }
                .frame(width: width, height: width * 1.5)
                .clipShape(.rect(cornerRadius: 14))
                .overlay { if isCurrent { RoundedRectangle(cornerRadius: 14).stroke(Color.accentColor, lineWidth: 3) } }
            Text(job.shader.cardTitle).font(.footnote).lineLimit(2).frame(width: width, alignment: .leading)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .task(id: job.entry) {
            guard let url = stills.existingURL(entry: job.entry, source: job.shader.source) else { return }
            let image = await Self.decode(url)
            withAnimation(.easeOut(duration: 0.15)) { still = image }
        }
    }
}
