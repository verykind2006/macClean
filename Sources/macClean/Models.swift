import Foundation

enum Level: String, Codable, CaseIterable, Sendable {
    case safe, ask, never
}

enum CleanAction: String, Codable, Sendable {
    case delete    // 直接删除（能重新生成的东西）
    case trash     // 移到废纸篓（用户文件）
    case command   // 运行工具自带的清理命令
    case finder    // 需要管理员权限：让用户在 Finder 里操作
    case none      // 不提供删除
    case codexTrim = "codex-trim"   // Codex 数据库：删旧对话 + 压缩
}

struct Rule: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let level: Level
    let category: String?
    let paths: [String]
    let exclude: [String]?
    let action: CleanAction
    let command: String?
    let olderThanDays: Double?
    let preconditions: [String]?
    /// 这些应用（bundle id）在运行时不删
    let apps: [String]?
    let note: String?
    let regenerates: Bool?
    let cloneInflated: Bool?
    /// 额外核对，如 "onedrive-copy"：核对视频是否已在 OneDrive
    var verify: String? = nil
    /// 只在某种情况下才适用，如 "onedrive-installed" / "onedrive-uninstalled"；不满足时这条规则不出现
    var onlyWhen: String? = nil
}

struct RuleFile: Codable {
    let version: Int
    let rules: [Rule]
}

struct Decision: Codable, Sendable {
    let ruleId: String?
    let path: String?
    let note: String
    let date: String?
}

struct DecisionFile: Codable {
    let version: Int
    let decisions: [Decision]
}

/// 规则匹配到的一个具体路径
struct MatchedItem: Identifiable, Sendable {
    var id: String { path }
    let path: String
    var size: Int64
    let modified: Date?
    var unreadable: Int
    /// 用户决定保留（整项）
    var keep: Decision?
    /// 这一项里面有用户决定保留的子路径
    var containsKept: Decision?
    /// 代码写死的保护原因（OneDrive、.git 等），有值就绝不会删
    let protection: String?
    /// 额外说明（如 Codex 数据库总大小）
    var info: String? = nil
    /// 实际所在的外接盘名（路径中间经过软链接时会落到别的盘上）；nil = 本机硬盘
    var volume: String? = nil
    /// 在外接盘上、还没统计大小（外接盘不自动分析，要用户点「分析」）
    var pending = false
}

struct RuleResult: Identifiable, Sendable {
    var id: String { rule.id }
    let rule: Rule
    let items: [MatchedItem]
    let ruleKeep: Decision?

    /// 只算本机硬盘上的（外接盘上的不占本机空间，单独算在 externalSize）
    var totalSize: Int64 { items.filter { $0.volume == nil }.reduce(0) { $0 + $1.size } }
    /// 去掉「决定保留」之后，估计能腾出的本机空间
    var cleanableSize: Int64 {
        if ruleKeep != nil { return 0 }
        return items.filter { $0.keep == nil && $0.volume == nil }.reduce(0) { $0 + $1.size }
    }
    /// 实际在外接盘上的大小
    var externalSize: Int64 { items.filter { $0.volume != nil }.reduce(0) { $0 + $1.size } }
    /// 涉及的外接盘名，如 ["fast-01"]
    var externalVolumes: [String] { Array(Set(items.compactMap(\.volume))).sorted() }
    /// 外接盘上还没分析的
    var pendingItems: [MatchedItem] { items.filter(\.pending) }
    var keptSize: Int64 { totalSize - cleanableSize }
    var unreadable: Int { items.reduce(0) { $0 + $1.unreadable } }
    var isEmpty: Bool { items.isEmpty }
}
