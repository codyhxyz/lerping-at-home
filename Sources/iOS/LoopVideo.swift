import SwiftUI
import UIKit

/// Ten seconds of the look as it is now, as a file to send: the Mac's loop
/// export, in the shape the device is being held.
@MainActor @Observable
final class LoopVideo {
    struct File: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private(set) var isWorking = false
    private(set) var progress = 0.0
    var finished: File?
    var failed = false
    @ObservationIgnored private var job: LerpLoopExport.Cancellation?

    func make(from stage: Stage) {
        guard !isWorking, let parameters = stage.view.parameterValues else { return }
        let shape = stage.view.bounds.size
        let size = shape.width > shape.height ? (1920, 1080) : (1080, 1920)
        let look = LerpLoopExport.Look(shader: stage.shader, parameters: parameters,
                                       seed: stage.view.seed, startTime: stage.view.time)
        let name = stage.shader.cardTitle + ".mp4"
        isWorking = true
        progress = 0
        job = LerpLoopExport.start(
            look: look, width: size.0, height: size.1, mode: .crossfade(windowSeconds: 1.5),
            to: URL.temporaryDirectory.appending(path: name),
            progress: { frames in
                Task { @MainActor in self.progress = Double(frames) / Double(LerpLoopExport.frameCount) }
            },
            completion: { result in
                Task { @MainActor in self.done(result) }
            })
    }

    func cancel() { job?.cancel() }

    private func done(_ result: Result<URL, Error>) {
        isWorking = false
        job = nil
        switch result {
        case .success(let url): finished = File(url: url)
        case .failure(LerpLoopExport.Failure.cancelled): break
        case .failure(let error):
            LerpMetalView.log.error("video: \(error.localizedDescription, privacy: .public)")
            failed = true
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
