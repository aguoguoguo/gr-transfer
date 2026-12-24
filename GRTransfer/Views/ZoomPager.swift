import SwiftUI
import UIKit

/// Swipeable full-screen photo viewer. Each page is a zoomable image; the background is clear so
/// the screen decides what's behind it.
struct ZoomPager: UIViewControllerRepresentable {
    let photos: [CameraPhoto]
    let current: CameraPhoto
    let image: (String) -> UIImage?
    let version: Int
    let placeholder: (String) -> String?
    let onTap: () -> Void
    let onChange: (CameraPhoto) -> Void
    let bare: Bool

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let pager = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal,
                                         options: [.interPageSpacing: 20])
        pager.view.backgroundColor = .clear
        pager.view.isOpaque = false
        pager.dataSource = context.coordinator
        pager.delegate = context.coordinator
        context.coordinator.attach(pager)
        return pager
    }

    func updateUIViewController(_ pager: UIPageViewController, context: Context) {
        context.coordinator.update(with: self, pager: pager)
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        private var parent: ZoomPager
        private weak var pager: UIPageViewController?
        private var appliedPhotos: [CameraPhoto] = []
        private var indices: [String: Int] = [:]
        private var pages: [String: ZoomPage] = [:]
        private var currentID = ""
        private var appliedVersion = -1
        private var controlsAction: UIAccessibilityCustomAction?

        init(parent: ZoomPager) {
            self.parent = parent
            super.init()
            controlsAction = UIAccessibilityCustomAction(name: "Show controls") { [weak self] _ in
                guard let self else { return false }
                self.parent.onTap()
                return true
            }
        }

        // MARK: Updating

        func attach(_ pager: UIPageViewController) {
            self.pager = pager
            appliedPhotos = parent.photos
            rebuildIndices()
            appliedVersion = parent.version
            for case let scroll as UIScrollView in pager.view.subviews {
                scroll.backgroundColor = .clear
                scroll.isOpaque = false
            }
            guard let photo = indices[parent.current.id].map({ appliedPhotos[$0] }) ?? appliedPhotos.first else { return }
            currentID = photo.id
            let page = pageController(for: photo)
            pager.setViewControllers([page], direction: .forward, animated: false)
            refresh(page)
            updatePageState()
            prune()
            setPagingEnabled(!page.isZoomed)
        }

        func update(with newParent: ZoomPager, pager: UIPageViewController) {
            parent = newParent
            guard !newParent.photos.isEmpty else { return }
            if newParent.photos != appliedPhotos {
                appliedPhotos = newParent.photos
                rebuildIndices()
                prune()
                // Makes it ask for the neighbours again: a skipped photo may have left the list.
                pager.dataSource = nil
                pager.dataSource = self
            }
            if newParent.version != appliedVersion {
                appliedVersion = newParent.version
                for page in pages.values {
                    if let picture = parent.image(page.photo.id) { page.setImage(picture) }
                }
            }
            if newParent.current.id != currentID, indices[newParent.current.id] != nil {
                let photo = newParent.current
                currentID = photo.id
                let page = pageController(for: photo)
                pager.setViewControllers([page], direction: .forward, animated: false)
                refresh(page)
                prune()
                setPagingEnabled(!page.isZoomed)
            }
            updatePageState()
        }

        private func rebuildIndices() {
            var map: [String: Int] = [:]
            map.reserveCapacity(appliedPhotos.count)
            for (index, photo) in appliedPhotos.enumerated() { map[photo.id] = index }
            indices = map
        }

        private func updatePageState() {
            for page in pages.values {
                page.setPlaceholder(placeholderText(for: page.photo.id))
                page.setBare(parent.bare, controlsAction: controlsAction)
            }
        }

        private func refresh(_ page: ZoomPage) {
            if let picture = parent.image(page.photo.id) { page.setImage(picture) }
            page.setPlaceholder(placeholderText(for: page.photo.id))
            page.setBare(parent.bare, controlsAction: controlsAction)
        }

        private func placeholderText(for id: String) -> String? {
            guard parent.image(id) == nil else { return nil }
            return parent.placeholder(id)
        }

        private func pageController(for photo: CameraPhoto) -> ZoomPage {
            if let page = pages[photo.id] { return page }
            let page = ZoomPage(photo: photo, image: parent.image(photo.id))
            _ = page.view
            page.onTap = { [weak self] in self?.parent.onTap() }
            page.onZoomChange = { [weak self, weak page] zoomed in
                guard let self, let page, page.photo.id == self.currentID else { return }
                self.setPagingEnabled(!zoomed)
            }
            page.setPlaceholder(placeholderText(for: photo.id))
            page.setBare(parent.bare, controlsAction: controlsAction)
            pages[photo.id] = page
            return page
        }

        /// Keeps only the open photo and a neighbour either side.
        private func prune() {
            let keep: Set<String>
            if let index = indices[currentID] {
                var ids: Set<String> = []
                for offset in -2...2 {
                    let at = index + offset
                    if appliedPhotos.indices.contains(at) { ids.insert(appliedPhotos[at].id) }
                }
                keep = ids
            } else {
                keep = [currentID]
            }
            pages = pages.filter { keep.contains($0.key) }
        }

        private func setPagingEnabled(_ enabled: Bool) {
            guard let pager, let scroll = pager.view.subviews.compactMap({ $0 as? UIScrollView }).first else { return }
            if scroll.isScrollEnabled != enabled { scroll.isScrollEnabled = enabled }
        }

        // MARK: Paging

        func pageViewController(_ pageViewController: UIPageViewController,
                                viewControllerBefore viewController: UIViewController) -> UIViewController? {
            neighbour(of: viewController, offset: -1)
        }

        func pageViewController(_ pageViewController: UIPageViewController,
                                viewControllerAfter viewController: UIViewController) -> UIViewController? {
            neighbour(of: viewController, offset: 1)
        }

        private func neighbour(of viewController: UIViewController, offset: Int) -> UIViewController? {
            guard let page = viewController as? ZoomPage, let index = indices[page.photo.id] else { return nil }
            let next = index + offset
            guard appliedPhotos.indices.contains(next) else { return nil }
            return pageController(for: appliedPhotos[next])
        }

        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            guard completed, let page = pageViewController.viewControllers?.first as? ZoomPage,
                  indices[page.photo.id] != nil else { return }
            currentID = page.photo.id
            prune()
            setPagingEnabled(!page.isZoomed)
            if parent.current.id != page.photo.id { parent.onChange(page.photo) }
        }
    }
}

/// One zoomable photo in the pager.
@MainActor
final class ZoomPage: UIViewController, UIScrollViewDelegate {
    let photo: CameraPhoto
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let placeholderLabel = UILabel()
    private var lastLayoutSize: CGSize = .zero
    private var lastZoomed = false
    var onTap: (() -> Void)?
    var onZoomChange: ((Bool) -> Void)?

    var isZoomed: Bool { scrollView.zoomScale > 1.01 }

    init(photo: CameraPhoto, image: UIImage?) {
        self.photo = photo
        super.init(nibName: nil, bundle: nil)
        imageView.image = image
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isOpaque = false

        scrollView.backgroundColor = .clear
        scrollView.isOpaque = false
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 5
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(scrollView)

        imageView.backgroundColor = .clear
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityIdentifier = "openPhoto"
        imageView.accessibilityLabel = "Photo \(photo.name)"
        imageView.accessibilityTraits = .image
        scrollView.addSubview(imageView)

        spinner.hidesWhenStopped = true
        spinner.color = .secondaryLabel
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)

        placeholderLabel.numberOfLines = 0
        placeholderLabel.textAlignment = .center
        placeholderLabel.font = .systemFont(ofSize: 15)
        placeholderLabel.textColor = .secondaryLabel
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.isHidden = true
        view.addSubview(placeholderLabel)

        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            placeholderLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            placeholderLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            placeholderLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        if imageView.image != nil { layoutImage(resetZoom: false) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scrollView.frame = view.bounds
        if lastLayoutSize != view.bounds.size {
            lastLayoutSize = view.bounds.size
            layoutImage(resetZoom: false)
        }
    }

    // MARK: Content

    func setImage(_ new: UIImage) {
        let old = imageView.image
        if old === new { return }
        var sameShape = false
        if let old, old.size.height > 0, new.size.height > 0 {
            let a = old.size.width / old.size.height
            let b = new.size.width / new.size.height
            // The smallest copy lost a line or two with its black bars.
            sameShape = abs(a - b) < 0.06
        }
        imageView.image = new
        spinner.stopAnimating()
        placeholderLabel.isHidden = true
        // A sharper copy of the same picture: keep its frame and zoom.
        if sameShape { return }
        layoutImage(resetZoom: old != nil)
    }

    func setPlaceholder(_ text: String?) {
        if imageView.image != nil {
            spinner.stopAnimating()
            placeholderLabel.isHidden = true
            return
        }
        if let text {
            spinner.stopAnimating()
            placeholderLabel.text = text
            placeholderLabel.isHidden = false
        } else {
            placeholderLabel.isHidden = true
            spinner.startAnimating()
        }
    }

    func setBare(_ bare: Bool, controlsAction: UIAccessibilityCustomAction?) {
        spinner.color = bare ? .white : .secondaryLabel
        placeholderLabel.textColor = bare ? UIColor.white.withAlphaComponent(0.75) : .secondaryLabel
        imageView.accessibilityCustomActions = bare ? controlsAction.map { [$0] } : nil
    }

    private func layoutImage(resetZoom: Bool) {
        let bounds = scrollView.bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return }
        guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else {
            scrollView.zoomScale = 1
            imageView.transform = .identity
            imageView.frame = CGRect(origin: .zero, size: bounds)
            scrollView.contentSize = bounds
            notifyZoom()
            return
        }
        let ratio = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let fit = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
        let zoom = resetZoom ? 1 : scrollView.zoomScale
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 5
        if scrollView.zoomScale != 1 { scrollView.zoomScale = 1 }
        imageView.transform = .identity
        imageView.frame = CGRect(origin: .zero, size: fit)
        scrollView.contentSize = fit
        if zoom > 1.001 { scrollView.zoomScale = min(max(zoom, 1), 5) }
        centerImage()
        notifyZoom()
    }

    private func centerImage() {
        let bounds = scrollView.bounds.size
        let content = scrollView.contentSize
        guard bounds.width > 0, bounds.height > 0 else { return }
        imageView.center = CGPoint(x: max(bounds.width, content.width) / 2,
                                   y: max(bounds.height, content.height) / 2)
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImage()
        notifyZoom()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    private func notifyZoom() {
        let zoomed = isZoomed
        guard zoomed != lastZoomed else { return }
        lastZoomed = zoomed
        onZoomChange?(zoomed)
    }

    // MARK: Gestures

    @objc private func handleSingleTap() { onTap?() }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard imageView.image != nil else { return }
        if scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1, animated: true)
            return
        }
        let target: CGFloat = 2.5
        let point = recognizer.location(in: imageView)
        let size = scrollView.bounds.size
        let width = size.width / target
        let height = size.height / target
        let maxX = max(0, imageView.bounds.width - width)
        let maxY = max(0, imageView.bounds.height - height)
        let x = min(max(0, point.x - width / 2), maxX)
        let y = min(max(0, point.y - height / 2), maxY)
        scrollView.zoom(to: CGRect(x: x, y: y, width: width, height: height), animated: true)
    }
}
