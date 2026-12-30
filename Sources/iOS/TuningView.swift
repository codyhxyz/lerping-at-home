import SwiftUI

/// The look's own knobs: its presets, then whatever its file declares.
struct TuningView: View {
    let stage: Stage
    /// What the knobs need, so that the panel is no taller than they are.
    @State private var height: CGFloat = 0

    private var parameters: [LerpParam] { stage.shader.parameters.filter { !Stage.isCamera($0) } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Reset", systemImage: "arrow.counterclockwise") { stage.reset() }
                    .disabled(!stage.isChanged)
                Spacer()
                Button("Surprise me", systemImage: "dice") { stage.roll() }
                    .disabled(parameters.isEmpty)
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            .buttonBorderShape(.circle)
            .buttonStyle(.glass)
            .padding([.horizontal, .top], 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if stage.looks.count > 1 { presets }
                    // A drifting value has its slider drift with it.
                    TimelineView(.animation(minimumInterval: 1 / 15, paused: !stage.drifts)) { _ in
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(parameters, id: \.name) { ParameterRow(stage: stage, param: $0) }
                        }
                    }
                }
                .padding(20)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: height)
        }
    }

    private var presets: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(stage.looks, id: \.key) { look in
                    let isOn = look == stage.entry
                    Button(look.displayName) { stage.play(look) }
                        .font(.callout)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: .capsule)
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
        .scrollClipDisabled()
    }
}

private struct ParameterRow: View {
    let stage: Stage
    let param: LerpParam

    var body: some View {
        switch param.type {
        case .float, .int:
            VStack(alignment: .leading, spacing: 4) {
                Text(param.label).font(.callout)
                Slider(value: number, in: param.min...param.max) { Text(param.label) }
            }
        case .bool:
            Toggle(param.label, isOn: Binding { number.wrappedValue != 0 } set: { number.wrappedValue = $0 ? 1 : 0 })
                .font(.callout)
        case .color:
            ColorPicker(param.label, selection: color).font(.callout)
        }
    }

    private var number: Binding<Double> {
        Binding { stage.value(param.name)?.scalarValue ?? param.min }
            set: { stage.set(param.name, .scalar($0)) }
    }

    private var color: Binding<Color> {
        Binding {
            let c = stage.value(param.name)?.colorValue ?? .one
            return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z), opacity: Double(c.w))
        } set: { stage.set(param.name, .color(LerpColor($0).lerp)) }
    }
}
