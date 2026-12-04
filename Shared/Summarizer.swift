// TLDR summariser: Apple's on-device language model (FoundationModels). Nothing leaves the Mac.
// The extension sends the article in pieces, because the model's context is small and one Safari native message
// should not run for minutes:  "part" (summarise one piece)  ->  "final" (combine the notes into the summary).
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
    static let partInstructions = """
    You condense one part of a news or magazine article into notes. Write 3 to 6 short plain-text lines, each a \
    complete factual statement taken from the text: who did or said what, when, where, numbers and names. \
    Use only what the text says. No opinions, no headings, no markdown, no introductions.
    """
    static let finalInstructions = """
    You write a TLDR of an article from notes. Output plain text only, in exactly this shape:
    first a paragraph of 2 to 3 sentences that says what the article is about and its main point;
    then a blank line; then 4 to 7 lines that each start with "- " and state one key fact, name or number.
    Use only the notes. No markdown, no headings, no bold, no closing remarks.
    """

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
    static func session(_ instructions: String) -> LanguageModelSession {
        LanguageModelSession(model: SystemLanguageModel(guardrails: .permissiveContentTransformations), instructions: instructions)
    }

    static func ask(_ instructions: String, _ prompt: String, maxTokens: Int) async throws -> String {
        let r = try await session(instructions).respond(
            to: prompt, options: GenerationOptions(temperature: 0.2, maximumResponseTokens: maxTokens))
        return clean(r.content)
    }

    /// Notes for one piece of the article. A piece that is too long for the model is halved and retried.
    static func part(title: String, text: String, depth: Int = 0) async throws -> String {
        do {
            return try await ask(partInstructions, "Article title: \(title)\n\nText:\n\(text)", maxTokens: 320)
        } catch let e as LanguageModelSession.GenerationError {
            if case .exceededContextWindowSize = e, depth < 3, text.count > 800 {
                let (a, b) = halve(text)
                let x = try await part(title: title, text: a, depth: depth + 1)
                let y = try await part(title: title, text: b, depth: depth + 1)
                return x + "\n" + y
            }
            if case .guardrailViolation = e { return fallback(text) }   // keep going: plain extract of this piece
            if case .refusal = e { return fallback(text) }
            throw TLDRError.failed("The model could not read part of the article (\(e)).")
        }
    }

    /// The final TLDR from the notes. Too many notes are first condensed in groups.
    static func final(title: String, notes: [String], depth: Int = 0) async throws -> String {
        var joined = notes.joined(separator: "\n")
        if joined.count > 7000 && notes.count > 1 && depth < 3 {
            var groups: [String] = [], cur = ""
            for n in notes {
                if cur.count + n.count > 5000, !cur.isEmpty { groups.append(cur); cur = "" }
                cur += n + "\n"
            }
            if !cur.isEmpty { groups.append(cur) }
            var condensed: [String] = []
            for g in groups { condensed.append(try await part(title: title, text: g)) }
            return try await final(title: title, notes: condensed, depth: depth + 1)
        }
        if joined.count > 9000 { joined = String(joined.prefix(9000)) }
        do {
            return try await ask(finalInstructions, "Article title: \(title)\n\nNotes:\n\(joined)", maxTokens: 520)
        } catch let e as LanguageModelSession.GenerationError {
            if case .exceededContextWindowSize = e, notes.count > 1, depth < 3 {
                let mid = notes.count / 2
                let a = try await part(title: title, text: notes[..<mid].joined(separator: "\n"))
                let b = try await part(title: title, text: notes[mid...].joined(separator: "\n"))
                return try await final(title: title, notes: [a, b], depth: depth + 1)
            }
            // Could not write the overview: the notes themselves are still a usable text summary.
            return notes.joined(separator: "\n").split(separator: "\n").prefix(10).map { "- " + $0.trimmingCharacters(in: CharacterSet(charactersIn: "-• ")) }.joined(separator: "\n")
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

    /// Text only: strip markdown the model sometimes adds anyway.
    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        t = t.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var l = String(line)
            while l.hasPrefix("#") { l.removeFirst() }
            if l.hasPrefix("* ") || l.hasPrefix("• ") { l = "- " + l.dropFirst(2) }
            while l.hasPrefix("- - ") || l.hasPrefix("- • ") || l.hasPrefix("- * ") { l = "- " + l.dropFirst(4) }   // doubled bullet marks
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
            case "part":
                guard let text = msg["text"] as? String, !text.isEmpty else { return ["error": "No text to summarise."] }
                return ["notes": try await part(title: title, text: text)]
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
