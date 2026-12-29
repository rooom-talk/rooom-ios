import UIKit
import Capacitor
import WebKit

// The content controller owns the handler. Never retain the container or web view.
private final class RooomLiftFeedback: NSObject, WKScriptMessageHandler {
    private weak var webView: WKWebView?
    private var lastLift = -Double.infinity

    init(webView: WKWebView) {
        self.webView = webView
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        let host = "rooom-test2.web.app"
        let origin = message.frameInfo.securityOrigin
        guard message.name == "rooomMyRoomLift", message.body as? String == "lift-v1",
              message.frameInfo.isMainFrame, origin.protocol == "https", origin.host == host,
              [0, 443].contains(origin.port), let web = webView, message.webView === web,
              let url = web.url, url.scheme == "https", url.host == host, url.port == nil || url.port == 443,
              ["", "/", "/index.html"].contains(url.path),
              web.window?.windowScene?.activationState == .foregroundActive else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastLift >= 0.3 else { return }
        lastLift = now
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

// TEST iOS keyboard owner.
//
// Keep Capacitor out of keyboard resizing and animate the entire
// CAPBridgeViewController view with UIKit's own keyboard frame, duration,
// and curve. iPhone and iPad use this same owner and the same geometry rule.
final class RooomKeyboardContainerViewController: UIViewController {
    private let bridgeViewController = CAPBridgeViewController()
    private var bridgeBottomConstraint: NSLayoutConstraint!
    private var keyboardObserver: NSObjectProtocol?
    private var keyboardDidChangeObserver: NSObjectProtocol?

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

        if Bundle.main.bundleIdentifier == "com.rooom.talk.test",
           let web = bridgeViewController.bridge?.webView {
            web.configuration.userContentController.add(RooomLiftFeedback(webView: web), name: "rooomMyRoomLift")
        }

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
    }

    deinit {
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
          root.classList.toggle('rooom-native-ios-keyboard-lock', (enabled));
          root.classList.toggle('rooom-keyboard-open', (enabled));
        })();
        """
        bridgeViewController.bridge?.webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    private func keyboardOverlap(from notification: Notification) -> CGFloat? {
        guard
            let userInfo = notification.userInfo,
            let endFrameScreen = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        else {
            return nil
        }

        let endFrame = view.convert(endFrameScreen, from: nil)
        let overlap = max(0, view.bounds.maxY - endFrame.minY)
        return endFrame.intersects(view.bounds) ? overlap : 0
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
