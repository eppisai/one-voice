import Foundation

// Compiled alongside the real core. No credentials, model server or cloud transport.
private final class NoModel: LocalLLM {
    func complete(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> String {
        fail("Unexpected model call")
    }
}

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("Demo stopped. " + message + "\n").utf8))
    exit(1)
}

@main private struct ContextDemo {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count == 7 else { fail("Run scripts/context-demo.sh") }
        let words = args.suffix(4).map { $0.capitalized }
        guard Set(words).count == 4 else { fail("Choose four different fictional words.") }
        let friend = words[0], mother = words[1], city = words[2], moved = words[3]
        let memory = MemoryStore(url: URL(fileURLWithPath: args[2]))
        var policy = Policy()
        policy.modelSecretCheck = false
        policy.llmFirst = false
        let assistant = Assistant(policy: policy, llm: NoModel(), cloud: nil, vault: InMemoryVault(),
                                  memory: memory, isOnline: { false })
        let english = "Where does my friend's mother live?"
        let hindi = "मेरी दोस्त की माँ कहाँ रहती हैं?"

        func turn(_ text: String, expecting route: RouteKind) async -> Reply {
            let answer = await assistant.handle(text)
            guard answer.route == route, assistant.cloudLog.isEmpty else {
                fail("Unexpected route \(answer.route). Try different fictional names or cities.")
            }
            print("  You   \(text)\n  App   \(answer.text)")
            return answer
        }

        func path(_ query: String, expected: String) -> [MemoryFact] {
            guard case let .answer(value, ids) = ContextGraph.lookup(query, in: memory),
                  value == expected, ids.count == 3, Set(ids).count == 3 else {
                fail("Could not verify the three saved links. Try different fictional names or cities.")
            }
            return ids.map { id in
                guard let fact = memory.active.first(where: { $0.id == id }) else { fail("Missing source fact") }
                return fact
            }
        }

        func show(_ fact: MemoryFact) {
            print("    [\(fact.id.uuidString.prefix(8))]  \(fact.text)")
        }

        func ask(_ query: String, expected: String) async {
            let answer = await turn(query, expecting: .memory)
            guard L.trimEnd(answer.text) == expected,
                  answer.reason == "linked 3 saved facts" else { fail("Unexpected answer or evidence") }
            print("  Saved facts in traversal order")
            path(query, expected: expected).forEach(show)
        }

        switch args[1] {
        case "save":
            print("\n1   Save three fictional facts")
            for fact in ["Remember my friend's name is \(friend).",
                         "Remember \(friend)'s mother's name is \(mother).",
                         "Remember \(mother) lives in \(city)."] {
                _ = await turn(fact, expecting: .memorySave)
            }
        case "read":
            print("\n2   Restart and ask in two languages")
            await ask(english, expected: city)
            await ask(hindi, expected: city)
        case "correct":
            print("\n3   Correct one fact and trace the changed answer")
            let before = path(english, expected: city)
            _ = await turn("Actually \(mother) lives in \(moved).", expecting: .memorySave)
            let after = path(english, expected: moved)
            guard after.prefix(2).map(\.id) == before.prefix(2).map(\.id),
                  !memory.active.contains(where: { $0.id == before[2].id }) else { fail("Correction failed") }
            await ask(english, expected: moved)
        case "delete":
            print("\n4   Delete only the middle link from the local memory store")
            let link = path(english, expected: moved)[1]
            show(link)
            memory.forget([link.id])
        case "verify":
            print("\n5   Restart with two surviving facts")
            guard memory.active.count == 2 else { fail("Unexpected number of remaining facts") }
            memory.active.forEach(show)
            for query in [english, hindi] {
                let answer = await turn(query, expecting: .memory)
                guard ContextGraph.lookup(query, in: memory) == .missing,
                      answer.text == L.dontKnow(answer.lang) else { fail("An incomplete path produced an answer") }
            }
        default: fail("Unknown demo step")
        }
    }
}
