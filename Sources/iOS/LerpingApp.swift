import SwiftUI

@main
struct LerpingApp: App {
    @State private var stage: Stage

    init() {
        // A person is holding this and looking at it, as with the playground.
        LerpPowerMonitor.savesPower = false
        _stage = State(initialValue: Stage())
    }

    var body: some Scene {
        WindowGroup {
            PlayerView(stage: stage)
                .preferredColorScheme(.dark)
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
        }
    }
}
