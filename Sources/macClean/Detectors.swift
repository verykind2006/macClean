import Foundation

/// 体检：只读，不修改任何东西
enum Severity: Int, Comparable, Sendable {
    case ok, info, warn, bad
    static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
}

struct Finding: Identifiable, Sendable {
    let id: String
    let title: String
    let severity: Severity
    let summary: String
    var details: [String] = []
    var advice: [String] = []
    var revealPath: String? = nil
    var copyCommand: String? = nil
    /// 小卡片上的一句话摘要（关键数字）
    var headline: String = ""
    var symbol: String = "stethoscope"
    /// 小卡片上的短标题；空则用 title
    var short: String = ""
    /// 可以在 App 里一键整理的目标（目前只有「零碎文件」卡片有）
    var fixes: [FixTarget] = []
}

enum Detectors {
    static let oneDriveRoot = Paths.home + "/Library/CloudStorage/OneDrive-个人"
    static let logDir = Paths.home + "/Library/Containers/com.microsoft.OneDrive-mac/Data/Library/Logs/Personal"
    static let heavyDirNames: Set<String> = [".build", ".xcbuild", "node_modules", ".venv", "venv", "DerivedData", "__pycache__", ".next", ".gradle"]

    static func runAll() -> [Finding] {
        // 本地快照每台机器都查；OneDrive 卸载了，日志风暴、零碎文件、变动和本机占用这几项就没有意义
        var out = [localSnapshots()]
        if OneDriveState.installed { out += [oneDriveLogStorm(), oneDriveClutter()] + oneDriveChurnAndUsage() }
        return out
    }

    // MARK: 0. Time Machine 本地快照

    /// 2026-12-09：首次备份时拍的本地快照扣着约 150G（含 OneDrive 搬家删掉的 135G、App 删掉的 53G），
    /// df 前后一点没变，App 却没说为什么。系统给的「可清除」估算也严重偏小，所以这里不报大小。
    static func localSnapshots() -> Finding {
        let snaps = LocalSnapshots.list()
        guard let oldest = snaps.min() else {
            return Finding(id: "snapshots", title: "Time Machine 本地快照", severity: .ok,
                           summary: "没有本地快照：删掉的东西会马上腾出空间。",
                           headline: "没有", symbol: "clock.arrow.circlepath", short: "本地快照")
        }
        var f = Finding(id: "snapshots", title: "Time Machine 本地快照", severity: .warn,
                        summary: "有 \(snaps.count) 个本地快照，最早的拍于 \(Fmt.time(oldest))。拍快照之后删掉的文件，空间仍被快照占着：删东西后可用空间可能不会马上增加。",
                        headline: "\(snaps.count) 个 · 删了不会马上见效", symbol: "clock.arrow.circlepath", short: "本地快照")
        f.details = snaps.sorted().map { "快照：\(LocalSnapshots.name($0))（\(Fmt.time($0))）" }
        f.advice = [
            "Time Machine 通常会在 24 小时内自动清掉旧的本地快照，空间不够时也会先回收它们",
            "正在备份时别删：备份要从快照里读数据，删了会中断",
            "确定不需要了，可以在「终端」里删除（需要管理员密码），删前删后用 df -h / 对比",
        ]
        f.copyCommand = snaps.sorted().map { "sudo tmutil deletelocalsnapshots \(LocalSnapshots.name($0))" }.joined(separator: "\n")
        return f
    }

    // MARK: 1. OneDrive 日志风暴

    static func oneDriveLogStorm() -> Finding {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: logDir) else {
            return Finding(id: "logstorm", title: "OneDrive 日志", severity: .ok, summary: "没有找到 OneDrive 日志目录")
        }
        let window: Double = 10 * 60
        let since = Date().addingTimeInterval(-window)
        var recent = 0, total = 0
        var bytes: Int64 = 0
        for n in names where ["odl", "odlgz", "odlsent", "aodl"].contains((n as NSString).pathExtension) {
            total += 1
            let url = URL(fileURLWithPath: logDir + "/" + n)
            let v = try? url.resourceValues(forKeys: [.creationDateKey, .totalFileAllocatedSizeKey])
            bytes += Int64(v?.totalFileAllocatedSize ?? 0)
            if let c = v?.creationDate, c > since { recent += 1 }
        }
        let perMin = Double(recent) / (window / 60)

        let diag = (try? String(contentsOfFile: logDir + "/SyncDiagnostics.log", encoding: .utf8)) ?? ""
        let upload = number(after: "FilesToUpload = ", in: diag)
        let download = number(after: "FilesToDownload = ", in: diag)
        let diagTime = (try? fm.attributesOfItem(atPath: logDir + "/SyncDiagnostics.log"))?[.modificationDate] as? Date

        var sev = Severity.ok
        if perMin > 10 || (upload ?? 0) > 10_000 { sev = .bad }
        else if perMin > 5 || (upload ?? 0) > 1_000 || bytes > 3 << 30 { sev = .warn }

        var details = [
            "最近 10 分钟新增 \(recent) 个日志，每分钟约 \(String(format: "%.0f", perMin)) 个（正常约 3 个）",
            "日志共 \(total) 个文件，\(Fmt.bytes(bytes))",
        ]
        if let upload {
            details.append("待上传 \(Fmt.count(upload)) 个文件，待下载 \(Fmt.count(download ?? 0)) 个"
                           + (diagTime.map { "（OneDrive \(Fmt.relative($0))报告）" } ?? ""))
        }
        var reasons: [String] = []
        if (upload ?? 0) > 1_000 { reasons.append("待上传队列很长") }
        if perMin > 5 { reasons.append("日志增长很快（每分钟约 \(String(format: "%.0f", perMin)) 个）") }
        if bytes > 3 << 30 { reasons.append("日志已经占了 \(Fmt.bytes(bytes))") }
        let summary = sev == .ok
            ? "日志增长速度正常。"
            : reasons.joined(separator: "，") + "，会持续吃掉磁盘空间。"
        var advice: [String] = []
        if sev != .ok {
            advice = [
                "在 OneDrive 菜单里先「暂停同步」，止住日志增长",
                "看下面「OneDrive 里最近变动最多的目录」，找出大量零碎文件的来源（git 仓库、.build、node_modules）",
                "源头处理掉之后，在「可以删」里勾选「OneDrive 日志」删除旧日志，再恢复同步",
            ]
        }
        return Finding(id: "logstorm", title: "OneDrive 日志风暴", severity: sev, summary: summary,
                       details: details, advice: advice, revealPath: logDir,
                       headline: "每分钟约 \(String(format: "%.0f", perMin)) 个日志" + ((upload ?? 0) > 0 ? " · 待上传 \(Fmt.count(upload!))" : ""),
                       symbol: "doc.text.magnifyingglass", short: "日志风暴")
    }

    static func number(after key: String, in text: String) -> Int? {
        guard let r = text.range(of: key, options: .backwards) else { return nil }
        let digits = text[r.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }

    // MARK: 2. 最近变动最多的目录

    static func oneDriveChurnAndUsage(hours: Double = 6) -> [Finding] {
        let since = Date().addingTimeInterval(-hours * 3600)
        let root = URL(fileURLWithPath: oneDriveRoot)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey, .fileSizeKey, .totalFileAllocatedSizeKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                     options: [], errorHandler: { _, _ in true }) else {
            return [Finding(id: "churn", title: "OneDrive 最近的变动", severity: .ok, summary: "没有找到 OneDrive 目录")]
        }
        struct Usage { var local: Int64 = 0; var logical: Int64 = 0; var files = 0; var dataless = 0 }
        var usage: [String: Usage] = [:]
        var counts: [String: Int] = [:]
        var total = 0, scanned = 0
        let rootLen = root.path.count + 1
        for case let u as URL in e {
            scanned += 1
            guard let v = try? u.resourceValues(forKeys: keys), v.isDirectory != true else { continue }
            let rel = String(u.path.dropFirst(rootLen))
            let parts = rel.split(separator: "/", maxSplits: 3)
            let key = parts.count >= 3 ? parts.prefix(2).joined(separator: "/") : (parts.first.map(String.init) ?? rel)
            var us = usage[key, default: Usage()]
            us.local += Int64(v.totalFileAllocatedSize ?? 0)
            us.logical += Int64(v.fileSize ?? 0)
            us.files += 1
            if Verifier.isDataless(u.path) { us.dataless += 1 }
            usage[key] = us
            guard let m = v.contentModificationDate, m > since else { continue }
            total += 1
            counts[key, default: 0] += 1
        }
        let top = counts.sorted { $0.value > $1.value }.prefix(6)
        let maxCount = top.first?.value ?? 0
        let sev: Severity = maxCount > 10_000 ? .bad : (maxCount > 2_000 ? .warn : .ok)
        var f = Finding(
            id: "churn", title: "OneDrive 里最近变动最多的目录", severity: sev,
            summary: total == 0
                ? "最近 \(Int(hours)) 小时没有文件变动（共检查 \(Fmt.count(scanned)) 项）。"
                : "最近 \(Int(hours)) 小时有 \(Fmt.count(total)) 个文件变动，OneDrive 都要上传一遍。",
            details: top.map { "\($0.key)　\(Fmt.count($0.value)) 个文件" },
            revealPath: top.first.map { oneDriveRoot + "/" + $0.key },
            headline: top.first.map { "\(($0.key as NSString).lastPathComponent) \(Fmt.count($0.value)) 个文件" } ?? "没有变动",
            symbol: "arrow.triangle.2.circlepath", short: "最近变动")
        if sev != .ok {
            f.advice = ["变动特别多的目录，通常是编译产物、依赖目录或 git 仓库；把它们移出 OneDrive，或者整理（git gc）"]
        }

        // 本机占用明细：哪些目录占着本机空间、有没有「释放空间」
        let allLocal = usage.values.reduce(0) { $0 + $1.local }
        let allLogical = usage.values.reduce(0) { $0 + $1.logical }
        let topUsage = usage.sorted { $0.value.local > $1.value.local }.prefix(10)
        let u = Finding(
            id: "onedrive-usage", title: "OneDrive 本机占用明细", severity: .info,
            summary: "OneDrive 里共 \(Fmt.bytes(allLogical))，本机实际占用 \(Fmt.bytes(allLocal))；其余已「释放空间」，只在云端。",
            details: topUsage.map { k, v in
                let freed = v.dataless == 0 ? "没有释放空间"
                    : (v.dataless == v.files ? "已全部释放" : "已释放 \(Fmt.count(v.dataless)) 个")
                return "\(k)　本机 \(Fmt.bytes(v.local)) / 共 \(Fmt.bytes(v.logical))　·　\(Fmt.count(v.files)) 个文件，\(freed)"
            },
            advice: ["不常用、而且已经同步完成的目录，在 Finder 里右键选「释放空间」；暂停同步时不能释放",
                     "释放空间不会删除云端的文件；这里的「已释放」数字可以用来确认释放是否已经生效"],
            revealPath: oneDriveRoot,
            headline: "本机 \(Fmt.bytes(allLocal))",
            symbol: "icloud", short: "本机占用")
        return [f, u]
    }

    // MARK: 3. OneDrive 项目里的零碎文件

    static func oneDriveClutter() -> Finding {
        let fm = FileManager.default
        let projects = oneDriveRoot + "/projects"
        guard let names = try? fm.contentsOfDirectory(atPath: projects) else {
            return Finding(id: "clutter", title: "OneDrive 项目里的零碎文件", severity: .ok, summary: "没有找到 projects 目录")
        }
        var lines: [String] = []
        var worst = Severity.ok
        var fixes: [FixTarget] = []
        var totalFiles = 0
        var firstPath: String?

        for name in names.sorted() where !name.hasPrefix(".") {
            let dir = projects + "/" + name
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { continue }

            // 编译产物和依赖目录
            for child in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where heavyDirNames.contains(child) {
                let n = countFiles(dir + "/" + child)
                totalFiles += n
                if n >= 200 {
                    lines.append("\(name)/\(child)　\(Fmt.count(n)) 个文件")
                    worst = max(worst, n > 5_000 ? .bad : .warn)
                    firstPath = firstPath ?? dir + "/" + child
                    if ClutterFix.trashable[child] != nil {
                        fixes.append(FixTarget(kind: .trashDir, path: dir + "/" + child, label: "\(name)/\(child)", files: n))
                    }
                }
            }

            // git 仓库：松散对象和空对象（只看 .git 是目录的；指针文件说明数据在别处）
            let git = dir + "/.git"
            guard fm.fileExists(atPath: git, isDirectory: &isDir), isDir.boolValue else { continue }
            let (loose, empty) = looseObjects(git + "/objects")
            totalFiles += loose
            if empty > 0 {
                lines.append("\(name)　git 有 \(empty) 个空对象（仓库已损坏，先修复再 gc）")
                worst = .bad
                firstPath = firstPath ?? dir
            } else if loose >= 1_000 {
                lines.append("\(name)　git 松散对象 \(Fmt.count(loose)) 个")
                worst = max(worst, loose > 10_000 ? .bad : .warn)
                fixes.append(FixTarget(kind: .gitGC, path: dir, label: name, files: loose))
                firstPath = firstPath ?? dir
            }
        }

        var f = Finding(
            id: "clutter", title: "OneDrive 项目里的零碎文件", severity: worst,
            summary: lines.isEmpty
                ? "projects 里没有发现大批零碎文件。"
                : "这些零碎文件 OneDrive 要一个个上传，是日志风暴的常见源头。",
            details: lines, revealPath: firstPath,
            headline: lines.isEmpty ? "没有发现"
                : (lines.contains { $0.contains("空对象") } ? "\(lines.count) 处 · 有仓库损坏" : "\(lines.count) 处"),
            symbol: "square.stack.3d.down.right", short: "零碎文件")
        if !lines.isEmpty {
            f.fixes = fixes
            if !fixes.isEmpty {
                f.advice.append("点下面的「一键整理」：App 会先退出 OneDrive（暂停同步），把 git 仓库打包、把你勾选的依赖目录移到废纸篓，再重新打开 OneDrive")
            }
            f.advice.append("依赖目录移走后，用到时重新 npm install / uv sync / swift build / xcodebuild 即可；想根治，就让工具把它们建在 OneDrive 外面")
            if lines.contains(where: { $0.contains("空对象") }) {
                f.advice.append("git 空对象：按「踩过的坑」第 3 条修复（fsck → 找出对应文件 → 重新 hash-object），再 gc")
            }
        }
        return f
    }

    static func countFiles(_ path: String, limit: Int = 200_000) -> Int {
        guard let e = FileManager.default.enumerator(atPath: path) else { return 0 }
        var n = 0
        while e.nextObject() != nil {
            n += 1
            if n >= limit { break }
        }
        return n
    }

    /// objects/xx/yyyy 形式的松散对象数量，以及其中大小为 0 的数量
    static func looseObjects(_ objects: String) -> (Int, Int) {
        let fm = FileManager.default
        var loose = 0, empty = 0
        for d in (try? fm.contentsOfDirectory(atPath: objects)) ?? [] where d.count == 2 {
            for f in (try? fm.contentsOfDirectory(atPath: objects + "/" + d)) ?? [] {
                loose += 1
                if let s = (try? fm.attributesOfItem(atPath: "\(objects)/\(d)/\(f)"))?[.size] as? Int64, s == 0 {
                    empty += 1
                }
            }
        }
        return (loose, empty)
    }
}

/// 和上次扫描比较：可用空间、OneDrive 内部数据库
struct ScanSnapshot: Codable {
    let date: Date
    let free: Int64
    let dbfs: Int64?

    static let key = "lastScanSnapshot"

    static func load() -> ScanSnapshot? {
        guard let d = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(ScanSnapshot.self, from: d)
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    static func compare(prev: ScanSnapshot?, now: ScanSnapshot) -> Finding? {
        guard let prev else { return nil }
        let dFree = now.free - prev.free
        var details = ["可用空间：\(Fmt.bytes(prev.free)) → \(Fmt.bytes(now.free))（\(signed(dFree))）"]
        var sev = Severity.ok
        var advice: [String] = []
        if let a = prev.dbfs, let b = now.dbfs {
            let d = b - a
            details.append("OneDrive 内部数据库：\(Fmt.bytes(a)) → \(Fmt.bytes(b))（\(signed(d))）")
            if d > 5 << 30 {
                sev = .warn
                advice.append("OneDrive 内部数据库涨得很快，通常是在下载或缓存大量文件。不要删它；先看 OneDrive 的同步状态，必要时暂停同步")
            }
        }
        if dFree < -(10 << 30) { sev = max(sev, .warn) }
        return Finding(id: "trend", title: "和上次扫描相比", severity: sev,
                       summary: "上次扫描在 \(Fmt.time(prev.date))，" + (dFree < 0 ? "之后可用空间少了 \(Fmt.bytes(-dFree))。" : "之后可用空间多了 \(Fmt.bytes(dFree))。"),
                       details: details, advice: advice,
                       headline: "可用空间 \(signed(dFree))", symbol: "chart.line.uptrend.xyaxis", short: "和上次比")
    }

    static func signed(_ b: Int64) -> String { (b >= 0 ? "+" : "−") + Fmt.bytes(abs(b)) }
}

/// Time Machine 本地快照（tmutil listlocalsnapshots 不需要管理员权限）
enum LocalSnapshots {
    static func list() -> [Date] {
        let r = Shell.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"])
        return r.status == 0 ? parse(r.output) : []
    }

    /// 从 com.apple.TimeMachine.2026-12-08-232509.local 这样的行里取出时间
    static func parse(_ text: String) -> [Date] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return text.split(separator: "\n").compactMap { line in
            guard let r = line.range(of: #"\d{4}-\d{2}-\d{2}-\d{6}"#, options: .regularExpression) else { return nil }
            return f.date(from: String(line[r]))
        }
    }

    /// tmutil deletelocalsnapshots 要的参数
    static func name(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f.string(from: d)
    }
}
