import AppKit
import SwiftUI

/// The source list (SIDE-*). Sections and their + buttons live in the list itself, like Mail and Notes.
final class SidebarViewController: NSViewController {
    let controller: SidebarController
    private let model: AppModel
    private var observer: ObservationLoop?
    private var updateObserver: ObservationLoop?
    private var listBottom: NSLayoutConstraint!

    init(model: AppModel) {
        self.model = model
        controller = SidebarController(model: model)
        super.init(nibName: nil, bundle: nil)
        model.sidebarController = controller
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override func loadView() {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = controller.outline
        // An update waiting: a small card at the sidebar's foot (the list makes room for it).
        let pill = NSHostingView(rootView: UpdatePill(updater: AppDelegate.shared.updater))
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.sizingOptions = [.intrinsicContentSize]
        pill.safeAreaRegions = []
        let container = NSView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scroll)
        container.addSubview(pill)
        listBottom = scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            listBottom,
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            pill.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            pill.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            pill.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
        ])
        view = container
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        observer = ObservationLoop { [weak self] in
            guard let self else { return }
            _ = (self.model.snapshot, self.model.counts, self.model.sidebarSelection, self.model.groupPendingRename,
                 self.model.previewExpandAllGroups)
            self.controller.update()
        }
        updateObserver = ObservationLoop { [weak self] in
            let waiting = AppDelegate.shared.updater.pendingUpdate != nil
            // The list ends above the card, which is see-through.
            self?.listBottom.constant = waiting ? -58 : 0
        }
    }
}
