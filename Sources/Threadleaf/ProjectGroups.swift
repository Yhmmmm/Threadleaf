import Foundation

struct ProjectGroups: Codable, Equatable {
    var names: [String]
    var assignments: [String: String]
    var collapsed: Set<String>

    init() {
        names = []
        assignments = [:]
        collapsed = []
    }

    mutating func create(_ name: String) throws {
        let name = try validatedName(name)
        names.append(name)
    }

    mutating func rename(_ name: String, to newName: String) throws {
        let name = trimmedName(name)
        guard let index = names.firstIndex(of: name) else {
            throw NameError.missing
        }

        let updatedName = try validatedName(newName)

        names[index] = updatedName
        assignments = assignments.mapValues { $0 == name ? updatedName : $0 }
        if collapsed.remove(name) != nil {
            collapsed.insert(updatedName)
        }
    }

    mutating func remove(_ name: String) {
        let name = trimmedName(name)
        guard let index = names.firstIndex(of: name) else { return }

        names.remove(at: index)
        assignments = assignments.filter { $0.value != name }
        collapsed.remove(name)
    }

    mutating func move(_ path: String, to name: String?) {
        guard let name else {
            assignments.removeValue(forKey: path)
            return
        }

        let group = trimmedName(name)
        guard names.contains(group) else { return }
        assignments[path] = group
    }

    mutating func toggle(_ name: String) {
        let name = trimmedName(name)
        guard names.contains(name) else { return }

        if collapsed.remove(name) == nil {
            collapsed.insert(name)
        }
    }

    @discardableResult
    mutating func reorder(_ name: String, before target: String?) -> Bool {
        guard let sourceIndex = names.firstIndex(of: name) else { return false }

        guard let target else {
            guard sourceIndex != names.count - 1 else { return false }
            names.append(names.remove(at: sourceIndex))
            return true
        }

        guard target != name, let targetIndex = names.firstIndex(of: target) else { return false }
        let insertionIndex = sourceIndex < targetIndex ? targetIndex - 1 : targetIndex
        guard insertionIndex != sourceIndex else { return false }

        names.insert(names.remove(at: sourceIndex), at: insertionIndex)
        return true
    }

    private func trimmedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func validatedName(_ name: String) throws -> String {
        let name = trimmedName(name)
        guard !name.isEmpty else { throw NameError.empty }
        guard name != "未分组" else { throw NameError.reserved }
        guard !names.contains(name) else { throw NameError.duplicate }
        return name
    }

    private enum NameError: LocalizedError {
        case empty
        case reserved
        case duplicate
        case missing

        var errorDescription: String? {
            switch self {
            case .empty: return "分组名称不能为空。"
            case .reserved: return "“未分组”是保留名称。"
            case .duplicate: return "分组名称已存在。"
            case .missing: return "分组不存在。"
            }
        }
    }
}
