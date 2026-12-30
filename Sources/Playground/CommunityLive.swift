import Foundation

// The one Community file LerpPreview does not compile: it is what ties the rest
// to the app's shaders and settings, which the self-test must not reach.

extension CommunityClient {
    /// The service over the user's own files, `library` and rotation.
    static func live(library: ShaderLibrary) -> CommunityClient {
        var origin = PortableLinks.origin
        var folder = LerpFileLocations.homeDirectories(appending: "Library/Application Support/Lerping")[0]
        if let text = ProcessInfo.processInfo.environment[CommunityHTTP.originVariable] {
            guard let test = CommunityHTTP.testOrigin(text) else {
                fatalError("\(CommunityHTTP.originVariable) is not an https origin or one on this Mac: \(text)")
            }
            origin = test
            // Another server's account would lock the user out of this one's.
            folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("lerp-community-\(test.host!)-\(test.port ?? 443)")
        }
        return CommunityClient(http: CommunityHTTP(origin: origin), folder: folder, workspace: .live(library: library))
    }
}

extension CommunityWorkspace {
    static var liveFolder: URL { ShaderLocations.collectionDirectories()[0] }

    static func live(library: ShaderLibrary) -> CommunityWorkspace {
        CommunityWorkspace(
            folder: liveFolder,
            catalog: { library.catalog() },
            installed: { RotationStore.installed() },
            compile: { shader in
                // The device's compiler is shared. The library is one apart, so
                // that a shader that fails leaves no error in the app's own.
                let trial = ShaderLibrary(device: library.device)
                guard shader.isSupported(on: trial.device) else {
                    throw CommunityError.shader(shader.displayName, "cannot run on this Mac")
                }
                do {
                    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                        trial.pipeline(for: shader, qos: .userInitiated) { done.resume(with: $0.map { _ in }) }
                    }
                } catch {
                    LerpPipelineCompiler.log.error("""
                        \(shader.name, privacy: .public) does not compile: \
                        \(String(describing: error), privacy: .public)
                        """)
                    throw CommunityError.shader(shader.displayName, "does not compile")
                }
            },
            record: { id, catalog, previous in try RotationStore.install(id, catalog: catalog, replacing: previous) },
            forget: { id, catalog in try RotationStore.remove(id, catalog: catalog) },
            filesChanged: {
                NotificationCenter.default.post(name: RotationStore.changedElsewhere, object: RotationStore.filesChanged)
            })
    }
}
