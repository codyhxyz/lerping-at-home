import AppKit

/// What moves the view of a look that declares `parallax`: one choice, with the
/// same names on the player bar and in Shader › Move View With.
///
/// It used to be an on/off switch for head tracking drawn as a chip that read
/// "Head", "Head off" or "Pointer". The pointer was only what happened when the
/// camera could not be had, so with a working camera no number of clicks chose
/// it, and the chip's x turned tracking off without the chip going anywhere.
enum ViewInput: String, CaseIterable {
    case pointer, head

    static let heading = "Move View With"

    var title: String {
        switch self {
        case .pointer: "Pointer"
        case .head: "Head Tracking"
        }
    }

    var symbol: String {
        switch self {
        case .pointer: "cursorarrow"
        case .head: "person.fill.viewfinder"
        }
    }

    /// The choice as remembered: a Bool since before the pointer could be
    /// chosen, so off now means the pointer.
    private static let key = "TrackHead"
    static var remembered: ViewInput {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true ? .head : .pointer }
        set { UserDefaults.standard.set(newValue == .head, forKey: key) }
    }

    static func menuItems() -> [NSMenuItem] {
        let choices = allCases.map { input in
            let item = NSMenuItem(title: input.title, action: #selector(PlaygroundWindowController.chooseViewInput(_:)),
                                  keyEquivalent: "")
            item.representedObject = input
            return item
        }
        return choices + [.separator(), NSMenuItem(title: "Recentre Head",
                                                   action: #selector(PlaygroundWindowController.recenterHead(_:)),
                                                   keyEquivalent: "")]
    }
}
