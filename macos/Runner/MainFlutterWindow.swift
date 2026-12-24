import AuthenticationServices
import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var webAuth: WebAuth?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    webAuth = WebAuth(messenger: flutterViewController.engine.binaryMessenger, window: self)

    super.awakeFromNib()
  }
}

/// Opens a sign-in page in the user's browser and hands back the address it returns to
/// (nil when the user closes the page). The Dart side is `BrowserGoogleSignIn`.
final class WebAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
  private weak var window: NSWindow?
  private var session: ASWebAuthenticationSession?

  init(messenger: FlutterBinaryMessenger, window: NSWindow) {
    self.window = window
    super.init()
    FlutterMethodChannel(name: "net.riumu.reachtrail/web_auth", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, result in
        guard let self, call.method == "authenticate",
          let arguments = call.arguments as? [String: String],
          let url = arguments["url"].flatMap(URL.init(string:)),
          let scheme = arguments["scheme"]
        else { return result(FlutterMethodNotImplemented) }
        self.start(url: url, scheme: scheme, result: result)
      }
  }

  private func start(url: URL, scheme: String, result: @escaping FlutterResult) {
    session?.cancel()
    let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { returned, error in
      if let returned {
        result(returned.absoluteString)
      } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
        result(nil)
      } else {
        result(FlutterError(code: "web_auth", message: error?.localizedDescription, details: nil))
      }
    }
    session.presentationContextProvider = self
    session.start()
    self.session = session
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    window ?? ASPresentationAnchor()
  }
}
