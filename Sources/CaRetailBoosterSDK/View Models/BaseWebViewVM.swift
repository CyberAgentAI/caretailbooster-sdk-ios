import WebKit

enum MessageHandler: String, CaseIterable {
    case playVideo
    case playVideoSurvey
    case showModal
    case closeModal
    case onMarkSuccess
    case onRewardFinish
    case fetchAds
    case openUrl
}

@MainActor
@available(iOS 13.0, *)
class BaseWebViewVM: ObservableObject {
    lazy var webView: WKWebView = {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        // this will not require any gesture for triggering playback
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(
            frame: .zero,
            configuration: config)

        if #available(iOS 16.4, *) {
#if DEBUG
            webView.isInspectable = true
#endif
        } else {
            // Fallback on earlier versions
        }

        return webView
    }()

    // AdViewModelがVMをキャッシュするため、循環参照を避けて弱参照にする
    weak var rewardVm: AdViewModel?
    var ad: Reward?
    var bannerAd: Banner?

    // Tracking用のパラメータ
    var enableTracking: Bool = false
    var trackingEndpoint: String?
    var trackingParam: String?
    var trackingAdId: Int?
    
    // WebViewロード済みフラグ（onAppear多重実行防止）
    private var isLoaded: Bool = false
    
    // ページの読み込みが完了したか
    private(set) var isPageLoaded: Bool = false
    // インプレッションを送信したか
    private var isImpressionSent: Bool = false
    // 表示前の読み込み完了を受け取る（navigationDelegateは弱参照のため、ここで保持する）
    private var preloadObserver: PreloadObserver?

    // init for banner
    init(bannerAd: Banner) {
        self.bannerAd = bannerAd
    }

    // init for reward
    init(ad: Reward? = nil, rewardVm: AdViewModel) {
        self.ad = ad
        self.rewardVm = rewardVm
    }
    
    func loadWebPage(webResource: String) {
        guard let url = URL(string: webResource) else {
            print("[BaseWebViewVM] Bad URL")
            return
        }
        let request = URLRequest(url: url)
        webView.load(request)
    }
    
    func loadWebPageOnce(webResource: String) {
        guard !isLoaded else {
            #if DEBUG
            print("[BaseWebViewVM] WebView already loaded, skipping reload")
            #endif
            return
        }
        loadWebPage(webResource: webResource)
        isLoaded = true
    }
    
    /// 表示前にページを読み込む
    func preloadWebPage(webResource: String) {
        let observer = PreloadObserver { [weak self] in
            self?.isPageLoaded = true
        }
        preloadObserver = observer
        webView.navigationDelegate = observer
        loadWebPageOnce(webResource: webResource)
    }
    
    /// ページの読み込みが完了したときに呼ぶ
    func pageDidLoad() {
        isPageLoaded = true
        startTracking()
    }
    
    /// 表示前に読み込みが完了していた場合に、インプレッションの計測を始める
    func startTrackingIfPageLoaded() {
        guard isPageLoaded, !isImpressionSent else { return }
        startTracking()
    }
    
    private func startTracking() {
        guard enableTracking else { return }
        AdTracking.trackImpression(
            webView: webView,
            endpoint: trackingEndpoint ?? "",
            param: trackingParam ?? "",
            adId: trackingAdId ?? 0,
            onVisible: { [weak self] in
                self?.markImpressionSent()
            }
        )
    }
    
    // MARK: - Functions for messaging
    
    func messageFrom(fromHandler: MessageHandler, message: String) {
        switch fromHandler {
        case .playVideo:
            if let ad {
                rewardVm?.showModal(type: .video(url: message), ad: ad)
            }
        case .playVideoSurvey:
            if let ad {
                rewardVm?.showModal(type: .videoSurvey(url: message), ad: ad)
            }
        case .showModal:
            if let ad {
                rewardVm?.showModal(type: .survey(url: message), ad: ad)
            }
        case .closeModal:
            rewardVm?.closeModal()
        case .onMarkSuccess:
            // マーク完了をSDKユーザーに通知
            rewardVm?.callback?.onMarkSucceeded()
        case .onRewardFinish:
            // リワード獲得をSDKユーザーに通知
            rewardVm?.callback?.onRewardModalClosed()
        case .fetchAds:
            // 広告を取得
            Task {
                if let rewardVm = self.rewardVm {
                    await rewardVm.fetchAdsWithUIUpdate()
                }
            }
            // notificationを使用して、Flutter側にfetchAdsを通知する
            NotificationCenter.default.post(name: NSNotification.FetchAds, object: nil)
        case .openUrl:
            guard 
                let bannerAd,
                let urlString = bannerAd.landing_page_url,
                let url = URL(string: urlString) else {
                return
            }
            UIApplication.shared.open(url, options: [:]) { success in
                if !success {
                    print("[BaseWebViewVM] Failed to open URL: \(urlString)")
                }
                print("[BaseWebViewVM] Opened URL: \(urlString)")
            }
        }
    }
    
    func enableImpTracking(adType: AdType) {
        // パラメータの取得
        let param: String? = switch adType {
        case .REWARD:
            ad?.param
        case .BANNER:
            bannerAd?.param
        }
        
        // BannerAdの場合は重複チェックなし、RewardAdの場合のみ重複チェック
        let shouldEnableTracking: Bool = switch adType {
        case .REWARD:
            if let param = param,
               let rewardVm = rewardVm,
               let adId = ad?.ad_id,
               !rewardVm.hasImpressionBeenSent(for: adId) {
                true
            } else {
                false
            }
        case .BANNER:
            // BannerAdは重複チェックなし
            param != nil
        }
        
        if shouldEnableTracking {
            enableTracking = true
            trackingEndpoint = switch adType {
            case .REWARD:
                ad?.imp_url ?? ""
            case .BANNER:
                bannerAd?.imp_url ?? ""
            }
            self.trackingParam = param
            
            // ad_idも保存
            self.trackingAdId = switch adType {
            case .REWARD:
                ad?.ad_id
            case .BANNER:
                bannerAd?.ad_id
            }
            
            #if DEBUG
            let adId = trackingAdId ?? 0
            print("[BaseWebViewVM] Impression tracking enabled for \(adType) ad (ID: \(adId), endpoint: \(trackingEndpoint ?? "nil"))")
            #endif
        } else {
            #if DEBUG
            print("[BaseWebViewVM] Impression tracking NOT enabled for \(adType) ad - conditions not met")
            #endif
        }
    }
    
    /// 実際に表示され、インプレッションを送信したことを記録する
    func markImpressionSent() {
        isImpressionSent = true
        guard let adId = ad?.ad_id else { return }
        rewardVm?.markImpressionSent(for: adId)
    }
    
    func stopTracking() {
        enableTracking = false
        Task { @MainActor in   
            AdTracking.stopTracking(param: trackingParam ?? "", adId: trackingAdId ?? 0)
        }
    }
}

@available(iOS 13.0, *)
private final class PreloadObserver: NSObject, WKNavigationDelegate {
    private let onFinish: @MainActor () -> Void
    
    init(onFinish: @escaping @MainActor () -> Void) {
        self.onFinish = onFinish
    }
    
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onFinish()
    }
}
