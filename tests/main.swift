// Command-line check of the summariser: swiftc Shared/Summarizer.swift tests/main.swift ; ./tldr-test <article.txt> [title]
import Foundation
@main struct T {
    static func main() async {
        let a = CommandLine.arguments
        guard a.count > 1, let text = try? String(contentsOfFile: a[1], encoding: .utf8) else { print("usage: tldr-test file [title]"); return }
        let title = a.count > 2 ? a[2] : ""
        // same chunking as the extension: pieces of about 5,000 characters on paragraph boundaries
        var parts: [String] = [], cur = ""
        for p in text.components(separatedBy: "\n") where !p.trimmingCharacters(in: .whitespaces).isEmpty {
            if cur.count + p.count > 5000, !cur.isEmpty { parts.append(cur); cur = "" }
            cur += p + "\n"
        }
        if !cur.isEmpty { parts.append(cur) }
        let t0 = Date(); var notes: [String] = []
        for (i, p) in parts.enumerated() {
            let r = await Summarizer.handle(["op": "part", "title": title, "text": p])
            if let e = r["error"] { print("ERROR part \(i):", e); return }
            notes.append(r["notes"] as! String)
            print("part \(i + 1)/\(parts.count) (\(p.count) chars) -> \((r["notes"] as! String).count) chars, \(Int(Date().timeIntervalSince(t0))) s")
        }
        let r = await Summarizer.handle(["op": "final", "title": title, "notes": notes])
        print("---- TLDR (\(Int(Date().timeIntervalSince(t0))) s total)\n" + ((r["summary"] as? String) ?? "ERROR: \(r["error"] ?? "")"))
    }
}
