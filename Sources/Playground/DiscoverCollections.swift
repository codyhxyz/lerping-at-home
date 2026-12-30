import AppKit

/// The collections on this Mac as a strip that keeps in step with what is
/// installed: Discover's first tab, and all there is to the first-launch
/// window.
final class DiscoverCollections: NSView, DiscoverPage {
    /// A poster was clicked. Without this they are only pictures.
    var onOpen: ((DiscoverItem) -> Void)? {
        didSet {
            strip.onOpen = onOpen == nil ? nil : { [weak self] id in
                if let self, let item = items[id] { onOpen?(item) }
            }
        }
    }

    private let model: DiscoverModel
    private let strip = CollectionStripView()
    private var items: [String: DiscoverItem] = [:]

    let minimumSize = DiscoverController.oneCard
    var firstView: NSView? { strip }

    init(_ model: DiscoverModel) {
        self.model = model
        super.init(frame: .zero)
        fill(with: strip)
        strip.onPress = { [weak self] id in
            if let self, let item = items[id] { self.model.press(item) }
        }
        strip.onNeedPoster = { [weak self] id in
            guard let self, let item = items[id] else { return }
            self.model.posters.find(for: item, in: self.model.catalog) { [weak self] in self?.strip.setPoster($0, for: id) }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(modelChanged),
                                               name: DiscoverModel.changed, object: model)
    }

    required init?(coder: NSCoder) { nil }

    func appear(again: Bool) { show() }

    @objc private func modelChanged() { if window?.isVisible == true { show() } }

    private func show() {
        let all = model.collections
        items = Dictionary(uniqueKeysWithValues: all.map { ($0.id.description, $0) })
        let tiers: [(String, LerpCollection.Tier?)] = [("Recommended", .recommended), ("Extras", .extra), ("Community", nil)]
        strip.show(tiers.compactMap { title, tier in
            let cards = all.filter { $0.collection.tier == tier }.map(model.card)
            return cards.isEmpty ? nil : CollectionStripView.Run(title: title, cards: cards)
        })
    }
}
