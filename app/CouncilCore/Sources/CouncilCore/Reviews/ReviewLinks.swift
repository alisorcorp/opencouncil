import Foundation

/// Parse markup before looking for bare URLs, so a [title](URL) is counted
/// once, link punctuation is preserved, and examples inside code stay examples.
public enum ReviewLinks {
    public static func extract(from text: String) -> [URL] {
        guard text.contains("](") || text.contains("://") || text.contains("]:") else { return [] }
        guard let parsed = try? AttributedString(markdown: text) else { return [] }
        var links: [URL] = []
        var seen = Set<URL>()
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        func append(_ url: URL) {
            let scheme = url.scheme?.lowercased()
            guard scheme == nil || scheme == "file" || scheme == "https" || scheme == "http" else { return }
            if seen.insert(url).inserted { links.append(url) }
        }
        for run in parsed.runs {
            if let url = run.link { append(url); continue }
            if run.inlinePresentationIntent?.contains(.code) == true { continue }
            if run.presentationIntent?.components.contains(where: {
                if case .codeBlock = $0.kind { return true }
                return false
            }) == true { continue }
            let raw = String(parsed[run.range].characters)
            guard raw.contains("://"), let detector else { continue }
            for result in detector.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) {
                if let url = result.url, result.range.location != NSNotFound,
                   (raw as NSString).substring(with: result.range).contains("://") {
                    append(url)
                }
            }
        }
        return links
    }
}
