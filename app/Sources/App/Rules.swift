import SwiftUI
import OneVoiceCore

/// Live policy edits: a judge changes a threshold here, and the very next question uses it.
/// Every change goes into `assistant.policy` at once and is saved to Documents/policy.json.
extension AppModel {
    static var policyOverrideURL: URL { docs.appendingPathComponent("policy.json") }

    func updatePolicy(_ edit: (inout Policy) -> Void) {
        var p = policy
        edit(&p)
        objectWillChange.send()
        policy = p
        assistant.policy = p
        var saved = false
        if let d = try? JSONEncoder.pretty.encode(p) { saved = (try? d.write(to: AppModel.policyOverrideURL, options: .atomic)) != nil }
        log(["event": "policy_changed", "cloudBudgetINR": p.cloudBudgetINR, "maxDigitRun": p.maxDigitRun,
             "memoryMatchAction": p.memoryMatchAction, "saved": saved])
    }

    /// Back to the policy.json shipped in the app: deletes the saved override.
    func resetPolicyToBundled() {
        try? FileManager.default.removeItem(at: AppModel.policyOverrideURL)
        objectWillChange.send()
        reloadPolicy()
        log(["event": "policy_changed", "cloudBudgetINR": policy.cloudBudgetINR, "maxDigitRun": policy.maxDigitRun,
             "memoryMatchAction": policy.memoryMatchAction, "reset": true])
    }
}

private extension JSONEncoder {
    static var pretty: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}

struct RulesView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("Cloud budget per chat")
                        Spacer()
                        TextField("₹", value: Binding(get: { m.policy.cloudBudgetINR },
                                                      set: { v in m.updatePolicy { $0.cloudBudgetINR = max(0, v) } }),
                                  format: .number.precision(.fractionLength(2)))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                        Stepper("", value: Binding(get: { m.policy.cloudBudgetINR },
                                                   set: { v in m.updatePolicy { $0.cloudBudgetINR = max(0, (v * 100).rounded() / 100) } }),
                                in: 0...10, step: 0.05)
                            .labelsHidden()
                    }
                    Text(String(format: "Used in this chat: ₹%.3f. At ₹0 every question stays on the phone.", m.totalCost))
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("Cost") }

                Section {
                    Stepper(value: Binding(get: { m.policy.maxDigitRun },
                                           set: { v in m.updatePolicy { $0.maxDigitRun = v } }),
                            in: 0...12) {
                        HStack {
                            Text("Longest digit run sent to the cloud")
                            Spacer()
                            Text("\(m.policy.maxDigitRun)").monospacedDigit().bold()
                        }
                    }
                    Text("A cloud query with a longer run of digits (a PIN, a phone number) is checked first. Years like 2026 are allowed.")
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("Something you told me, in a cloud query", selection: Binding(
                        get: { m.policy.memoryMatchAction == "block" ? "block" : "confirm" },
                        set: { v in m.updatePolicy { $0.memoryMatchAction = v } })) {
                        Text("Ask first").tag("confirm")
                        Text("Block").tag("block")
                    }
                    .pickerStyle(.segmented)
                    Text("When a cloud query contains a value saved in memory: ask before sending, or never send it.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("Privacy") }

                Section {
                    Button("New chat (resets the budget used)") { m.resetChat() }
                    Button("Reset to the app's defaults", role: .destructive) { m.resetPolicyToBundled() }
                } footer: {
                    Text("Changes apply to the next question and are saved to Documents/policy.json.")
                }
            }
            .navigationTitle("Rules")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
