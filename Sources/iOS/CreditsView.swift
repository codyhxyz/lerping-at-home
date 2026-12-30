import SwiftUI

/// Who made what, on which terms, and where the source is.
struct CreditsView: View {
    private static let version = Bundle.main.infoDictionary!["CFBundleShortVersionString"] as! String
    private static let build = Bundle.main.infoDictionary!["CFBundleVersion"] as! String

    var body: some View {
        List {
            Section {
                NavigationLink("Screensavers, captures and code") { document("NOTICE.txt") }
                Link("Source code", destination: URL(string: "https://github.com/codyhxyz/lerping-at-home")!)
            } footer: {
                Text("Lerping \(Self.version) (\(Self.build)). © 2026 Cody Hergenroeder.")
            }
            Section("Licenses") {
                NavigationLink("GNU AGPL 3.0") { document("LICENSE") }
                NavigationLink("Apache 2.0") { document("growing-ca/APACHE-2.0.txt") }
                NavigationLink("Creative Commons BY 4.0") { document("growing-ca/LICENSE") }
                Link("Creative Commons BY-SA 4.0",
                     destination: URL(string: "https://creativecommons.org/licenses/by-sa/4.0/legalcode")!)
            }
        }
        .navigationTitle("Credits")
    }

    private func document(_ path: String) -> some View {
        Document(text: Self.reflow(try! String(contentsOf: Bundle.main.resourceURL!.appending(path: path), encoding: .utf8)))
            .ignoresSafeArea(edges: .bottom)
            .navigationBarTitleDisplayMode(.inline)
    }

    /// These files are set to 80 columns. Joins each paragraph's lines so that
    /// it fits any width; a capture's line, which opens with its quoted name,
    /// and the rule under a heading each end the line before.
    static func reflow(_ text: String) -> String {
        var paragraphs = [""]
        for line in text.components(separatedBy: "\n") {
            let words = line.trimmingCharacters(in: .whitespaces)
            if words.isEmpty || words.allSatisfy({ "-=".contains($0) }) {
                if paragraphs.last != "" { paragraphs.append("") }
            } else if line.hasPrefix("  \"") {
                paragraphs.append(words)
            } else {
                paragraphs[paragraphs.count - 1] += (paragraphs.last == "" ? "" : " ") + words
            }
        }
        return paragraphs.joined(separator: "\n\n")
    }
}

/// A text view, because it finds the links and a long licence scrolls at once.
private struct Document: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.dataDetectorTypes = .link
        view.font = .preferredFont(forTextStyle: .footnote)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 32, right: 16)
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {}
}
