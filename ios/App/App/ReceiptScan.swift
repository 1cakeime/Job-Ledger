import UIKit
import Capacitor
import Vision

/// The app's web view controller. It registers Blue Board's own native plugins.
class MainViewController: CAPBridgeViewController {
    override open func capacitorDidLoad() {
        bridge?.registerPluginInstance(ReceiptScanPlugin())
    }

    // Rubber band (design tips, Zach 2026-11-27): Capacitor turns the web view's bounce off; turn it
    // back on. Pulled past the top shows the page's own background; pulled past the bottom shows a
    // fade from that background into the accent color. The fade rides along under the bottom edge
    // of the page so there's never a line where the two meet. Colors come from the page, so light,
    // dark and every accent match.
    private let fade = BounceFade()
    private var watchers: [NSKeyValueObservation] = []

    override open func viewDidLoad() {
        super.viewDidLoad()
        guard let wv = webView else { return }
        wv.scrollView.bounces = true
        wv.scrollView.alwaysBounceVertical = true // bounce even when a screen is shorter than the phone
        wv.isOpaque = false
        wv.scrollView.backgroundColor = .clear
        if #available(iOS 15.0, *) { wv.underPageBackgroundColor = .clear }
        fade.isUserInteractionEnabled = false
        view.insertSubview(fade, at: 0)
        setColors(page: UIColor(red: 0xf4 / 255, green: 0xf6 / 255, blue: 1, alpha: 1),
                  accent: UIColor(red: 0x2d / 255, green: 0x5b / 255, blue: 1, alpha: 1))
        watchers = [
            wv.scrollView.observe(\.contentOffset) { [weak self] _, _ in self?.placeFade() },
            wv.scrollView.observe(\.contentSize) { [weak self] _, _ in self?.placeFade() },
            // the page changes theme-color when light/dark changes, and the URL on every screen
            wv.observe(\.url) { [weak self] _, _ in self?.readColors() },
            wv.observe(\.isLoading) { [weak self] _, _ in self?.readColors() },
        ]
        if #available(iOS 15.0, *) {
            watchers.append(wv.observe(\.themeColor) { [weak self] _, _ in self?.readColors() })
        }
    }

    override open func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        placeFade()
    }

    private func readColors() {
        let js = "(()=>{const r=getComputedStyle(document.documentElement);return r.backgroundColor+'|'+r.getPropertyValue('--hi')})()"
        webView?.evaluateJavaScript(js) { [weak self] out, _ in
            guard let self = self, let str = out as? String else { return }
            let parts = str.split(separator: "|").map { String($0).trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let page = Self.color(parts[0]), let accent = Self.color(parts[1]) else { return }
            self.setColors(page: page, accent: accent)
        }
    }

    private func setColors(page: UIColor, accent: UIColor) {
        view.backgroundColor = page
        webView?.backgroundColor = page
        fade.setColors(top: page, bottom: accent)
    }

    // top of the fade = where the bottom of the page is on screen right now
    private func placeFade() {
        guard let sv = webView?.scrollView else { return }
        let pageBottom = sv.contentSize.height - sv.contentOffset.y - sv.adjustedContentInset.top
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = CGRect(x: 0, y: max(pageBottom, 0), width: view.bounds.width,
                            height: view.bounds.height + BounceFade.length)
        CATransaction.commit()
    }

    // "rgb(244, 246, 255)", "rgba(...)" or "#2D5BFF"
    static func color(_ s: String) -> UIColor? {
        if s.hasPrefix("#") {
            var hex = String(s.dropFirst())
            if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
            return UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                           blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        let nums = s.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted)
            .compactMap { Double($0) }
        guard nums.count >= 3 else { return nil }
        return UIColor(red: nums[0] / 255, green: nums[1] / 255, blue: nums[2] / 255, alpha: 1)
    }
}

// the page color fading into the accent over `length` points, then solid accent
final class BounceFade: UIView {
    static let length: CGFloat = 220
    override class var layerClass: AnyClass { CAGradientLayer.self }
    func setColors(top: UIColor, bottom: UIColor) {
        (layer as! CAGradientLayer).colors = [top.cgColor, bottom.cgColor, bottom.cgColor]
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let stop = bounds.height > 0 ? min(Self.length / bounds.height, 1) : 1
        (layer as! CAGradientLayer).locations = [0, NSNumber(value: Double(stop)), 1]
    }
}

/// Reads the text on a receipt photo with Apple's on-device text recognition (no internet needed).
/// JS: Capacitor.Plugins.ReceiptScan.recognize({ image: <base64 JPEG> }) -> { lines: [String] }
@objc(ReceiptScanPlugin)
public class ReceiptScanPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "ReceiptScanPlugin"
    public let jsName = "ReceiptScan"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "recognize", returnType: CAPPluginReturnPromise)
    ]

    @objc func recognize(_ call: CAPPluginCall) {
        guard let b64 = call.getString("image"),
              let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
              let image = UIImage(data: data)?.cgImage else {
            call.reject("Could not read the photo")
            return
        }
        let request = VNRecognizeTextRequest { request, error in
            if let error = error { call.reject(error.localizedDescription); return }
            let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
            // Top to bottom, as printed on the receipt.
            let lines = observations
                .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
                .compactMap { $0.topCandidates(1).first?.string }
            call.resolve(["lines": lines])
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            } catch {
                call.reject(error.localizedDescription)
            }
        }
    }
}
