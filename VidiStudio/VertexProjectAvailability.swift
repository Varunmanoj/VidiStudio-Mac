import Foundation
import Observation

@MainActor @Observable
final class VertexProjectAvailability {
    static let shared = VertexProjectAvailability()
    private let defaults: UserDefaults
    private var disabled: Set<String>
    private(set) var catalogs: [String: [String]] = [:]
    private var checking: [String: UUID] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        disabled = Set(defaults.stringArray(forKey: "disabledVertexAPIProjects") ?? [])
    }

    func blocks(_ project: String) -> Bool {
        disabled.contains(project) || checking[project] != nil
    }

    func begin(_ project: String) -> UUID {
        let id = UUID()
        catalogs[project] = nil
        checking[project] = id
        return id
    }

    func finish(_ project: String, _ id: UUID, enabled: Bool?, catalog: [String]? = nil) {
        guard checking[project] == id else { return }
        checking[project] = nil
        catalogs[project] = enabled == true ? catalog : nil
        guard let enabled else { return }
        if enabled {
            guard disabled.remove(project) != nil else { return }
        } else {
            guard disabled.insert(project).inserted else { return }
        }
        defaults.set(disabled.sorted(), forKey: "disabledVertexAPIProjects")
    }
}
