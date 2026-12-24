import SwiftUI
import WebKit

@available(iOS 13.0, *)
struct SwiftUIWebView: UIViewRepresentable {
    typealias UIViewType = WKWebView
    
    var vm: BaseWebViewVM
    init(viewModel: BaseWebViewVM) {
        self.vm = viewModel
    }
    
    func makeUIView(context: Context) -> WKWebView {
        Self.configure(vm.webView, coordinator: context.coordinator)
        return vm.webView
    }
    
    static func configure(_ webView: WKWebView, coordinator: Coordinator) {
        let userContentController = webView
            .configuration
            .userContentController
        
        // Clear all message handlers, if any
        removeAllScriptMessageHandlers(userContentController: userContentController)
        
        // Message handler without reply
        // userContentControllerはハンドラーを強参照するので、循環参照を避けるため弱参照を挟む
        let messageHandler = WeakScriptMessageHandler(coordinator)
        userContentController.add(messageHandler, name: MessageHandler.playVideo.rawValue)
        userContentController.add(messageHandler, name: MessageHandler.showModal.rawValue)
        userContentController.add(messageHandler, name: MessageHandler.playVideoSurvey.rawValue)
        userContentController.add(messageHandler, name: MessageHandler.closeModal.rawValue)
        userContentController.add(messageHandler, name: MessageHandler.onMarkSuccess.rawValue)
        userContentController.add(messageHandler, name: MessageHandler.onRewardFinish.rawValue)
        userContentController.add(messageHandler, name: MessageHandler.fetchAds.rawValue)
        userContentController.add(messageHandler, name: MessageHandler.openUrl.rawValue)
        
        // Handle alert
        webView.uiDelegate = coordinator
        
        webView.navigationDelegate = coordinator
        
        // background color setting
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.allowsLinkPreview = false
        webView.scrollView.bouncesZoom = false
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        
        let css = "body { -webkit-user-select: none; -webkit-touch-callout: none; }"
        let script = WKUserScript(source: "var style = document.createElement('style'); style.innerHTML = '\(css)'; document.head.appendChild(style);", injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        userContentController.addUserScript(script)
        
        let viewportScript = WKUserScript(
            source: "var meta = document.createElement('meta'); meta.name = 'viewport'; meta.content = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no'; document.getElementsByTagName('head')[0].appendChild(meta);",
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        userContentController.addUserScript(viewportScript)
        
        // window.open()を許可
        webView.uiDelegate = coordinator
        webView.navigationDelegate = coordinator
    }
    
    func updateUIView(_ uiView: WKWebView, context: Context) {
    }
    
    func makeCoordinator() -> Coordinator {
        return Coordinator(viewModel: vm)
    }
    
    private static func removeAllScriptMessageHandlers(userContentController: WKUserContentController) {
        for name in MessageHandler.allCases {
            userContentController.removeScriptMessageHandler(forName: name.rawValue)
        }
    }
}

@available(iOS 13.0, *)
extension SwiftUIWebView {
    class Coordinator: NSObject, WKUIDelegate,
                       WKScriptMessageHandler, WKNavigationDelegate {
        // webviewのロードが完了した後に受け取るイベント
        func webView(
            _ webView: WKWebView,
            didFinish navigation: WKNavigation!
        ) {
            // ページ読み込み完了後に可視性の監視を開始
            if viewModel.enableTracking {
                Task { @MainActor in
                    AdTracking.trackImpression(
                        webView: webView,
                        endpoint: viewModel.trackingEndpoint ?? "",
                        param: viewModel.trackingParam ?? "",
                        adId: viewModel.trackingAdId ?? 0,
                        onVisible: { [weak viewModel] in
                            viewModel?.markImpressionSent()
                        }
                    )
                }
            }
            // Web view finished loading content
            print("[SwiftUIWebView] web view loaded")
        }
        
        // `window.open()` のリクエストを Safari で開く
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
            return nil
        }
        
        var viewModel: BaseWebViewVM
        
        init(viewModel: BaseWebViewVM) {
            self.viewModel = viewModel
        }
        
        // MARK: - WKScriptMessageHandler delegate function
        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard let fromHandler = MessageHandler(rawValue: message.name) else {
                return
            }
            self.viewModel.messageFrom(fromHandler: fromHandler, message: message.body as? String ?? "")
        }
    }
}

@available(iOS 13.0, *)
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var handler: WKScriptMessageHandler?
    
    init(_ handler: WKScriptMessageHandler) {
        self.handler = handler
    }
    
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        handler?.userContentController(userContentController, didReceive: message)
    }
}
