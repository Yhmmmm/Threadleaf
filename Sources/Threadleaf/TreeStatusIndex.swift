struct TreeStatus: Equatable, Sendable {
    let kind: TreeStatusKind
    let staged: Bool
}

enum TreeStatusKind: String, CaseIterable, Sendable {
    case modified, added, untracked, conflicted, deleted, ignored

    fileprivate var priority: Int {
        switch self {
        case .conflicted: return 5
        case .deleted: return 4
        case .modified: return 3
        case .added: return 2
        case .untracked: return 1
        case .ignored: return 0
        }
    }
}

struct TreeStatusIndex: Sendable {
    private let statuses: [String: TreeStatus]
    private let folders: [String: TreeStatus]

    init(_ changes: [Change]) {
        var files: [String: FileChanges] = [:]
        for change in changes {
            files[change.path, default: FileChanges()].record(change)
        }

        var fileStatuses: [String: TreeStatus] = [:]
        var directories: [String: TreeStatus] = [:]
        for (path, file) in files {
            guard let status = file.status else { continue }
            fileStatuses[path] = status

            let bytes = path.utf8
            for separator in bytes.indices.reversed() where bytes[separator] == UInt8(ascii: "/") {
                let directory = String(decoding: bytes[..<separator], as: UTF8.self)
                if let existing = directories[directory], existing.kind.priority >= status.kind.priority {
                    continue
                }
                directories[directory] = TreeStatus(kind: status.kind, staged: false)
            }
        }

        statuses = fileStatuses
        folders = directories
    }

    subscript(_ path: String, folder folder: Bool = false) -> TreeStatus? {
        guard folder else { return statuses[path] }
        if let summary = folders[path] { return summary }
        // Git records a submodule at its own path. A deleted file can also be replaced by an empty directory.
        guard let direct = statuses[path], direct.kind != .deleted else { return nil }
        return TreeStatus(kind: direct.kind, staged: false)
    }

    private struct FileChanges {
        var stagedCode: String?
        var workingCode: String?
        var untracked = false

        mutating func record(_ change: Change) {
            switch change.code {
            case "?" where !change.staged:
                untracked = true
            case "M", "T", "A", "D", "U":
                if change.staged {
                    stagedCode = change.code
                } else {
                    workingCode = change.code
                }
            default:
                break
            }
        }

        var status: TreeStatus? {
            // ?? 来自独立的 porcelain 记录，不参与 XY 冲突判断。
            switch (stagedCode, workingCode) {
            case ("D", "D"), ("A", "U"), ("U", "D"), ("U", "A"), ("D", "U"), ("A", "A"), ("U", "U"):
                return TreeStatus(kind: .conflicted, staged: false)
            default:
                break
            }

            let kind: TreeStatusKind
            switch workingCode ?? (untracked ? "?" : stagedCode) {
            case "M", "T": kind = .modified
            case "A": kind = .added
            case "D": kind = .deleted
            case "?": kind = .untracked
            default: return nil
            }
            return TreeStatus(kind: kind, staged: stagedCode != nil)
        }
    }
}
