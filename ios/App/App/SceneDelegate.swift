import UIKit
import Capacitor
import WebKit
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

// Pass only bounded, re-encoded thumbnails into WebKit. PHPicker's temporary
// file is decoded with ImageIO, never as a full-resolution UIImage in the page.
final class RooomPhotoPicker: NSObject, PHPickerViewControllerDelegate, UIAdaptivePresentationControllerDelegate,
    UIDocumentPickerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private weak var presenter: UIViewController?
    private var completion: (([[String: Any]]?, String?) -> Void)?
    private let queue = DispatchQueue(label: "com.rooom.talk.photo-prepare", qos: .userInitiated)
    private var limit = 1
    var busy: Bool { completion != nil }

    func pick(from presenter: UIViewController, limit: Int, completion: @escaping ([[String: Any]]?, String?) -> Void) {
        guard !busy, (1...4).contains(limit), presenter.presentedViewController == nil,
              presenter.viewIfLoaded?.window != nil else { completion(nil, "Photo picker unavailable"); return }
        self.presenter = presenter; self.limit = limit; self.completion = completion
        // Preserve the file input's library/camera/files choices. Every route
        // returns prepared bytes through the same bounded bridge response.
        let language = Locale.current.languageCode ?? "en"
        let labels: [String]
        switch language {
        case "ja": labels = ["写真ライブラリ", "写真を撮る", "ファイルを選択", "キャンセル"]
        case "zh": labels = ["照片图库", "拍照", "选择文件", "取消"]
        case "ko": labels = ["사진 보관함", "사진 찍기", "파일 선택", "취소"]
        default: labels = ["Photo Library", "Take Photo", "Choose Files", "Cancel"]
        }
        let menu = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        menu.addAction(UIAlertAction(title: labels[0], style: .default) { [weak self] _ in self?.afterMenu { self?.presentLibrary() } })
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            menu.addAction(UIAlertAction(title: labels[1], style: .default) { [weak self] _ in
                self?.afterMenu { [weak self] in
                    guard let self, let presenter = self.presenter else { return }
                    let camera = UIImagePickerController(); camera.sourceType = .camera; camera.delegate = self
                    camera.mediaTypes = [UTType.image.identifier]; presenter.present(camera, animated: true)
                }
            })
        }
        menu.addAction(UIAlertAction(title: labels[2], style: .default) { [weak self] _ in
            self?.afterMenu { [weak self] in
                guard let self, let presenter = self.presenter else { return }
                let files = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
                files.allowsMultipleSelection = self.limit > 1; files.delegate = self
                presenter.present(files, animated: true)
            }
        })
        menu.addAction(UIAlertAction(title: labels[3], style: .cancel) { [weak self] _ in self?.finish([], nil) })
        if let popover = menu.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY - 1, width: 1, height: 1)
        }
        presenter.view.endEditing(true); presenter.present(menu, animated: true)
        menu.presentationController?.delegate = self
    }
    private func afterMenu(_ action: @escaping () -> Void) {
        guard busy, let presenter else { return }
        if let menu = presenter.presentedViewController as? UIAlertController {
            menu.dismiss(animated: true, completion: action)
        } else { action() }
    }
    private func presentLibrary() {
        guard let presenter, busy else { return }
        var config = PHPickerConfiguration()
        config.filter = .images; config.selectionLimit = limit
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        presenter.view.endEditing(true)
        presenter.present(picker, animated: true)
        picker.presentationController?.delegate = self
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish([], nil) }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        controller.dismiss(animated: true) { [weak self] in
            guard let self else { return }
            guard urls.count <= self.limit else { self.finish(nil, "Too many photos"); return }
            self.queue.async {
                var prepared: [[String: Any]] = []
                for (index, url) in urls.enumerated() {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let photo: [String: Any]? = autoreleasepool {
                        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                              size > 0, size <= 30 * 1024 * 1024 else { return nil }
                        return Self.prepare(url, index: index)
                    }
                    guard let photo else { DispatchQueue.main.async { self.finish(nil, "Unable to prepare photo") }; return }
                    prepared.append(photo)
                }
                let files = prepared
                DispatchQueue.main.async { self.finish(files, nil) }
            }
        }
    }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true) { [weak self] in self?.finish([], nil) }
    }
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        guard let image = info[.originalImage] as? UIImage else {
            picker.dismiss(animated: true) { [weak self] in self?.finish(nil, "Unable to read photo") }; return
        }
        picker.dismiss(animated: true) { [weak self] in
            guard let self else { return }
            self.queue.async {
                let result: [String: Any]? = autoreleasepool {
                    guard image.size.width > 0, image.size.height > 0 else { return nil }
                    let scale = min(1, 1280 / max(image.size.width, image.size.height))
                    let size = CGSize(width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded()))
                    let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
                    let thumbnail = UIGraphicsImageRenderer(size: size, format: format).image { context in
                        UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: size))
                        image.draw(in: CGRect(origin: .zero, size: size))
                    }
                    for quality in [CGFloat(0.8), 0.65, 0.48, 0.3] {
                        if let data = thumbnail.jpegData(compressionQuality: quality), !data.isEmpty, data.count <= 1024 * 1024 {
                            return ["name": "photo.jpg", "type": "image/jpeg", "base64": data.base64EncodedString()]
                        }
                    }
                    return nil
                }
                DispatchQueue.main.async { self.finish(result.map { [$0] }, result == nil ? "Unable to prepare photo" : nil) }
            }
        }
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish([], nil) }
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true) { [weak self] in
            guard let self else { return }
            guard results.count <= self.limit else { self.finish(nil, "Too many photos"); return }
            self.load(results, index: 0, output: [])
        }
    }
    private func finish(_ files: [[String: Any]]?, _ error: String?) {
        let callback = completion; completion = nil; presenter = nil
        callback?(files, error)
    }
    private func load(_ results: [PHPickerResult], index: Int, output: [[String: Any]]) {
        guard busy else { return }
        guard index < results.count else { finish(output, nil); return }
        let provider = results[index].itemProvider
        guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { finish(nil, "Unsupported photo"); return }
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] url, error in
            guard let self else { return }
            // The provider deletes its URL when this callback returns. Copy the
            // encoded file only, then downsample serially off the main thread.
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do {
                guard error == nil, let url else { throw CocoaError(.fileReadUnknown) }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0, size <= 30 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                try FileManager.default.copyItem(at: url, to: temporary)
            } catch { DispatchQueue.main.async { self.finish(nil, "Unable to read photo") }; return }
            self.queue.async {
                let prepared: [String: Any]? = autoreleasepool {
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    return Self.prepare(temporary, index: index)
                }
                DispatchQueue.main.async {
                    guard let prepared else { self.finish(nil, "Unable to prepare photo"); return }
                    self.load(results, index: index + 1, output: output + [prepared])
                }
            }
        }
    }
    static func prepare(_ url: URL, index: Int) -> [String: Any]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1280,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        // Strip source metadata (including GPS); flatten transparency on white.
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(UIColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let flattened = context.makeImage() else { return nil }
        for quality in [0.8, 0.65, 0.48, 0.3] {
            let data = NSMutableData()
            guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(target, flattened, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(target), data.length > 0, data.length <= 1024 * 1024 {
                return ["name": "photo-\(index + 1).jpg", "type": "image/jpeg", "base64": (data as Data).base64EncodedString()]
            }
        }
        return nil
    }
}

private final class RooomPickerReturnHandler: NSObject, WKScriptMessageHandler {
    weak var owner: RooomPickerBridgeViewController?
    init(_ owner: RooomPickerBridgeViewController) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receivedPickerReturn(message)
    }
}

// Keep Capacitor's navigation/UI delegates. Observe only the public picker
// presentation and the file input's real return event, including cancellation.
class RooomPickerBridgeViewController: CAPBridgeViewController {
    weak var pickerOwner: RooomKeyboardContainerViewController?
    private var pickerHandler: RooomPickerReturnHandler?
    override func capacitorDidLoad() {
        super.capacitorDidLoad()
        guard let web = bridge?.webView else { return }
        let handler = RooomPickerReturnHandler(self); pickerHandler = handler
        web.configuration.userContentController.add(handler, name: "rooomPickerReturn")
        let script = """
        (function(){
          if(window.top!==window)return;
          function returned(e){
            if(!(e.target instanceof HTMLInputElement)||e.target.type!=='file')return;
            window.webkit.messageHandlers.rooomPickerReturn.postMessage({version:1});
          }
          document.addEventListener('change',returned,true);
          document.addEventListener('cancel',returned,true);
        })();
        """
        web.configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }
    fileprivate func receivedPickerReturn(_ message: WKScriptMessage) {
        guard let web = bridge?.webView, let host = bridge?.config.serverURL.host,
              ["rooom-talk.com", "rooom-test2.web.app"].contains(host),
              message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.protocol == "https",
              message.frameInfo.securityOrigin.host == host,
              [0,443].contains(message.frameInfo.securityOrigin.port),
              web.url?.scheme == "https", web.url?.host == host,
              (message.body as? [String: Any])?["version"] as? Int == 1 else { return }
        pickerOwner?.imagePickerDidReturn()
    }
    override func present(_ viewControllerToPresent: UIViewController, animated flag: Bool, completion: (() -> Void)? = nil) {
        if viewControllerToPresent is PHPickerViewController || viewControllerToPresent is UIImagePickerController || viewControllerToPresent is UIDocumentPickerViewController {
            pickerOwner?.imagePickerWillOpen()
        }
        super.present(viewControllerToPresent, animated: flag, completion: completion)
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        pickerOwner?.resumePickerReturnIfNeeded()
    }
}

// First-paint fallback only; the trusted Web theme replaces it after loading.
// Shared with the iPad launch storyboard through the named color asset.
enum RooomInitialCanvas {
    static let color = UIColor(named: "RooomInitialCanvas") ??
        UIColor(red: 239.0 / 255, green: 239.0 / 255, blue: 239.0 / 255, alpha: 1)
}

// Existing UIKit keyboard owner; advertising never replaces its resize policy.
final class RooomKeyboardContainerViewController: UIViewController {
#if ROOOM_IMOBILE_ADS
    private let bridgeViewController = RooomAdsBridgeViewController()
    private var bridgeLeadingConstraint: NSLayoutConstraint!
    private var bridgeTrailingConstraint: NSLayoutConstraint!
    private var lastKeyboardOverlap: CGFloat = 0
    private var phoneOverlayRequest: String?
    private var phoneOverlayApplied: String?
#else
    private let bridgeViewController = RooomPickerBridgeViewController()
#endif
    private var bridgeBottomConstraint: NSLayoutConstraint!
    private var keyboardObserver: NSObjectProtocol?
    private var keyboardDidChangeObserver: NSObjectProtocol?
    private var pickerActiveObserver: NSObjectProtocol?
    private var pickerReturnPending = false
    private var pickerRecoveryScheduled = false
    private var pickerEpoch = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
#if ROOOM_IMOBILE_ADS
        // RoooM TOP's initial light-theme canvas, before the Web theme arrives.
        // The verified first-party page then synchronizes its actual --bg.
        // This is the native region OUTSIDE WKWebView, not a fake ad rectangle.
        view.backgroundColor = RooomInitialCanvas.color
#endif
        addChild(bridgeViewController)
        let bridgeView = bridgeViewController.view!
        bridgeView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bridgeView)
        bridgeBottomConstraint = bridgeView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
#if ROOOM_IMOBILE_ADS
        bridgeLeadingConstraint = bridgeView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        bridgeTrailingConstraint = bridgeView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        NSLayoutConstraint.activate([
            bridgeView.topAnchor.constraint(equalTo: view.topAnchor),
            bridgeLeadingConstraint,
            bridgeTrailingConstraint,
            bridgeBottomConstraint
        ])
        bridgeViewController.adReservationChanged = { [weak self] _ in self?.updateBridgeBottom() }
        bridgeViewController.monetization?.layout()
        updateBridgeBottom()
#else
        NSLayoutConstraint.activate([
            bridgeView.topAnchor.constraint(equalTo: view.topAnchor),
            bridgeView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bridgeView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bridgeBottomConstraint
        ])
#endif
        bridgeViewController.didMove(toParent: self)
        bridgeViewController.pickerOwner = self
        keyboardObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
        ) { [weak self] notification in self?.applyKeyboardFrame(notification) }
        keyboardDidChangeObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardDidChangeFrameNotification, object: nil, queue: .main
        ) { [weak self] notification in self?.finishKeyboardFrame(notification) }
        pickerActiveObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.resumePickerReturnIfNeeded() }
    }
    deinit {
        if let pickerActiveObserver { NotificationCenter.default.removeObserver(pickerActiveObserver) }
        if let keyboardObserver { NotificationCenter.default.removeObserver(keyboardObserver) }
        if let keyboardDidChangeObserver { NotificationCenter.default.removeObserver(keyboardDidChangeObserver) }
    }
    private func webViewScrollView() -> UIScrollView? { bridgeViewController.bridge?.webView?.scrollView }
    private func pinWebContentToTop() {
        guard let scrollView = webViewScrollView() else { return }
        if scrollView.contentOffset != .zero { scrollView.setContentOffset(.zero, animated: false) }
    }
    private func setKeyboardOpenClass(_ open: Bool) {
        let enabled = open ? "true" : "false"
        let script = """
        (function(){
          var root=document.documentElement;
          if(!root)return;
          root.classList.toggle('rooom-native-ios-keyboard-lock', (\(enabled)));
          root.classList.toggle('rooom-keyboard-open', (\(enabled)));
        })();
        """
        bridgeViewController.bridge?.webView?.evaluateJavaScript(script, completionHandler: nil)
    }
    private func keyboardOverlap(from notification: Notification) -> CGFloat? {
        guard !pickerReturnPending, presentedViewController == nil,
              bridgeViewController.presentedViewController == nil else { return nil }
        guard let userInfo = notification.userInfo,
              let endFrameScreen = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return nil }
        let endFrame = view.convert(endFrameScreen, from: nil)
        let overlap = max(0, view.bounds.maxY - endFrame.minY)
        if overlap > 0 && !hasFirstResponder(bridgeViewController.view) { return nil }
        return endFrame.intersects(view.bounds) ? overlap : 0
    }
#if ROOOM_IMOBILE_ADS
    override func viewWillLayoutSubviews() {
        // Resolve the existing ad constraints before UIKit lays out the first
        // visible WebView frame, including rotation and cached-policy startup.
        bridgeViewController.monetization?.layout()
        updateBridgeBottom()
        super.viewWillLayoutSubviews()
    }
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        bridgeViewController.monetization?.layout()
        if bridgeBottomConstraint != nil { updateBridgeBottom() }
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        bridgeViewController.monetization?.layout()
    }
    private func updateBridgeBottom() {
        guard bridgeBottomConstraint != nil, bridgeLeadingConstraint != nil,
              bridgeTrailingConstraint != nil else { return }
        let reserved = bridgeViewController.monetization?.reservation ?? RooomAdInsets()
        let bottom = phonePresentationBottom(reserved.bottom)
        guard bridgeBottomConstraint.constant != -(lastKeyboardOverlap + bottom) ||
              bridgeLeadingConstraint.constant != reserved.left ||
              bridgeTrailingConstraint.constant != -reserved.right else { return }
        bridgeBottomConstraint.constant = -(lastKeyboardOverlap + bottom)
        bridgeLeadingConstraint.constant = reserved.left
        bridgeTrailingConstraint.constant = -reserved.right
        view.setNeedsLayout()
    }
    // Translate the existing reservation at the container boundary only. Ad
    // fetching/show/failure, iPad geometry and the keyboard owner stay unchanged.
    private func phonePresentationBottom(_ reserved: CGFloat) -> CGFloat {
        guard UIDevice.current.userInterfaceIdiom == .phone,
              let web = bridgeViewController.bridge?.webView else {
            return UIDevice.current.userInterfaceIdiom == .phone ? 0 : reserved
        }
        let document = bridgeViewController.phoneOverlayDocument
        let enabled = bridgeViewController.phoneOverlayRequested && !web.isLoading &&
            RooomAdPolicy.advertisingPage(web.url)
        // Include viewport changes: late Web replies from rotation/keyboard or
        // the previous document must never expand a differently sized surface.
        let key = "\(document):\(enabled):\(reserved):\(view.bounds.width):\(view.bounds.height):\(lastKeyboardOverlap)"
        if phoneOverlayRequest != key {
            let hadRequest = phoneOverlayRequest != nil
            phoneOverlayRequest = key; phoneOverlayApplied = nil
            bridgeViewController.phoneOverlayLayoutReady = false
            if enabled || hadRequest {
                let payload: [String: Any] = ["version":1,"documentId":document,
                    "enabled":enabled,"bottom":enabled ? Double(reserved) : 0,
                    "viewportHeight":Double(view.bounds.height - lastKeyboardOverlap), "fullCanvas":true]
                if let data = try? JSONSerialization.data(withJSONObject: payload),
                   let json = String(data: data, encoding: .utf8) {
                    let script = "getComputedStyle(document.documentElement).getPropertyValue('--rooom-phone-full-canvas-ready').trim() === '1' && window.__rooomPhoneAdOverlay?.apply(\(json)) === true"
                    web.evaluateJavaScript(script) { [weak self] value, error in
                        guard let self, error == nil, value as? Bool == true,
                              self.phoneOverlayRequest == key,
                              self.bridgeViewController.phoneOverlayDocument == document else { return }
                        self.phoneOverlayApplied = key
                        self.bridgeViewController.phoneOverlayLayoutReady = enabled
                        self.updateBridgeBottom()
                    }
                }
            }
        }
        // The canvas never shrinks for ads. Missing Web support hides the ad
        // via phoneOverlayLayoutReady instead of exposing a native white footer.
        return 0
    }
#endif
    private func hasFirstResponder(_ view: UIView) -> Bool {
        view.isFirstResponder || view.subviews.contains(where: hasFirstResponder)
    }
    func imagePickerWillOpen() {
        pickerEpoch += 1; pickerReturnPending = true; pickerRecoveryScheduled = false
        view.endEditing(true)
    }
    func imagePickerDidReturn() {
        if !pickerReturnPending { pickerEpoch += 1; pickerReturnPending = true }
        resumePickerReturnIfNeeded()
    }
    func resumePickerReturnIfNeeded() {
        guard pickerReturnPending, !pickerRecoveryScheduled, isViewLoaded,
              view.window != nil, UIApplication.shared.applicationState == .active else { return }
        pickerRecoveryScheduled = true
        let epoch = pickerEpoch
        DispatchQueue.main.async { [weak self] in self?.restorePickerCanvas(epoch: epoch, remaining: 4) }
    }
    private func restorePickerCanvas(epoch: Int, remaining: Int) {
        guard epoch == pickerEpoch, pickerReturnPending else { return }
        guard UIApplication.shared.applicationState == .active, view.window != nil else { pickerRecoveryScheduled = false; return }
        if let modal = bridgeViewController.presentedViewController ?? presentedViewController {
            guard remaining > 0 else { pickerRecoveryScheduled = false; return }
            if let transition = modal.transitionCoordinator {
                transition.animate(alongsideTransition: nil) { [weak self] _ in self?.restorePickerCanvas(epoch: epoch, remaining: remaining - 1) }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.restorePickerCanvas(epoch: epoch, remaining: remaining - 1) }
            }
            return
        }
        // Restore the SAME page/view after UIKit's dismissal has completed.
        // No reload, window replacement, fake activation or lost attachment.
        pickerReturnPending = false; pickerRecoveryScheduled = false
#if ROOOM_IMOBILE_ADS
        lastKeyboardOverlap = 0
        bridgeViewController.monetization?.setKeyboardVisible(false)
        updateBridgeBottom()
#else
        bridgeBottomConstraint.constant = 0
#endif
        setKeyboardOpenClass(false)
        view.setNeedsLayout(); view.layoutIfNeeded()
        if let web = bridgeViewController.bridge?.webView {
            web.setNeedsLayout(); web.layoutIfNeeded(); web.setNeedsDisplay()
            web.scrollView.setNeedsLayout(); web.scrollView.layoutIfNeeded()
            web.scrollView.layer.setNeedsDisplay()
            web.evaluateJavaScript("window.dispatchEvent(new Event('resize'));window.dispatchEvent(new Event('rooom:image-picker-return'));", completionHandler: nil)
        }
    }

    private func applyKeyboardFrame(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let effectiveOverlap = keyboardOverlap(from: notification) else { return }
#if ROOOM_IMOBILE_ADS
        lastKeyboardOverlap = effectiveOverlap
        bridgeViewController.monetization?.setKeyboardVisible(effectiveOverlap > 0)
        updateBridgeBottom()
#else
        bridgeBottomConstraint.constant = -effectiveOverlap
#endif
        setKeyboardOpenClass(effectiveOverlap > 0)
        pinWebContentToTop()
        let duration = (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
        let curveRaw = (userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue
            ?? UInt(UIView.AnimationCurve.easeInOut.rawValue)
        let curve = UIView.AnimationOptions(rawValue: curveRaw << 16)
        UIView.animate(withDuration: duration, delay: 0, options: [curve, .beginFromCurrentState, .allowUserInteraction]) {
            self.view.layoutIfNeeded(); self.pinWebContentToTop()
        } completion: { [weak self] _ in self?.pinWebContentToTop() }
    }
    private func finishKeyboardFrame(_ notification: Notification) {
        guard let effectiveOverlap = keyboardOverlap(from: notification) else { return }
#if ROOOM_IMOBILE_ADS
        lastKeyboardOverlap = effectiveOverlap
        bridgeViewController.monetization?.setKeyboardVisible(effectiveOverlap > 0)
        updateBridgeBottom()
#else
        bridgeBottomConstraint.constant = -effectiveOverlap
#endif
        setKeyboardOpenClass(effectiveOverlap > 0)
        pinWebContentToTop()
        DispatchQueue.main.async { [weak self] in self?.pinWebContentToTop() }
    }
    override var childForStatusBarStyle: UIViewController? { bridgeViewController }
    override var childForStatusBarHidden: UIViewController? { bridgeViewController }
}

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        window = UIWindow(windowScene: windowScene)
        if UIDevice.current.userInterfaceIdiom == .pad {
            window?.backgroundColor = RooomInitialCanvas.color
        }
        window?.rootViewController = RooomKeyboardContainerViewController()
        window?.makeKeyAndVisible()
        SceneDelegateProxy.shared.scene(scene, willConnectTo: session, options: connectionOptions)
    }
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        SceneDelegateProxy.shared.scene(scene, openURLContexts: URLContexts)
    }
    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        SceneDelegateProxy.shared.scene(scene, continue: userActivity)
    }
}
