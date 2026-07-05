import UIKit
import UniformTypeIdentifiers

/// The Share Extension is dumb on purpose (spec §5): Share Extensions have a ~120 MB ceiling
/// and get killed fast, so it does the MINIMUM — extract the URL, validate, read the token
/// from the shared Keychain, POST /save, show "Saved ✓". No parsing, no model calls.
final class ShareViewController: UIViewController {
    private let label = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setupUI()
        Task { await handleShare() }
    }

    private func setupUI() {
        label.text = "Saving…"
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()
        view.addSubview(label)
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 16),
        ])
    }

    private func handleShare() async {
        guard let urlString = await extractSharedURL() else {
            return finish(success: false, message: "No Instagram link found")
        }
        guard let shortcode = URLNormaliser.shortcode(from: urlString) else {
            return finish(success: false, message: "Not an Instagram post/reel")
        }
        do {
            // Fetch caption/thumbnail on-device (residential IP) so the backend doesn't
            // have to scrape from its blocked datacenter IP. Best-effort; save proceeds
            // even if it returns nothing.
            let og = await InstagramOG.fetch(shortcode: shortcode)
            let resp = try await APIClient.save(sourceURL: urlString, og: og)
            // Optimistic local "pending" row so the app shows it instantly (spec §5.5).
            SharedStore.appendPending(.init(shortcode: resp.shortcode,
                                            sourceURL: urlString,
                                            savedAt: Date()))
            finish(success: true, message: "Saved ✓")
        } catch APIClient.APIError.noToken {
            finish(success: false, message: "Open LibIt and sign in first")
        } catch {
            finish(success: false, message: "Couldn't save — try again")
        }
    }

    /// Pull the first web URL out of the share payload (public.url, or a URL inside text).
    private func extractSharedURL() async -> String? {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return nil }
        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let data = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier),
                       let url = data as? URL { return url.absoluteString }
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let data = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier),
                       let text = data as? String,
                       let match = text.range(of: #"https?://[^\s]+instagram\.com[^\s]*"#, options: .regularExpression) {
                        return String(text[match])
                    }
                }
            }
        }
        return nil
    }

    private func finish(success: Bool, message: String) {
        DispatchQueue.main.async {
            self.spinner.stopAnimating()
            self.spinner.isHidden = true
            self.label.text = message
            DispatchQueue.main.asyncAfter(deadline: .now() + (success ? 0.8 : 1.4)) {
                self.extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
            }
        }
    }
}
