// The TLDR app only carries the Safari extension. Its window explains how to switch the extension on.
// Test mode (no Safari needed):  TLDR.app/Contents/MacOS/TLDR -tldrTest <url> [-tldrOut <file>]
// loads the page in WebKit, runs the extension's own reader script and the same summariser, and writes the result.
import SwiftUI
import SafariServices
import WebKit

let extensionID = "com.jnaina.tldr.Extension"

@main
struct TLDRApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Window("TLDR", id: "main") { ContentView() }
            .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var tester: PageTester?
    func applicationDidFinishLaunching(_ note: Notification) {
        let d = UserDefaults.standard
        if let url = d.string(forKey: "tldrTest"), let u = URL(string: url) {
            tester = PageTester(url: u, out: d.string(forKey: "tldrOut"))
            tester?.start()
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct ContentView: View {
    @State private var state = "Checking…"
    @State private var model = Summarizer.availability()
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("TLDR for Safari").font(.title2).bold()
            Text("Click the TLDR button in Safari's toolbar to get a short, text-only summary of the article on the page. Articles split over several pages are read in full. The summary is written on this Mac by Apple Intelligence; nothing is sent anywhere.")
                .fixedSize(horizontal: false, vertical: true)
            Label(state, systemImage: state.hasPrefix("On") ? "checkmark.circle.fill" : "exclamationmark.circle")
            if let model { Label(model, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            Text("To switch it on: Safari > Settings > Extensions, tick TLDR. The first time you use it on a site, Safari asks whether TLDR may read that page.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Safari Extension Settings") {
                    SFSafariApplication.showPreferencesForExtension(withIdentifier: extensionID) { _ in }
                }
                Button("Check Again") { check() }
            }
        }
        .padding(22).frame(width: 460)
        .onAppear { check() }
    }
    func check() {
        model = Summarizer.availability()
        SFSafariExtensionManager.getStateOfSafariExtension(withIdentifier: extensionID) { s, err in
            DispatchQueue.main.async {
                if let s { state = s.isEnabled ? "On in Safari" : "Off in Safari: tick TLDR in Safari's Extensions settings" }
                else { state = "Safari has not registered the extension yet (\(err?.localizedDescription ?? "unknown"))" }
            }
        }
    }
}

/// Test mode: the same reader script and summariser as the extension, driven from a hidden web view.
final class PageTester: NSObject, WKNavigationDelegate {
    let url: URL, out: String?
    var web: WKWebView!
    var window: NSWindow!
    init(url: URL, out: String?) { self.url = url; self.out = out }

    func start() {
        let cfg = WKWebViewConfiguration()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 900), configuration: cfg)
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Safari/605.1.15"
        web.navigationDelegate = self
        window = NSWindow(contentRect: web.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = web          // a web view outside a window may not run scripts fully
        window.orderBack(nil)
        web.load(URLRequest(url: url))
        note("loading \(url.absoluteString)")
        // Pages full of adverts may never report "finished": start anyway once the article has had time to arrive.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { self.note("no finish event after 15 s, reading anyway"); self.run() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 240) { self.finish("ERROR: timed out") }
    }

    func note(_ s: String) { FileHandle.standardError.write(("[tldr-test] " + s + "\n").data(using: .utf8)!) }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        note("page finished loading")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.run() }     // let the page's own scripts settle
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish("ERROR: \(error.localizedDescription)") }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish("ERROR: \(error.localizedDescription)") }

    var ran = false
    func run() {
        guard !ran else { return }
        ran = true
        guard let path = Bundle.main.builtInPlugInsURL?.appendingPathComponent("TLDR Extension.appex/Contents/Resources/extract.js"),
              let js = try? String(contentsOf: path, encoding: .utf8) else { finish("ERROR: extract.js not found in the extension"); return }
        let body = js + "\nconst r = await TLDRExtract.collect(document, location.href, {}); return JSON.stringify({title: r.title, pages: r.pages, chars: r.chars, parts: [r.blocks.join('\\n')], blocks: r.blocks.length, others: r.others || 0, debug: (() => { const H = TLDRExtract.mainHeading(document, location.href); const B = H ? TLDRExtract.nextHeadline(document, H, location.href) : null; const d = (h) => h ? h.tagName + ' \"' + h.textContent.replace(/\\s+/g, ' ').trim().slice(0, 50) + '\" class=[' + h.className + '] link=' + ((h.querySelector('a[href]') || h.closest('a[href]') || {getAttribute: () => '-'}).getAttribute('href')) : 'none'; return 'main: ' + d(H) + ' | next: ' + d(B); })()});"
        Task { @MainActor in
            do {
                note("running the reader script")
                let res = try await web.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .defaultClient)
                note("reader script returned")
                guard let s = res as? String, let d = s.data(using: .utf8),
                      let o = try JSONSerialization.jsonObject(with: d) as? [String: Any], let parts = o["parts"] as? [String] else {
                    finish("ERROR: the reader script returned nothing"); return
                }
                let title = o["title"] as? String ?? ""
                var log = "URL: \(url.absoluteString)\nTitle: \(title)\nPages: \(o["pages"] ?? 0) · characters: \(o["chars"] ?? 0) · blocks: \(o["blocks"] ?? 0) · parts: \(parts.count) · other articles ignored: \(o["others"] ?? 0)\nHeadlines: \(o["debug"] ?? "")\n"
                if parts.isEmpty || (o["chars"] as? Int ?? 0) < 400 { finish(log + "ERROR: too little article text found"); return }
                let t0 = Date()
                let text = parts.joined()
                let sections = await Summarizer.split(text)
                log += "sections: \(sections.count) (\(sections.map { String($0.count) }.joined(separator: ", ")) chars)\n"
                var r: [String: Any]
                if sections.count == 1 {
                    r = await Summarizer.handle(["op": "whole", "title": title, "text": sections[0]])
                } else {
                    var notes: [String] = []
                    for (i, p) in sections.enumerated() {
                        let n = await Summarizer.handle(["op": "part", "title": title, "text": p, "index": i + 1, "count": sections.count])
                        if let e = n["error"] as? String { finish(log + "ERROR section \(i + 1): \(e)"); return }
                        notes.append(n["notes"] as? String ?? "")
                        note("section \(i + 1)/\(sections.count) done")
                    }
                    r = await Summarizer.handle(["op": "final", "title": title, "notes": notes])
                }
                let sum = (r["summary"] as? String) ?? "ERROR: \(r["error"] ?? "")"
                log += "total \(Int(Date().timeIntervalSince(t0))) s · \(sum.split(separator: " ").count) words\n---- TLDR ----\n" + sum
                finish(log)
            } catch { finish("ERROR: \(error.localizedDescription)") }
        }
    }

    var done = false
    func finish(_ text: String) {
        guard !done else { return }
        done = true
        if let out { try? text.write(toFile: out, atomically: true, encoding: .utf8) }
        print(text)
        NSApp.terminate(nil)
    }
}
