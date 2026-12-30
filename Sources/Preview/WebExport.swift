import Foundation

/// `LerpPreview --web-json`: every shader a browser could be asked to play, as
/// `platform/scripts/play.mjs` reads it. The Metal is exactly what the app
/// compiles, prelude and all, and a look's values are the ones the app would
/// bind, so nothing about a `.metal` file is worked out a second time in
/// JavaScript.
///
/// Left out: a shader that asks for something a web page cannot have
/// (`// lerp-requires:`), and one fed by a data provider the page has no
/// version of. Those need the app.
enum WebExport {
    static func json(for shaders: [LerpShader]) throws -> Data {
        let entries = shaders.compactMap(entry)
        return try JSONSerialization.data(withJSONObject: entries, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func entry(_ shader: LerpShader) -> [String: Any]? {
        guard shader.requirements.isEmpty else { return nil }
        let data = shader.dataProviderName
        let extra: String
        switch data?.split(separator: ":").first.map(String.init) {
        case nil: extra = ""
        case "splat": extra = SplatData.lookPrelude
        case "clock": extra = ClockData(mode: .still).metalPrelude
        default: return nil
        }
        let defaults = shader.defaultParameterValues()
        let looks = [look(nil, defaults)] + shader.presets.map { preset in
            var values = defaults
            values.apply(preset)
            return look(preset.name, values)
        }
        return [
            "name": shader.name, "data": data ?? NSNull(),
            "source": LerpPrelude.source(parameters: shader.parameters, extra: extra) + shader.source,
            "params": shader.parameters.map { param -> [String: Any] in
                ["name": param.name, "type": param.type.rawValue, "min": param.min, "max": param.max]
            },
            "looks": looks,
            "camera": shader.cameraSettings.mapValues { Double($0) },
        ]
    }

    private static func look(_ name: String?, _ values: LerpParameterValues) -> [String: Any] {
        ["name": name ?? NSNull(),
         "values": values.values.mapValues(plain),
         "drift": values.activeAnimations.mapValues { animation -> [String: Any] in
             ["low": plain(animation.low), "high": plain(animation.high), "period": animation.period]
         }]
    }

    private static func plain(_ value: LerpParamValue) -> Any {
        switch value {
        case .scalar(let number): return number
        case .color(let c): return [c.x, c.y, c.z, c.w].map(Double.init)
        }
    }
}
