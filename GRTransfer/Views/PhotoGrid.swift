import SwiftUI
import UIKit
import QuartzCore

/// What the grid draws on a photo's corner.
struct GridMark: Equatable {
    var transferred = false
    var skipped = false
    var favourite = false
    /// Off on the Transferred page, where every photo would have one.
    var showsTick = true
}

/// The photo grid: one section per day. A tap opens a photo, a hold starts selecting, and a drag then selects a run.
struct PhotoGrid: UIViewRepresentable {
    let sections: [PhotoSection]
    let isSelecting: Bool
    @Binding var selection: Set<String>
    let imageVersion: Int
    let topInset: CGFloat
    let bottomInset: CGFloat
    /// The photo that was open full screen; when this changes to a non-nil id, scroll so that it's visible (centered if off screen, no scroll if already fully visible).
    let reveal: String?
    let image: (String) -> UIImage?
    let mark: (CameraPhoto) -> GridMark
    let onVisible: ([CameraPhoto]) -> Void
    let onOpen: (CameraPhoto) -> Void
    /// Hold: start selecting with this photo.
    let onStartSelecting: (CameraPhoto) -> Void
    let onRefresh: (() async -> Void)?     // nil: no pull to refresh
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIView(context: Context) -> UICollectionView { context.coordinator.makeView() }
    func updateUIView(_ uiView: UICollectionView, context: Context) { context.coordinator.update(with: self) }
    static func dismantleUIView(_ uiView: UICollectionView, coordinator: Coordinator) { coordinator.stopDisplayLink() }
    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate, UIGestureRecognizerDelegate {
        private struct DragState {
            let range: RangeSelection
            var lastIndex: Int
            var lastSelection: Set<String>
        }
        private var parent: PhotoGrid
        private let grid: GridView
        private let refresh = UIRefreshControl()
        private var dataSource: UICollectionViewDiffableDataSource<String, String>!
        private var photosByID: [String: CameraPhoto] = [:]
        private var order: [String] = []
        private var indexByID: [String: Int] = [:]
        private var appliedSections: [PhotoSection] = []
        private var appliedImageVersion: Int
        private var appliedIsSelecting: Bool
        private var appliedReveal: String?
        private var lastSelection: Set<String>
        private var lastVisibleIDs: [String]?
        private var visibleScheduled = false
        private var drag: DragState?
        private var dragFromHold = false
        private var displayLink: CADisplayLink?
        private var panRecognizer: UIPanGestureRecognizer!, longPressRecognizer: UILongPressGestureRecognizer!
        private let selectionFeedback = UISelectionFeedbackGenerator()
        init(parent: PhotoGrid) {
            self.parent = parent
            self.grid = GridView(frame: .zero, collectionViewLayout: Self.makeLayout())
            self.appliedImageVersion = parent.imageVersion
            self.appliedIsSelecting = parent.isSelecting
            self.lastSelection = parent.selection
            super.init()
            grid.onLayout = { [weak self] in self?.scheduleVisible() }
        }
        private static func makeLayout() -> UICollectionViewLayout {
            UICollectionViewCompositionalLayout { sectionIndex, environment in
                // Three columns, two gaps. A hair less, so rounding can't push the third to a new row.
                let side = max(1, (environment.container.effectiveContentSize.width - 4) / 3 - 0.01)
                let itemSize = NSCollectionLayoutSize(widthDimension: .absolute(side), heightDimension: .absolute(side))
                let items = (0..<3).map { _ in NSCollectionLayoutItem(layoutSize: itemSize) }
                let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(side))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: items)
                group.interItemSpacing = .fixed(2)
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = 2
                let headerSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44))
                section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: headerSize, elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)]
                return section
            }
        }
        private var isSelectingNow: Bool { parent.isSelecting || drag != nil }
        func makeView() -> UICollectionView {
            grid.backgroundColor = .themeBg; grid.accessibilityIdentifier = "photoGrid"
            grid.contentInsetAdjustmentBehavior = .never; grid.alwaysBounceVertical = true
            grid.register(Cell.self, forCellWithReuseIdentifier: Cell.reuseID)
            grid.register(Header.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: Header.reuseID)
            grid.delegate = self
            applyInsets()
            applyRefreshControl()
            let dataSource = UICollectionViewDiffableDataSource<String, String>(collectionView: grid) { [weak self] view, indexPath, id in
                let cell = view.dequeueReusableCell(withReuseIdentifier: Cell.reuseID, for: indexPath) as! Cell
                guard let self, let photo = self.photosByID[id] else { return cell }
                cell.configure(photo: photo, image: self.parent.image(id), mark: self.parent.mark(photo),
                               selected: self.lastSelection.contains(id), selecting: self.isSelectingNow)
                return cell
            }
            dataSource.supplementaryViewProvider = { [weak self] view, kind, indexPath -> UICollectionReusableView? in
                let header = view.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: Header.reuseID, for: indexPath) as! Header
                self?.configure(header, at: indexPath)
                return header
            }
            self.dataSource = dataSource
            panRecognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            panRecognizer.maximumNumberOfTouches = 1; panRecognizer.delegate = self
            longPressRecognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            longPressRecognizer.minimumPressDuration = 0.35; longPressRecognizer.delegate = self
            grid.addGestureRecognizer(panRecognizer); grid.addGestureRecognizer(longPressRecognizer)
            // Vertical scrolling waits until the sideways drag has declined.
            grid.panGestureRecognizer.require(toFail: panRecognizer)
            refresh.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
            return grid
        }
        func update(with newParent: PhotoGrid) {
            parent = newParent
            applyInsets()
            applyRefreshControl()
            // Not under a moving finger: the run it picks counts from a place in the list.
            let sectionsChanged = drag == nil && newParent.sections != appliedSections
            if sectionsChanged {
                applySections(newParent.sections); scheduleVisible()
            }
            if newParent.imageVersion != appliedImageVersion {
                appliedImageVersion = newParent.imageVersion; refreshVisibleImages()
            }
            var selectionChanged = false
            // Binding changes round-trip here; skip while a drag owns the selection.
            if drag == nil && newParent.selection != lastSelection {
                lastSelection = newParent.selection; selectionChanged = true
            }
            let selectingChanged = newParent.isSelecting != appliedIsSelecting
            appliedIsSelecting = newParent.isSelecting
            // After every update, refresh the marks and selection of visible cells only.
            refreshVisibleCells(animated: selectionChanged)
            if sectionsChanged || selectingChanged || selectionChanged { refreshVisibleHeaders() }
            if newParent.reveal != appliedReveal {
                appliedReveal = newParent.reveal
                if let id = newParent.reveal { revealPhoto(id) }
            }
        }
        private func applyInsets() {
            let insets = UIEdgeInsets(top: max(0, parent.topInset), left: 0, bottom: max(0, parent.bottomInset), right: 0)
            if grid.contentInset != insets { grid.contentInset = insets }
            grid.verticalScrollIndicatorInsets = insets
        }
        private func applyRefreshControl() {
            let wanted = parent.onRefresh != nil
            if wanted, grid.refreshControl == nil {
                grid.refreshControl = refresh
            } else if !wanted, grid.refreshControl != nil {
                refresh.endRefreshing()
                grid.refreshControl = nil
            }
        }
        private func applySections(_ sections: [PhotoSection]) {
            appliedSections = sections
            var map: [String: CameraPhoto] = [:]
            var flat: [String] = []
            for section in sections {
                for photo in section.photos {
                    map[photo.id] = photo
                    flat.append(photo.id)
                }
            }
            photosByID = map
            order = flat
            indexByID = Dictionary(flat.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { _, new in new })
            var snapshot = NSDiffableDataSourceSnapshot<String, String>()
            for section in sections {
                snapshot.appendSections([section.id])
                snapshot.appendItems(section.photos.map(\.id), toSection: section.id)
            }
            let offset = grid.contentOffset
            dataSource.apply(snapshot, animatingDifferences: false)
            restoreScrollOffset(offset)
            grid.layoutIfNeeded()
            restoreScrollOffset(offset)
        }
        private func restoreScrollOffset(_ offset: CGPoint) {
            let top = grid.adjustedContentInset.top, bottom = grid.adjustedContentInset.bottom
            let maxY = max(-top, grid.contentSize.height - grid.bounds.height + bottom)
            let target = CGPoint(x: offset.x, y: min(max(offset.y, -top), maxY))
            if grid.contentOffset != target { grid.contentOffset = target }
        }
        private func revealPhoto(_ id: String) {
            guard let indexPath = dataSource.indexPath(for: id) else { return }
            grid.layoutIfNeeded()
            guard let frame = grid.layoutAttributesForItem(at: indexPath)?.frame else { return }
            let top = grid.adjustedContentInset.top, bottom = grid.adjustedContentInset.bottom
            let visibleHeight = max(0, grid.bounds.height - top - bottom)
            let visible = CGRect(x: grid.contentOffset.x, y: grid.contentOffset.y + top,
                                 width: grid.bounds.width, height: visibleHeight)
            guard !visible.contains(frame) else { return }
            let minY = -top
            let maxY = max(minY, grid.contentSize.height - grid.bounds.height + bottom)
            let targetY = min(maxY, max(minY, frame.midY - top - visibleHeight / 2))
            grid.setContentOffset(CGPoint(x: grid.contentOffset.x, y: targetY), animated: false)
        }
        private func visibleCells() -> [(id: String, cell: Cell)] {
            grid.indexPathsForVisibleItems.compactMap { indexPath in
                guard let id = dataSource.itemIdentifier(for: indexPath), let cell = grid.cellForItem(at: indexPath) as? Cell else { return nil }
                return (id, cell)
            }
        }
        private func refreshVisibleImages() {
            for (id, cell) in visibleCells() { cell.setImage(parent.image(id)) }
        }
        private func refreshVisibleCells(animated: Bool) {
            for (id, cell) in visibleCells() {
                guard let photo = photosByID[id] else { continue }
                cell.update(mark: parent.mark(photo), selected: lastSelection.contains(id),
                            selecting: isSelectingNow, animated: animated)
            }
        }
        private func refreshVisibleHeaders() {
            let kind = UICollectionView.elementKindSectionHeader
            for indexPath in grid.indexPathsForVisibleSupplementaryElements(ofKind: kind) {
                guard let header = grid.supplementaryView(forElementKind: kind, at: indexPath) as? Header else { continue }
                configure(header, at: indexPath)
            }
        }
        private func configure(_ header: Header, at indexPath: IndexPath) {
            guard indexPath.section < appliedSections.count else { return }
            let section = appliedSections[indexPath.section]
            let selecting = isSelectingNow
            let allSelected = selecting && !section.photos.isEmpty
                && section.photos.allSatisfy { lastSelection.contains($0.id) }
            header.onToggle = { [weak self] in self?.toggleSection(section.id) }
            header.configure(section: section, selecting: selecting, allSelected: allSelected)
        }
        private func toggleSection(_ id: String) {
            guard drag == nil, let section = appliedSections.first(where: { $0.id == id }) else { return }
            let ids = Set(section.photos.map(\.id))
            guard !ids.isEmpty else { return }
            var next = lastSelection
            if ids.isSubset(of: next) { next.subtract(ids) } else { next.formUnion(ids) }
            lastSelection = next; parent.selection = next
            applySelection(animated: true)
        }
        private func applySelection(animated: Bool) {
            refreshVisibleCells(animated: animated)
            refreshVisibleHeaders()
        }

        // MARK: Selection gestures
        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: false)
            guard drag == nil, let id = dataSource.itemIdentifier(for: indexPath), let photo = photosByID[id] else { return }
            guard parent.isSelecting else {
                parent.onOpen(photo); return
            }
            var next = lastSelection
            if next.contains(id) { next.remove(id) } else { next.insert(id) }
            lastSelection = next; parent.selection = next
            applySelection(animated: true)
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard grid.indexPathForItem(at: gestureRecognizer.location(in: grid)) != nil else { return false }
            if gestureRecognizer === panRecognizer {
                // By now the hold has usually failed, because the finger moved. Only a hold that's still going counts.
                guard parent.isSelecting,
                      longPressRecognizer.state != .began, longPressRecognizer.state != .changed,
                      let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
                let velocity = pan.velocity(in: grid)
                return abs(velocity.x) > 1.2 * abs(velocity.y)
            }
            return gestureRecognizer === longPressRecognizer ? drag == nil && !parent.isSelecting : true
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        @objc private func handlePan(_ gestureRecognizer: UIPanGestureRecognizer) {
            guard !dragFromHold else { return }
            let point = gestureRecognizer.location(in: grid)
            let state = gestureRecognizer.state
            if state == .began {
                // Start where the finger went down, not where the drag was recognised.
                let moved = gestureRecognizer.translation(in: grid)
                beginDrag(at: CGPoint(x: point.x - moved.x, y: point.y - moved.y))
                updateDrag(at: point)
            }
            else if state == .changed, drag != nil { updateDrag(at: point) }
            else if state == .ended || state == .cancelled || state == .failed {
                if drag != nil { endDrag() }
            }
        }
        private func beginDrag(at point: CGPoint) {
            guard !order.isEmpty, let indexPath = grid.indexPathForItem(at: point),
                  let id = dataSource.itemIdentifier(for: indexPath), let index = indexByID[id] else { return }
            drag = DragState(range: RangeSelection(start: index, order: order, selected: lastSelection),
                             lastIndex: index, lastSelection: lastSelection)
            selectionFeedback.prepare()
            startDisplayLink()
            grid.isScrollEnabled = false
            updateDrag(at: point)
        }
        private func beginHoldDrag(from index: Int, at point: CGPoint) {
            drag = DragState(range: RangeSelection(start: index, order: order, selected: []),
                             lastIndex: index, lastSelection: [])
            selectionFeedback.prepare()
            startDisplayLink()
            grid.isScrollEnabled = false
            updateDrag(at: point)
        }
        private func updateDrag(at point: CGPoint) {
            guard var state = drag else { return }
            guard !order.isEmpty else { return }
            if let indexPath = grid.indexPathForItem(at: point),
               let id = dataSource.itemIdentifier(for: indexPath), let index = indexByID[id] {
                state.lastIndex = index
            }
            state.lastIndex = min(max(state.lastIndex, 0), order.count - 1) // list may shrink mid-drag
            let next = state.range.selection(to: state.lastIndex, order: order)
            if next != state.lastSelection {
                selectionFeedback.selectionChanged(); state.lastSelection = next
            }
            drag = state
            if next != lastSelection {
                lastSelection = next; parent.selection = next; applySelection(animated: true)
            }
        }
        private func endDrag() {
            drag = nil; dragFromHold = false
            grid.isScrollEnabled = true
            stopDisplayLink()
            update(with: parent)
        }
        @objc private func handleLongPress(_ gestureRecognizer: UILongPressGestureRecognizer) {
            if dragFromHold {
                switch gestureRecognizer.state {
                case .changed: updateDrag(at: gestureRecognizer.location(in: grid))
                case .ended, .cancelled, .failed: endDrag()
                default: break
                }
                return
            }
            let point = gestureRecognizer.location(in: grid)
            guard gestureRecognizer.state == .began, !parent.isSelecting,
                  let indexPath = grid.indexPathForItem(at: point),
                  let id = dataSource.itemIdentifier(for: indexPath), let photo = photosByID[id],
                  let index = indexByID[id] else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            parent.onStartSelecting(photo)
            dragFromHold = true
            beginHoldDrag(from: index, at: point)
        }

        // MARK: Edge autoscroll
        private func startDisplayLink() {
            stopDisplayLink()
            displayLink = CADisplayLink(target: self, selector: #selector(displayLinkTick(_:)))
            displayLink?.add(to: .main, forMode: .common)
        }
        func stopDisplayLink() { displayLink?.invalidate(); displayLink = nil }
        @objc private func displayLinkTick(_ link: CADisplayLink) {
            guard drag != nil else { stopDisplayLink(); return }
            let height = grid.bounds.height
            let bottomZone = height - max(0, parent.bottomInset) - 60
            // Locations in a scroll view move with its content; the edges don't.
            let recognizer: UIGestureRecognizer = dragFromHold ? longPressRecognizer : panRecognizer
            let fingerY = recognizer.location(in: grid).y - grid.contentOffset.y
            let delta: CGFloat = fingerY < 60 ? -4 : (fingerY > bottomZone ? 4 : 0)
            guard delta != 0 else { return }
            let minY = -grid.adjustedContentInset.top
            let maxY = max(minY, grid.contentSize.height - height + grid.adjustedContentInset.bottom)
            let target = min(maxY, max(minY, grid.contentOffset.y + delta))
            guard target != grid.contentOffset.y else { return }
            grid.contentOffset = CGPoint(x: grid.contentOffset.x, y: target)
            grid.layoutIfNeeded()
            updateDrag(at: recognizer.location(in: grid))
        }

        // MARK: Refresh and visibility
        @objc private func handleRefresh() {
            guard let onRefresh = parent.onRefresh else { grid.refreshControl?.endRefreshing(); return }
            Task { @MainActor [weak self] in
                await onRefresh()
                self?.grid.refreshControl?.endRefreshing()
            }
        }
        func scrollViewDidScroll(_ scrollView: UIScrollView) { scheduleVisible() }
        private func scheduleVisible() {
            guard !visibleScheduled else { return }
            visibleScheduled = true
            // Always async: never call back into SwiftUI during updateUIView or layout.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.visibleScheduled = false
                let ids = self.currentVisibleIDs()
                guard ids != self.lastVisibleIDs else { return }
                self.lastVisibleIDs = ids
                self.parent.onVisible(ids.compactMap { self.photosByID[$0] })
            }
        }
        private func currentVisibleIDs() -> [String] {
            grid.indexPathsForVisibleItems.sorted { $0.section != $1.section ? $0.section < $1.section : $0.item < $1.item }
                .compactMap { dataSource.itemIdentifier(for: $0) }
        }
    }

    // MARK: Views
    private final class GridView: UICollectionView {
        var onLayout: (() -> Void)?
        override func layoutSubviews() { super.layoutSubviews(); onLayout?() }
    }

    private final class Cell: UICollectionViewCell {
        static let reuseID = "PhotoGridCell"
        private let imageView = UIImageView(), badge = UIView(), checkView = UIImageView()
        private let transferred = UIView(), transferredIcon = UIImageView()
        private let favourite = UIImageView()
        private var photo: CameraPhoto?
        private var mark = GridMark()
        private var selectedState = false, isSelecting = false, visualSelected = false
        override init(frame: CGRect) {
            super.init(frame: frame)
            isAccessibilityElement = true
            contentView.clipsToBounds = true; contentView.backgroundColor = .themeFill
            imageView.contentMode = .scaleAspectFill; imageView.clipsToBounds = true
            contentView.addSubview(imageView)
            badge.isUserInteractionEnabled = false; badge.backgroundColor = .clear
            badge.layer.cornerRadius = 12; badge.layer.borderWidth = 2; badge.layer.borderColor = UIColor.white.cgColor
            badge.layer.shadowColor = UIColor.black.cgColor; badge.layer.shadowOpacity = 0.45
            badge.layer.shadowRadius = 1.5; badge.layer.shadowOffset = .zero
            badge.layer.shadowPath = UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 24, height: 24)).cgPath
            contentView.addSubview(badge)
            checkView.image = UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
            checkView.tintColor = .white; checkView.contentMode = .center
            badge.addSubview(checkView)
            transferred.isUserInteractionEnabled = false; transferred.backgroundColor = UIColor.black.withAlphaComponent(0.62)
            transferred.layer.cornerRadius = 12
            contentView.addSubview(transferred)
            transferredIcon.image = UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold))
            transferredIcon.tintColor = .white; transferredIcon.contentMode = .center
            transferred.addSubview(transferredIcon)
            favourite.isUserInteractionEnabled = false
            favourite.image = UIImage(systemName: "heart.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17))
            favourite.tintColor = .white; favourite.contentMode = .center
            favourite.layer.shadowColor = UIColor.black.cgColor; favourite.layer.shadowOpacity = 0.6
            favourite.layer.shadowRadius = 2; favourite.layer.shadowOffset = .zero
            contentView.addSubview(favourite)
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layoutSubviews() {
            super.layoutSubviews()
            // Not `frame`: that's undefined while a selected picture is scaled down.
            imageView.bounds = contentView.bounds
            imageView.center = CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
            let markFrame = CGRect(x: contentView.bounds.width - 31, y: contentView.bounds.height - 31, width: 24, height: 24)
            badge.frame = markFrame; checkView.frame = badge.bounds
            transferred.frame = markFrame; transferredIcon.frame = transferred.bounds
            favourite.frame = CGRect(x: 7, y: contentView.bounds.height - 31, width: 24, height: 24)
        }
        override func prepareForReuse() {
            super.prepareForReuse()
            imageView.image = nil; imageView.transform = .identity; imageView.layer.cornerRadius = 0; imageView.alpha = 1
            contentView.backgroundColor = .themeFill
            photo = nil; mark = GridMark(); selectedState = false; isSelecting = false; visualSelected = false
            badge.isHidden = true; transferred.isHidden = true; favourite.isHidden = true
        }
        func configure(photo: CameraPhoto, image: UIImage?, mark: GridMark, selected: Bool, selecting: Bool) {
            self.photo = photo; self.mark = mark; self.selectedState = selected; self.isSelecting = selecting
            imageView.image = image
            applyVisual(animated: false)
        }
        func setImage(_ image: UIImage?) { imageView.image = image }
        func update(mark: GridMark, selected: Bool, selecting: Bool, animated: Bool) {
            guard mark != self.mark || selected != self.selectedState || selecting != self.isSelecting else { return }
            self.mark = mark; self.selectedState = selected; self.isSelecting = selecting
            applyVisual(animated: animated)
        }
        private func applyVisual(animated: Bool) {
            let on = isSelecting && selectedState
            let changes = {
                self.contentView.backgroundColor = on ? .themeSelected : .themeFill
                self.imageView.transform = on ? CGAffineTransform(scaleX: 0.86, y: 0.86) : .identity
                self.imageView.layer.cornerRadius = on ? 8 : 0
                self.imageView.alpha = self.mark.skipped ? 0.3 : 1
                self.badge.backgroundColor = on ? .themeAccent : .clear
            }
            let changed = on != visualSelected
            visualSelected = on
            if animated && changed && !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
            } else {
                changes()
            }
            badge.isHidden = !isSelecting
            checkView.isHidden = !on
            transferred.isHidden = isSelecting || !mark.transferred || !mark.showsTick
            favourite.isHidden = !mark.favourite
            updateAccessibility()
        }
        private func updateAccessibility() {
            guard let photo else { return }
            accessibilityIdentifier = "photo-\(photo.id)"
            var label = "Photo \(photo.name)"
            if mark.transferred { label += ", transferred" }
            else if mark.skipped { label += ", skipped" }
            else { label += ", not transferred" }
            if mark.favourite { label += ", favourite" }
            accessibilityLabel = label
            var traits: UIAccessibilityTraits = [.button, .image]
            if isSelecting && selectedState { traits.insert(.selected) }
            accessibilityTraits = traits
        }
    }

    private final class Header: UICollectionReusableView {
        static let reuseID = "PhotoGridHeader"
        private let titleLabel = UILabel(), countLabel = UILabel(), button = UIButton(type: .custom)
        var onToggle: (() -> Void)?
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .themeBg
            titleLabel.font = .systemFont(ofSize: 17, weight: .semibold); titleLabel.textColor = .themeInk
            titleLabel.isAccessibilityElement = true; titleLabel.accessibilityTraits = .header
            addSubview(titleLabel)
            countLabel.font = .systemFont(ofSize: 14, weight: .regular); countLabel.textColor = .themeSoft
            countLabel.textAlignment = .right; countLabel.isAccessibilityElement = false
            addSubview(countLabel)
            button.setTitleColor(.themeLink, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 14, weight: .regular)
            button.contentHorizontalAlignment = .right
            button.addTarget(self, action: #selector(toggle), for: .touchUpInside)
            addSubview(button)
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        @objc private func toggle() { onToggle?() }
        override func layoutSubviews() {
            super.layoutSubviews()
            let titleSize = titleLabel.sizeThatFits(CGSize(width: 10_000, height: 10_000))
            let countSize = countLabel.sizeThatFits(CGSize(width: 10_000, height: 10_000))
            let buttonTitle = button.titleLabel?.sizeThatFits(CGSize(width: 10_000, height: 10_000)).width ?? 0
            let buttonWidth = max(44, buttonTitle)
            let selecting = !button.isHidden
            let rightWidth = selecting ? buttonWidth : countSize.width
            let rightX = bounds.width - 16 - rightWidth
            let titleHeight = min(titleSize.height, bounds.height)
            titleLabel.frame = CGRect(x: 16, y: (bounds.height - titleHeight) / 2,
                                      width: max(0, min(titleSize.width, rightX - 8 - 16)), height: titleHeight)
            countLabel.frame = CGRect(x: rightX, y: (bounds.height - countSize.height) / 2,
                                      width: countSize.width, height: countSize.height)
            button.frame = CGRect(x: rightX, y: (bounds.height - 44) / 2, width: buttonWidth, height: 44)
        }
        func configure(section: PhotoSection, selecting: Bool, allSelected: Bool) {
            let count = section.photos.count
            let title = section.title()
            let photos = "\(count) \(count == 1 ? "photo" : "photos")"
            titleLabel.text = title
            titleLabel.accessibilityLabel = "\(title), \(photos)"
            countLabel.text = "\(count)"
            countLabel.isHidden = selecting
            button.isHidden = !selecting
            button.setTitle(allSelected ? "Clear" : "Select", for: .normal)
            button.accessibilityIdentifier = "day-\(section.id)"
            setNeedsLayout()
        }
    }
}
