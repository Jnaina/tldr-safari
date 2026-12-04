// TLDR summariser: Apple's on-device language model (FoundationModels). Nothing leaves the Mac.
// The model reads about 5,000 words at once (8,192 tokens), so most articles are summarised in one go ("whole").
// A longer one is cut into sections ("split"), each gets prose notes ("part"), and the summary is written from the
// notes ("final"); the extension drives those steps one message at a time so no single message runs for minutes.
import Foundation
import FoundationModels

enum TLDRError: Error, CustomStringConvertible {
    case unavailable(String)
    case failed(String)
    var description: String {
        switch self {
        case .unavailable(let s): return s
        case .failed(let s): return s
        }
    }
}

struct Summarizer {
    // The summary is prose, not a list: the thesis first, then the points that carry it (4 Dec 2026; the earlier
    // "overview + bullet points" shape listed facts without explaining what the article was saying).
    static let system = "You write clear, accurate summaries of articles for a reader who has not read them."
    static let rules = """
    Summarise the article below as plain prose in 2 to 4 short paragraphs, about 150 to 250 words.     No bullet points, no lists, no headings, no markdown.

    First paragraph: state the article's main thesis or central news in one or two sentences: what it argues or     reports, and why it matters. Following paragraphs: explain the main points that support or develop that thesis,     most important first, with the key facts, names, numbers and the substance of important quotes, and show how     each point connects to the thesis. Last sentences: the outcome, the implication, or what happens next, if the     article says so.

    Write it as the news itself, not as a description of the article: never begin with "The article" or \
    "This article", and do not write phrases like "the main support for the thesis". Use only what the article \
    says: no opinion, no outside knowledge, and no closing remark or conclusion of your own. Ignore stray fragments \
    that are not part of the article (menus, promotions, captions, newsletter sign-ups).
    """
    static let notesRules = """
    This is one section of a long article. Write notes on it as plain prose, about 150 words: what this section     argues or reports and why, with its key facts, names and numbers. No bullet points, no headings.     Use only what the text says.
    """
    static let reserve = 900            // tokens kept free for the instructions' overhead and the reply

    static func availability() -> String? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return "This Mac cannot run Apple Intelligence, which TLDR uses to write summaries."
            case .appleIntelligenceNotEnabled: return "Apple Intelligence is switched off. Turn it on in System Settings > Apple Intelligence & Siri."
            case .modelNotReady: return "The Apple Intelligence model is still downloading. Try again in a few minutes."
            @unknown default: return "The Apple Intelligence model is not available right now."
            }
        }
    }

    // Summarising is a content transformation, so the permissive guardrails apply (news often covers crime, war, etc.).
    static let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
    static func session() -> LanguageModelSession { LanguageModelSession(model: model, instructions: system) }

    static func ask(_ prompt: String, maxTokens: Int) async throws -> String {
        let r = try await session().respond(to: prompt, options: GenerationOptions(temperature: 0.2, maximumResponseTokens: maxTokens))
        return clean(r.content)
    }

    static func tokens(_ text: String) async -> Int {
        if #available(macOS 26.4, *), let n = try? await model.tokenCount(for: text) { return n }
        return text.count / 3      // a cautious guess where the model cannot count (English prose is nearer 4-5 per token)
    }
    static var contextSize: Int {
        if #available(macOS 26.4, *) { return model.contextSize }
        return 4096
    }

    /// The article cut into as few sections as the model can read: one, if the whole text fits (it has room for
    /// about 7,000 tokens, roughly 5,000 words). Sections are cut between paragraphs and kept about the same size.
    static func split(_ text: String) async -> [String] {
        let budget = max(1500, contextSize - reserve - (await tokens(rules)))
        let total = await tokens(text)
        if total <= budget { return [text] }
        let n = Int((Double(total) / Double(budget)).rounded(.up))
        let target = text.count / n + 1
        var out: [String] = [], cur = ""
        for p in text.components(separatedBy: "\n") where !p.isEmpty {
            if cur.count + p.count > target, !cur.isEmpty, out.count < n - 1 { out.append(cur); cur = "" }
            cur += p + "\n"
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// The summary straight from the whole article (the usual case).
    static func whole(title: String, text: String) async throws -> String {
        do {
            return try await ask("\(rules)\n\nArticle title: \(title)\n\nArticle:\n\(text)", maxTokens: 600)
        } catch let e as LanguageModelSession.GenerationError {
            if case .exceededContextWindowSize = e, text.count > 2000 {       // the count was off: do it in two sections
                let (a, b) = halve(text)
                let n1 = try await part(title: title, text: a, index: 1, of: 2)
                let n2 = try await part(title: title, text: b, index: 2, of: 2)
                return try await final(title: title, notes: [n1, n2])
            }
            throw TLDRError.failed(explain(e))
        }
    }

    /// Notes for one section of a long article. A section that is too long for the model is halved and retried.
    static func part(title: String, text: String, index: Int, of count: Int, depth: Int = 0) async throws -> String {
        do {
            return try await ask("\(notesRules)\n\nArticle title: \(title)\n\nSection \(index) of \(count):\n\(text)", maxTokens: 380)
        } catch let e as LanguageModelSession.GenerationError {
            if case .exceededContextWindowSize = e, depth < 3, text.count > 800 {
                let (a, b) = halve(text)
                let x = try await part(title: title, text: a, index: index, of: count, depth: depth + 1)
                let y = try await part(title: title, text: b, index: index, of: count, depth: depth + 1)
                return x + "\n" + y
            }
            if case .guardrailViolation = e { return fallback(text) }   // keep going: plain extract of this section
            if case .refusal = e { return fallback(text) }
            throw TLDRError.failed(explain(e))
        }
    }

    /// The summary from the section notes of a long article.
    static func final(title: String, notes: [String], depth: Int = 0) async throws -> String {
        let joined = notes.enumerated().map { "Section \($0.offset + 1):\n\($0.element)" }.joined(separator: "\n\n")
        let budget = contextSize - reserve - (await tokens(rules))
        if await tokens(joined) > budget, notes.count > 2, depth < 3 {          // too many notes: condense them in halves first
            let mid = notes.count / 2
            let a = try await part(title: title, text: notes[..<mid].joined(separator: "\n\n"), index: 1, of: 2)
            let b = try await part(title: title, text: notes[mid...].joined(separator: "\n\n"), index: 2, of: 2)
            return try await final(title: title, notes: [a, b], depth: depth + 1)
        }
        do {
            return try await ask("\(rules)\n\nArticle title: \(title)\n\nThe article is long; these are notes on its sections, in order:\n\n\(joined)", maxTokens: 600)
        } catch let e as LanguageModelSession.GenerationError {
            if case .exceededContextWindowSize = e, notes.count > 1, depth < 3 {
                let mid = notes.count / 2
                let a = try await part(title: title, text: notes[..<mid].joined(separator: "\n\n"), index: 1, of: 2)
                let b = try await part(title: title, text: notes[mid...].joined(separator: "\n\n"), index: 2, of: 2)
                return try await final(title: title, notes: [a, b], depth: depth + 1)
            }
            return notes.joined(separator: "\n\n")       // the notes themselves are still a usable prose summary
        }
    }

    static func explain(_ e: LanguageModelSession.GenerationError) -> String {
        switch e {
        case .guardrailViolation, .refusal: return "Apple Intelligence declined to summarise this article."
        case .unsupportedLanguageOrLocale: return "Apple Intelligence does not support this article's language."
        case .rateLimited, .concurrentRequests: return "Apple Intelligence is busy. Try again in a moment."
        default: return "The summary could not be written (\(e))."
        }
    }

    static func halve(_ t: String) -> (String, String) {
        let mid = t.index(t.startIndex, offsetBy: t.count / 2)
        let cut = t[mid...].firstIndex(where: { $0 == "\n" || $0 == "." }).map { t.index(after: $0) } ?? mid
        return (String(t[..<cut]), String(t[cut...]))
    }

    /// First sentences of a piece, for the rare piece the model declines to process.
    static func fallback(_ text: String) -> String {
        let sentences = text.replacingOccurrences(of: "\n", with: " ").components(separatedBy: ". ")
        return sentences.prefix(3).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ". ") + "."
    }

    /// Text only: strip markdown and list marks the model sometimes adds anyway.
    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        t = t.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var l = line.trimmingCharacters(in: .whitespaces)
            while l.hasPrefix("#") { l.removeFirst() }
            var again = true
            while again {
                again = false
                for mark in ["- ", "* ", "• "] where l.hasPrefix(mark) { l = String(l.dropFirst(2)); again = true }
            }
            return l.trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n")
        while t.contains("\n\n\n") { t = t.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One request from the extension. Always returns a dictionary; "error" is set when something went wrong.
    static func handle(_ msg: [String: Any]) async -> [String: Any] {
        if let why = availability() { return ["error": why] }
        let title = (msg["title"] as? String) ?? ""
        do {
            switch msg["op"] as? String {
            case "ping": return ["ok": true]
            case "split":       // how the article should be sent: one section if it fits the model, else several
                guard let text = msg["text"] as? String, !text.isEmpty else { return ["error": "No text to summarise."] }
                return ["sections": await split(text)]
            case "whole":
                guard let text = msg["text"] as? String, !text.isEmpty else { return ["error": "No text to summarise."] }
                return ["summary": try await whole(title: title, text: text)]
            case "part":
                guard let text = msg["text"] as? String, !text.isEmpty else { return ["error": "No text to summarise."] }
                return ["notes": try await part(title: title, text: text, index: (msg["index"] as? Int) ?? 1, of: (msg["count"] as? Int) ?? 1)]
            case "final":
                guard let notes = msg["notes"] as? [String], !notes.isEmpty else { return ["error": "No notes to combine."] }
                return ["summary": try await final(title: title, notes: notes)]
            default: return ["error": "Unknown request."]
            }
        } catch let e as TLDRError {
            return ["error": e.description]
        } catch {
            return ["error": "The summary could not be written (\(error.localizedDescription))."]
        }
    }
}
