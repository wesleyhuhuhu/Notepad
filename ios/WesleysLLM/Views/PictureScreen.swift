import SwiftUI

// A picture from a reply on the whole screen: pinch or double-tap to zoom, swipe down to close, save and share.
final class PictureScreen: UIViewController, UIScrollViewDelegate {
    typealias Load = () async throws -> (UIImage, PCFile)
    private var image: UIImage?, file: Data?, fileName: String?
    private let name: String, link: URL?, load: Load?
    private let scroll = UIScrollView(), picture = UIImageView(), saver = UIButton(type: .system), share = UIButton(type: .system)

    static func show(_ image: UIImage, file: Data?, name: String, link: String?, fileName: String? = nil) {
        Selecting.present(PictureScreen(image: image, file: file, name: name, link: link.flatMap { URL(string: $0) }, fileName: fileName, load: nil))
    }
    // One that's still on the PC.
    static func open(_ name: String, _ load: @escaping Load) { Selecting.present(PictureScreen(image: nil, file: nil, name: name, link: nil, fileName: name, load: load)) }
    private init(image: UIImage?, file: Data?, name: String, link: URL?, fileName: String?, load: Load?) {
        self.image = image; self.file = file; self.name = name; self.link = link; self.fileName = fileName; self.load = load
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
        modalPresentationCapturesStatusBarAppearance = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.accessibilityViewIsModal = true
        picture.image = image; picture.contentMode = .scaleAspectFit
        picture.isAccessibilityElement = true; picture.accessibilityLabel = name; picture.accessibilityIdentifier = "pictureLarge"
        scroll.delegate = self; scroll.maximumZoomScale = 6; scroll.isScrollEnabled = false
        scroll.showsVerticalScrollIndicator = false; scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.addSubview(picture)
        view.addSubview(scroll)
        let twice = UITapGestureRecognizer(target: self, action: #selector(zoom)); twice.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(twice)
        let down = UISwipeGestureRecognizer(target: self, action: #selector(swiped)); down.direction = .down
        scroll.addGestureRecognizer(down)

        let close = UIButton(type: .system)
        style(close, "xmark", "Close", "pictureClose") { [weak self] in self?.dismiss(animated: true) }
        style(share, "square.and.arrow.up", "Share", "pictureShare") { [weak self] in self?.shareIt() }
        style(saver, "square.and.arrow.down", "Save to Photos", "pictureSave") { [weak self] in self?.save() }
        var right = [saver, share]
        if let link {
            let open = UIButton(type: .system)
            style(open, "safari", "Open link", "pictureLink") { UIApplication.shared.open(link) }
            right.insert(open, at: 0)
        }
        let row = UIStackView(arrangedSubviews: right)
        row.spacing = 10
        for v in [close, row] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            close.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16), close.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16), row.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
        ])
        if let load { fetch(load) }
    }
    private func fetch(_ load: @escaping Load) {
        let wait = UIActivityIndicatorView(style: .large), words = UILabel()
        wait.color = .white; wait.startAnimating()
        words.font = Geist.ui(15); words.textColor = UIColor(white: 0.75, alpha: 1); words.numberOfLines = 0; words.textAlignment = .center; words.accessibilityIdentifier = "pictureWords"
        for v in [wait, words] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            wait.centerXAnchor.constraint(equalTo: view.centerXAnchor), wait.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            words.centerYAnchor.constraint(equalTo: view.centerYAnchor), words.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 36), words.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -36),
        ])
        saver.isEnabled = false; share.isEnabled = false; picture.isAccessibilityElement = false
        Task {
            do {
                let (i, f) = try await load()
                image = i; file = f.data; fileName = f.name
                UIView.transition(with: picture, duration: 0.2, options: .transitionCrossDissolve) { self.picture.image = i }
                saver.isEnabled = true; share.isEnabled = true; picture.isAccessibilityElement = true
            } catch { words.text = Api.friendly(error).message }
            wait.stopAnimating()
        }
    }
    private func style(_ b: UIButton, _ symbol: String, _ label: String, _ id: String, _ go: @escaping () -> Void) {
        var c = UIButton.Configuration.filled()
        c.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
        c.baseBackgroundColor = UIColor(white: 0.22, alpha: 0.85); c.baseForegroundColor = .white; c.cornerStyle = .capsule
        b.configuration = c
        b.accessibilityLabel = label; b.accessibilityIdentifier = id
        b.addAction(UIAction { _ in Haptic.tap(); go() }, for: .touchUpInside)
        NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: 44), b.heightAnchor.constraint(equalToConstant: 44)])
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard scroll.frame.size != view.bounds.size else { return } // also after turning the phone
        scroll.zoomScale = 1
        scroll.frame = view.bounds; picture.frame = scroll.bounds; scroll.contentSize = scroll.bounds.size
    }

    func viewForZooming(in s: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ s: UIScrollView) { s.isScrollEnabled = s.zoomScale > 1.01 }
    @objc private func zoom(_ g: UITapGestureRecognizer) {
        if scroll.zoomScale > 1.01 { scroll.setZoomScale(1, animated: true); return }
        let p = g.location(in: picture), w = scroll.bounds.width / 2.5, h = scroll.bounds.height / 2.5
        scroll.zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
    }
    @objc private func swiped() { if scroll.zoomScale <= 1.01 { dismiss(animated: true) } }

    private func save() {
        guard let image else { return }
        saver.isEnabled = false
        UIImageWriteToSavedPhotosAlbum(image, self, #selector(saved(_:error:context:)), nil)
    }
    @objc private func saved(_ image: UIImage, error: Error?, context: UnsafeRawPointer?) {
        saver.isEnabled = true
        if error != nil {
            Haptic.warn()
            let a = UIAlertController(title: "Not saved", message: "The app may not be allowed to add to your photos. You can change that in Settings, under Privacy & Security, Photos.", preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "OK", style: .default))
            return present(a, animated: true)
        }
        Haptic.good()
        saver.configuration?.image = UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
        saver.accessibilityLabel = "Saved"
    }
    // As the file it came as, with a name; one that was in the reply itself goes as a picture.
    private func shareIt() {
        guard let image else { return }
        var what: Any = image
        if let file, let fileName { what = PCFile(name: fileName, data: file).saved() ?? what } else if let file {
            let ext = file.starts(with: [0x89, 0x50]) ? "png" : file.starts(with: [0x47, 0x49]) ? "gif" : file.starts(with: [0x52, 0x49]) ? "webp" : "jpg"
            let plain = name.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ").prefix(60)
            let u = FileManager.default.temporaryDirectory.appendingPathComponent((plain.isEmpty ? "Picture" : String(plain)) + "." + ext)
            if (try? file.write(to: u)) != nil { what = u }
        }
        Selecting.present(UIActivityViewController(activityItems: [what], applicationActivities: nil))
    }
}
