import UIKit
import Capacitor
import WebKit
import PhotosUI

private final class RooomPickerReturnHandler: NSObject, WKScriptMessageHandler {
    weak var owner: RooomPickerBridgeViewController?
    init(_ owner: RooomPickerBridgeViewController) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receivedPickerReturn(message)
    }
}

// Keep Capacitor's navigation/UI delegates. Observe only the public picker
// presentation and the file input's real return event, including cancellation.
final class RooomPickerBridgeViewController: CAPBridgeViewController {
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

// TEST iOS keyboard owner.
//
// Keep Capacitor out of keyboard resizing and animate the entire
// CAPBridgeViewController view with UIKit's own keyboard frame, duration,
// and curve. iPhone and iPad use this same owner and the same geometry rule.
final class RooomKeyboardContainerViewController: UIViewController {
    private let bridgeViewController = RooomPickerBridgeViewController()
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

        addChild(bridgeViewController)

        let bridgeView = bridgeViewController.view!
        bridgeView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bridgeView)

        bridgeBottomConstraint = bridgeView.bottomAnchor.constraint(equalTo: view.bottomAnchor)

        NSLayoutConstraint.activate([
            bridgeView.topAnchor.constraint(equalTo: view.topAnchor),
            bridgeView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bridgeView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bridgeBottomConstraint
        ])

        bridgeViewController.didMove(toParent: self)
        bridgeViewController.pickerOwner = self

        keyboardObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.applyKeyboardFrame(notification)
        }

        keyboardDidChangeObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardDidChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.finishKeyboardFrame(notification)
        }
        pickerActiveObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.resumePickerReturnIfNeeded() }
    }

    deinit {
        if let pickerActiveObserver { NotificationCenter.default.removeObserver(pickerActiveObserver) }
        if let keyboardObserver {
            NotificationCenter.default.removeObserver(keyboardObserver)
        }
        if let keyboardDidChangeObserver {
            NotificationCenter.default.removeObserver(keyboardDidChangeObserver)
        }
    }

    private func webViewScrollView() -> UIScrollView? {
        bridgeViewController.bridge?.webView?.scrollView
    }

    private func pinWebContentToTop() {
        guard let scrollView = webViewScrollView() else { return }
        if scrollView.contentOffset != .zero {
            scrollView.setContentOffset(.zero, animated: false)
        }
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
        // The library's search keyboard belongs to its controller/window, not
        // the underlying WKWebView. Its frames must never collapse the app.
        guard !pickerReturnPending, presentedViewController == nil,
              bridgeViewController.presentedViewController == nil else { return nil }
        guard
            let userInfo = notification.userInfo,
            let endFrameScreen = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        else {
            return nil
        }

        let endFrame = view.convert(endFrameScreen, from: nil)
        let overlap = max(0, view.bounds.maxY - endFrame.minY)
        if overlap > 0 && !hasFirstResponder(bridgeViewController.view) { return nil }
        return endFrame.intersects(view.bounds) ? overlap : 0
    }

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
        bridgeBottomConstraint.constant = 0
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
        guard
            let userInfo = notification.userInfo,
            let effectiveOverlap = keyboardOverlap(from: notification)
        else {
            return
        }

        bridgeBottomConstraint.constant = -effectiveOverlap
        setKeyboardOpenClass(effectiveOverlap > 0)
        pinWebContentToTop()

        let duration = (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
        let curveRaw = (userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue
            ?? UInt(UIView.AnimationCurve.easeInOut.rawValue)
        let curve = UIView.AnimationOptions(rawValue: curveRaw << 16)

        UIView.animate(
            withDuration: duration,
            delay: 0,
            options: [curve, .beginFromCurrentState, .allowUserInteraction]
        ) {
            self.view.layoutIfNeeded()
            self.pinWebContentToTop()
        } completion: { [weak self] _ in
            self?.pinWebContentToTop()
        }
    }

    private func finishKeyboardFrame(_ notification: Notification) {
        guard let effectiveOverlap = keyboardOverlap(from: notification) else { return }
        bridgeBottomConstraint.constant = -effectiveOverlap
        setKeyboardOpenClass(effectiveOverlap > 0)
        pinWebContentToTop()
        DispatchQueue.main.async { [weak self] in
            self?.pinWebContentToTop()
        }
    }

    override var childForStatusBarStyle: UIViewController? {
        bridgeViewController
    }

    override var childForStatusBarHidden: UIViewController? {
        bridgeViewController
    }
}

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }

        window = UIWindow(windowScene: windowScene)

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
