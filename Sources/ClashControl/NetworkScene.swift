import Foundation

package struct NetworkScene: Identifiable, Codable, Equatable, Sendable {
    package struct Rule: Codable, Equatable, Sendable {
        package let target: ClashTarget
        package var choice: String

        package init(target: ClashTarget, choice: String) {
            self.target = target
            self.choice = choice
        }
    }

    package var id: UUID
    package var name: String
    package var rules: [Rule]

    package init(id: UUID = UUID(), name: String, rules: [Rule]) {
        self.id = id
        self.name = name
        self.rules = rules
    }

    package var valid: Bool {
        func validText(_ text: String, limit: Int) -> Bool {
            text.utf8.count <= limit && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        }
        guard validText(name, limit: 256), (1...64).contains(rules.count) else { return false }
        var ids = Set<String>(), paths = Set<String>()
        return rules.allSatisfy { rule in
            let target = rule.target
            // Decoding a saved target bypasses its failable initializer.
            return ClashTarget(id: target.id, path: target.path) != nil &&
                ids.insert(target.id.lowercased()).inserted && paths.insert(target.path.lowercased()).inserted &&
                validText(rule.choice, limit: 1024) && rule.choice != "GLOBAL" && !rule.choice.hasPrefix("MacRewind-")
        }
    }
}

package struct ScenePlan: Sendable {
    package struct Step: Sendable {
        package let before: ClashSelection
        package let choice: String
        package var requiresChange: Bool { before.current != choice || before.temporary != nil }
    }

    package let name: String
    package let steps: [Step]

    package func remaining(from target: ClashTarget) -> ScenePlan? {
        guard let index = steps.firstIndex(where: { $0.before.target == target }) else { return nil }
        return ScenePlan(name: name, steps: Array(steps[index...]))
    }
}

package struct SceneResult: Sendable {
    package let undo: ScenePlan?
    package let appliedCount: Int
    package let failed: ClashTarget?
    package let error: ClashError?
}

extension ClashController {
    package func previewScene(_ scene: NetworkScene) throws -> ScenePlan {
        guard scene.valid else { throw ClashError.conflict }
        let steps = try scene.rules.map { rule in
            try Task.checkCancellation()
            guard let before = try read(rule.target) else { throw ClashError.missing }
            if let temporary = before.temporary, !before.options.contains(temporary.original) {
                throw ClashError.missing
            }
            guard before.options.contains(rule.choice) else { throw ClashError.conflict }
            return ScenePlan.Step(before: before, choice: rule.choice)
        }
        return ScenePlan(name: scene.name, steps: steps)
    }

    package func applyScene(_ plan: ScenePlan, confirmed: Bool) throws -> SceneResult {
        guard confirmed else { throw ClashError.cancelled }
        // Check the complete preview before the first write, including unchanged rows.
        for step in plan.steps {
            guard step.before.options.contains(step.choice),
                  try read(step.before.target) == step.before else { throw ClashError.conflict }
        }
        var undoSteps = [ScenePlan.Step]()
        var applied = 0
        var failure: (target: ClashTarget, error: ClashError)?
        for step in plan.steps where step.requiresChange {
            do {
                let after = try change(step.before, to: step.choice, confirmed: true)
                applied += 1
                let original = step.before.temporary?.original ?? step.before.current
                if original != step.choice { undoSteps.append(.init(before: after, choice: original)) }
            } catch {
                failure = (step.before.target, error as? ClashError ?? .unverified)
                break
            }
        }
        let undo = undoSteps.isEmpty ? nil : ScenePlan(name: plan.name, steps: undoSteps)
        return SceneResult(undo: undo, appliedCount: applied, failed: failure?.target, error: failure?.error)
    }
}
