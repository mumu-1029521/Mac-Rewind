import Foundation

package enum TemporaryDuration: String, CaseIterable, Sendable {
    case tenMinutes = "10 分钟"
    case halfHour = "30 分钟"
    case hour = "1 小时"
    case untilExit = "直到应用退出"
    case demo = "演示 10 秒"

    var interval: Duration? {
        switch self {
        case .tenMinutes: return .seconds(600)
        case .halfHour: return .seconds(1800)
        case .hour: return .seconds(3600)
        case .untilExit: return nil
        case .demo: return .seconds(10)
        }
    }
}

package struct TemporaryRoute: Identifiable, Equatable, Sendable {
    package let id = UUID()
    package let target: ClashTarget
    package let original: String
    package internal(set) var choice: String
    var priorChoice: String?
    package let duration: TemporaryDuration
    package let deadline: ContinuousClock.Instant?
    package var failure: ClashError?

    init(target: ClashTarget, original: String, choice: String, duration: TemporaryDuration) {
        self.target = target
        self.original = original
        self.choice = choice
        self.duration = duration
        deadline = duration.interval.map { ContinuousClock.now.advanced(by: $0) }
    }
}
