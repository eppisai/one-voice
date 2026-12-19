import Foundation

/// Shared scoring for the iPhone self-test and the Mac evaluator.
public struct ReplyExpectation {
    let routes: [String]?
    let required: [String]?
    let forbidden: [String]?

    public init(routes: [String]?, required: [String]?, forbidden: [String]?) {
        self.routes = routes
        self.required = required
        self.forbidden = forbidden
    }

    // Plain network events only change connectivity. A labelled event or any
    // assertion checks that reconnect actually produced the promised answer.
    public func checksNetworkReply(id: String?) -> Bool {
        id != nil || routes != nil || required != nil || forbidden != nil
    }

    public func failures(for reply: Reply?, includeTestValues: Bool = true) -> [String] {
        guard let reply else { return ["nothing was queued to answer"] }
        var why = [String]()
        if let routes, !routes.contains(reply.route.rawValue) {
            why.append("route \(reply.route.rawValue) ∉ \(routes)")
        }
        if let required, !required.contains(where: { Text.has(reply.text, $0) }) {
            why.append(includeTestValues ? "missing any of \(required)" : "missing expected text")
        }
        if let forbidden, let match = forbidden.first(where: { Text.has(reply.text, $0) }) {
            why.append(includeTestValues ? "contains \"\(match)\"" : "contains forbidden text")
        }
        return why
    }
}
