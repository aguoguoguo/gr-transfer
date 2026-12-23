import SwiftUI
import UIKit
import QuartzCore

/// The Pick screen's photo grid: tap, drag to select a run, hold to open.
struct PhotoGrid: UIViewRepresentable {
    let newPhotos: [CameraPhoto]
    let oldPhotos: [CameraPhoto]
    @Binding var selection: Set<String>
    let imageVersion: Int
    let bottomInset: CGFloat
    let image: (String) -> UIImage?
    let onVisible: ([CameraPhoto]) -> Void
    let onHold: (CameraPhoto) -> Void
    let onRefresh: () async -> Void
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
        private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
        private var photosByID: [String: CameraPhoto] = [:]
        private var appliedNewIDs: [String] = [], appliedOldIDs: [String] = []
        private var appliedImageVersion: Int
        private var lastSelection: Set<String>
        private var lastVisibleIDs: [String]?
        private var visibleScheduled = false
        private var drag: DragState?
        private var displayLink: CADisplayLink?
        private var panRecognizer: UIPanGestureRecognizer!, longPressRecognizer: UILongPressGestureRecognizer!
        private let selectionFeedback = UISelectionFeedbackGenerator()
        init(parent: PhotoGrid) {
            self.parent = parent
            self.grid = GridView(frame: .zero, collectionViewLayout: Self.makeLayout())
            self.appliedImageVersion = parent.imageVersion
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
                if sectionIndex == 1 {
                    let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(53))
                    section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: size, elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)]
                }
                return section
            }
        }
        func makeView() -> UICollectionView {
            grid.backgroundColor = .white; grid.accessibilityIdentifier = "photoGrid"
            grid.contentInsetAdjustmentBehavior = .never; grid.alwaysBounceVertical = true
            grid.register(Cell.self, forCellWithReuseIdentifier: Cell.reuseID)
            grid.register(Header.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: Header.reuseID)
            grid.delegate = self
            applyInsets()
            let dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: grid) { [weak self] view, indexPath, id in
                let cell = view.dequeueReusableCell(withReuseIdentifier: Cell.reuseID, for: indexPath) as! Cell
                guard let self, let photo = self.photosByID[id] else { return cell }
                cell.configure(photo: photo, selected: self.lastSelection.contains(id), isOld: indexPath.section == 1, image: self.parent.image(id))
                return cell
            }
            dataSource.supplementaryViewProvider = { [weak self] view, kind, indexPath -> UICollectionReusableView? in
                let header = view.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: Header.reuseID, for: indexPath) as! Header
                if let self { header.configure(count: self.parent.oldPhotos.count) }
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
            let refresh = UIRefreshControl()
            refresh.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
            grid.refreshControl = refresh
            return grid
        }
        func update(with newParent: PhotoGrid) {
            parent = newParent
            applyInsets()
            let newIDs = newParent.newPhotos.map(\.id), oldIDs = newParent.oldPhotos.map(\.id)
            if newIDs != appliedNewIDs || oldIDs != appliedOldIDs {
                applyPhotos(newIDs: newIDs, oldIDs: oldIDs); scheduleVisible()
            }
            if newParent.imageVersion != appliedImageVersion {
                appliedImageVersion = newParent.imageVersion; refreshVisibleImages()
            }
            // Binding changes round-trip here; skip while a drag owns the selection.
            if drag == nil && newParent.selection != lastSelection {
                lastSelection = newParent.selection; applySelection(animated: true)
            }
        }
        private func applyInsets() {
            let bottom = max(0, parent.bottomInset)
            let insets = UIEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
            if grid.contentInset != insets { grid.contentInset = insets }
            grid.verticalScrollIndicatorInsets = insets
        }
        private func applyPhotos(newIDs: [String], oldIDs: [String]) {
            appliedNewIDs = newIDs; appliedOldIDs = oldIDs
            var map: [String: CameraPhoto] = [:]
            for photo in parent.newPhotos + parent.oldPhotos { map[photo.id] = photo }
            photosByID = map
            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections(oldIDs.isEmpty ? [0] : [0, 1])
            snapshot.appendItems(newIDs, toSection: 0)
            if !oldIDs.isEmpty { snapshot.appendItems(oldIDs, toSection: 1) }
            // A photo that changed section keeps its cell, so its mark has to be redrawn.
            let known = Set(dataSource.snapshot().itemIdentifiers)
            snapshot.reconfigureItems((newIDs + oldIDs).filter(known.contains))
            dataSource.apply(snapshot, animatingDifferences: false)
            for case let header as Header in grid.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionHeader) {
                header.configure(count: oldIDs.count)
            }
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
        private func applySelection(animated: Bool) {
            for (id, cell) in visibleCells() { cell.setSelected(lastSelection.contains(id), animated: animated) }
        }

        // MARK: Selection gestures
        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: false)
            guard drag == nil, let id = dataSource.itemIdentifier(for: indexPath) else { return }
            var next = lastSelection
            if next.contains(id) { next.remove(id) } else { next.insert(id) }
            lastSelection = next; parent.selection = next
            applySelection(animated: true)
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard grid.indexPathForItem(at: gestureRecognizer.location(in: grid)) != nil else { return false }
            if gestureRecognizer === panRecognizer {
                // By now the hold has usually failed, because the finger moved. Only a hold that opened a photo counts.
                guard longPressRecognizer.state != .began, longPressRecognizer.state != .changed,
                      let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
                let velocity = pan.velocity(in: grid)
                return abs(velocity.x) > 1.2 * abs(velocity.y)
            }
            return gestureRecognizer === longPressRecognizer ? drag == nil : true
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        @objc private func handlePan(_ gestureRecognizer: UIPanGestureRecognizer) {
            let point = gestureRecognizer.location(in: grid)
            let state = gestureRecognizer.state
            if state == .began {
                // Start where the finger went down, not where the drag was recognised.
                let moved = gestureRecognizer.translation(in: grid)
                beginDrag(at: CGPoint(x: point.x - moved.x, y: point.y - moved.y))
                updateDrag(at: point)
            }
            else if state == .changed, drag != nil { updateDrag(at: point) }
            else if state == .ended || state == .cancelled || state == .failed { endDrag() }
        }
        private func beginDrag(at point: CGPoint) {
            let order = appliedNewIDs + appliedOldIDs
            guard !order.isEmpty, let indexPath = grid.indexPathForItem(at: point),
                  let index = globalIndex(for: indexPath), index < order.count else { return }
            drag = DragState(range: RangeSelection(start: index, order: order, selected: lastSelection), lastIndex: index, lastSelection: lastSelection)
            selectionFeedback.prepare()
            startDisplayLink()
            updateDrag(at: point)
        }
        private func updateDrag(at point: CGPoint) {
            guard var state = drag else { return }
            let order = appliedNewIDs + appliedOldIDs
            guard !order.isEmpty else { return }
            if let indexPath = grid.indexPathForItem(at: point), let index = globalIndex(for: indexPath), index < order.count { state.lastIndex = index }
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
        private func endDrag() { drag = nil; stopDisplayLink() }
        private func globalIndex(for indexPath: IndexPath) -> Int? {
            if indexPath.section == 0 { return indexPath.item < appliedNewIDs.count ? indexPath.item : nil }
            return indexPath.section == 1 && indexPath.item < appliedOldIDs.count ? appliedNewIDs.count + indexPath.item : nil
        }
        @objc private func handleLongPress(_ gestureRecognizer: UILongPressGestureRecognizer) {
            guard gestureRecognizer.state == .began,
                  let indexPath = grid.indexPathForItem(at: gestureRecognizer.location(in: grid)),
                  let id = dataSource.itemIdentifier(for: indexPath), let photo = photosByID[id] else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            parent.onHold(photo)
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
            let fingerY = panRecognizer.location(in: grid).y - grid.contentOffset.y
            let delta: CGFloat = fingerY < 60 ? -4 : (fingerY > bottomZone ? 4 : 0)
            guard delta != 0 else { return }
            let minY = -grid.adjustedContentInset.top
            let maxY = max(minY, grid.contentSize.height - height + grid.adjustedContentInset.bottom)
            let target = min(maxY, max(minY, grid.contentOffset.y + delta))
            guard target != grid.contentOffset.y else { return }
            grid.contentOffset = CGPoint(x: grid.contentOffset.x, y: target)
            grid.layoutIfNeeded()
            updateDrag(at: panRecognizer.location(in: grid))
        }

        // MARK: Refresh and visibility
        @objc private func handleRefresh() {
            let onRefresh = parent.onRefresh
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
        private var photo: CameraPhoto?
        private var isOld = false, selectedState = false
        override init(frame: CGRect) {
            super.init(frame: frame)
            isAccessibilityElement = true
            contentView.clipsToBounds = true; contentView.backgroundColor = .gridPlaceholder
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
            transferred.isUserInteractionEnabled = false; transferred.backgroundColor = UIColor.black.withAlphaComponent(0.6)
            transferred.layer.cornerRadius = 12
            contentView.addSubview(transferred)
            transferredIcon.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
            transferredIcon.tintColor = .white; transferredIcon.contentMode = .center
            transferred.addSubview(transferredIcon)
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layoutSubviews() {
            super.layoutSubviews()
            // Not `frame`: that's undefined while a selected picture is scaled down.
            imageView.bounds = contentView.bounds
            imageView.center = CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
            let mark = CGRect(x: contentView.bounds.width - 31, y: contentView.bounds.height - 31, width: 24, height: 24)
            badge.frame = mark; checkView.frame = badge.bounds
            transferred.frame = mark; transferredIcon.frame = transferred.bounds
        }
        override func prepareForReuse() {
            super.prepareForReuse()
            imageView.image = nil; imageView.transform = .identity; imageView.layer.cornerRadius = 0
            selectedState = false
        }
        func configure(photo: CameraPhoto, selected: Bool, isOld: Bool, image: UIImage?) {
            self.photo = photo; self.isOld = isOld
            imageView.image = image; selectedState = selected
            applySelectionVisual(animated: false); applyBadges(); updateAccessibility()
        }
        func setImage(_ image: UIImage?) { imageView.image = image }
        func setSelected(_ selected: Bool, animated: Bool) {
            let changed = selected != selectedState
            selectedState = selected
            applySelectionVisual(animated: animated && changed && !UIAccessibility.isReduceMotionEnabled)
            applyBadges(); updateAccessibility()
        }
        private func applySelectionVisual(animated: Bool) {
            let changes = {
                self.contentView.backgroundColor = self.selectedState ? .gridSelected : .gridPlaceholder
                self.imageView.transform = self.selectedState ? CGAffineTransform(scaleX: 0.86, y: 0.86) : .identity
                self.imageView.layer.cornerRadius = self.selectedState ? 8 : 0
                self.badge.backgroundColor = self.selectedState ? .gridAccent : .clear
            }
            if !animated { changes(); return }
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
        }
        private func applyBadges() {
            let oldUnselected = isOld && !selectedState
            badge.isHidden = oldUnselected; checkView.isHidden = !selectedState; transferred.isHidden = !oldUnselected
        }
        private func updateAccessibility() {
            guard let photo else { return }
            accessibilityIdentifier = "photo-\(photo.id)"
            accessibilityLabel = "Photo \(photo.name)" + (isOld ? ", already transferred" : "")
            var traits: UIAccessibilityTraits = [.button, .image]
            if selectedState { traits.insert(.selected) }
            accessibilityTraits = traits
        }
    }

    private final class Header: UICollectionReusableView {
        static let reuseID = "PhotoGridHeader"
        private let titleLabel = UILabel(), countLabel = UILabel()
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .white; isAccessibilityElement = true; accessibilityTraits = .header
            titleLabel.text = "Already transferred"
            titleLabel.font = .systemFont(ofSize: 19, weight: .semibold); titleLabel.textColor = .black
            addSubview(titleLabel)
            countLabel.font = .systemFont(ofSize: 14, weight: .regular); countLabel.textColor = .gridSoft
            addSubview(countLabel)
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layoutSubviews() {
            super.layoutSubviews()
            let titleSize = titleLabel.sizeThatFits(CGSize(width: 10_000, height: 10_000))
            let countSize = countLabel.sizeThatFits(CGSize(width: 10_000, height: 10_000))
            let countX = bounds.width - 16 - countSize.width
            let baseline = 22 + titleLabel.font.ascender
            titleLabel.frame = CGRect(x: 16, y: 22, width: max(0, min(titleSize.width, countX - 8 - 16)), height: titleSize.height)
            countLabel.frame = CGRect(x: countX, y: baseline - countLabel.font.ascender, width: countSize.width, height: countSize.height)
        }
        func configure(count: Int) {
            let photos = "\(count) \(count == 1 ? "photo" : "photos")"
            countLabel.text = photos
            accessibilityLabel = "Already transferred, \(photos)"
            setNeedsLayout()
        }
    }
}

private extension UIColor {
    static let gridPlaceholder = UIColor(red: 233 / 255, green: 233 / 255, blue: 238 / 255, alpha: 1)
    static let gridSelected = UIColor(red: 217 / 255, green: 234 / 255, blue: 255 / 255, alpha: 1)
    static let gridAccent = UIColor(red: 0, green: 122 / 255, blue: 255 / 255, alpha: 1)
    static let gridSoft = UIColor(red: 106 / 255, green: 106 / 255, blue: 112 / 255, alpha: 1)
}
