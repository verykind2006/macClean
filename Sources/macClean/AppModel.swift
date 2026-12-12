import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    var disk = DiskInfo.current()
    var machineName = Host.current().localizedName ?? "这台 Mac"

    var rules: [Rule] = []
    var decisions: [Decision] = []
    var rulesDir: String = ""
    var loadError: String?

    var results: [RuleResult] = []
    var findings: [Finding] = []
    var isChecking = false
    var isScanning = false
    var progressDone = 0
    var lastFinished = ""
    var scanFinishedAt: Date?
    var scanSeconds: Double?
    /// 截图模式：每组第一张卡片默认展开
    var snapshotExpandFirst = false
    /// 「零碎文件」一键整理
    let fixer = ClutterFixModel()
    /// 此刻状态：CPU / GPU / 内存 / 磁盘读写
    let monitor = SystemMonitor()

    // MARK: 载入规则

    /// 规则只从 App 包里读（默认规则，随安装包发布）；保留清单从用户目录读（一开始是空的）
    func load() {
        loadError = nil
        guard let res = Bundle.main.resourcePath, FileManager.default.fileExists(atPath: res + "/rules.json") else {
            loadError = "App 包里找不到 rules.json，请用 scripts/build-app.sh 重新打包"
            return
        }
        rulesDir = res
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: res + "/rules.json"))
            rules = try JSONDecoder().decode(RuleFile.self, from: data).rules.filter { OneDriveState.applies($0) }
        } catch {
            loadError = "rules.json 读取失败：\(error)"
            return
        }
        refreshVolumes()
        do { decisions = try DecisionStore.load() }
        catch { loadError = "保留清单读取失败（\(Paths.display(DecisionStore.path))）：\(error)" }
    }

    // MARK: 保留 / 取消保留（写进用户自己的清单）

    func keep(path: String, note: String) {
        let p = DecisionStore.portable(path)
        decisions.removeAll { $0.path.map(Paths.expand) == path }
        decisions.append(Decision(ruleId: nil, path: p, note: note.isEmpty ? "你决定保留" : note, date: DecisionStore.today()))
        selected = selected.filter { !($0 == path || $0.hasPrefix(path + "/")) }
        persistDecisions()
    }

    func keep(rule: Rule, note: String) {
        decisions.removeAll { $0.ruleId == rule.id }
        decisions.append(Decision(ruleId: rule.id, path: nil, note: note.isEmpty ? "你决定保留" : note, date: DecisionStore.today()))
        if let r = results.first(where: { $0.rule.id == rule.id }) { selected.subtract(r.planItems.map(\.id)) }
        persistDecisions()
    }

    func unkeep(path: String) {
        decisions.removeAll { $0.path.map(Paths.expand) == path }
        persistDecisions()
    }

    func unkeep(rule: Rule) {
        decisions.removeAll { $0.ruleId == rule.id }
        persistDecisions()
    }

    /// 存盘，并把新清单套到现有结果上（不用重新扫描）
    private func persistDecisions() {
        do { try DecisionStore.save(decisions) }
        catch { loadError = "保留清单保存失败：\(error)" }
        results = results.map { Scanner.apply(decisions, to: $0) }
        selected = selected.intersection(Set(results.flatMap(\.planItems).map(\.id)).union(pickedDirs.keys))
    }

    // MARK: 扫描（只读）

    func scan() async {
        guard !isScanning else { return }
        load()
        guard loadError == nil else { return }
        isScanning = true
        progressDone = 0
        lastFinished = ""
        results = []
        disk = DiskInfo.current()
        let start = Date()
        let rules = self.rules
        let decisions = self.decisions
        findings = []
        isChecking = true
        // 先排本机硬盘的占用（前十目录）；外接盘只列出来，点了才分析
        mapLocal()
        // 体检和规则扫描同时进行
        let detectorTask = Task.detached(priority: .utility) { Detectors.runAll() }

        await withTaskGroup(of: RuleResult.self) { group in
            var next = 0
            let maxParallel = 6
            func addNext() {
                guard next < rules.count else { return }
                let rule = rules[next]
                next += 1
                group.addTask(priority: .userInitiated) {
                    Scanner.scan(rule, decisions: decisions)
                }
            }
            for _ in 0..<maxParallel { addNext() }
            for await r in group {
                results.append(r)
                progressDone += 1
                lastFinished = r.rule.name
                addNext()
            }
        }

        disk = DiskInfo.current()
        var found = await detectorTask.value
        let dbfs = results.first { $0.rule.id == "onedrive-dbfs" }?.totalSize
        let now = ScanSnapshot(date: Date(), free: disk.free, dbfs: dbfs)
        if let trend = ScanSnapshot.compare(prev: ScanSnapshot.load(), now: now) { found.append(trend) }
        if !CommandLine.arguments.contains("--snapshot") { now.save() }
        findings = found.sorted { $0.severity > $1.severity }
        isChecking = false
        scanSeconds = Date().timeIntervalSince(start)
        scanFinishedAt = Date()
        isScanning = false
    }

    /// 一键整理之后只重跑「零碎文件」和「日志风暴」两项体检
    func refreshClutter() async {
        isChecking = true
        let (clutter, storm) = await Task.detached(priority: .userInitiated) {
            (Detectors.oneDriveClutter(), Detectors.oneDriveLogStorm())
        }.value
        var fs = findings.filter { $0.id != "clutter" && $0.id != "logstorm" }
        fs += [clutter, storm]
        findings = fs.sorted { $0.severity > $1.severity }
        disk = DiskInfo.current()
        isChecking = false
    }

    // MARK: 本机硬盘占用（前十目录）与外接盘

    var localTree: DirTree?
    var localMapping = false
    var localFiles = 0
    var dataVolume: VolumeInfo?
    var systemVolumes: [VolumeInfo] = []
    var externalDisks: [VolumeInfo] = []
    /// 外接盘：点「分析」后才有
    var externalTrees: [String: DirTree] = [:]
    /// 正在分析的外接盘挂载点 / 云盘目录 → 已统计的文件数
    var analyzing: [String: Int] = [:]
    private(set) var localMapTask: Task<Void, Never>?

    func refreshVolumes() {
        dataVolume = Volumes.data()
        systemVolumes = Volumes.systemParts()
        externalDisks = Volumes.external()
    }

    /// 统计本机数据卷（只读，不跨到外接盘，不进云盘目录）
    func mapLocal() {
        guard !localMapping else { return }
        localMapping = true
        localFiles = 0
        refreshVolumes()
        localMapTask = Task {
            let tree = await Task.detached(priority: .userInitiated) {
                DiskMap.walkLocal { n in Task { @MainActor in self.localFiles = n } }
            }.value
            localTree = tree
            dataVolume = Volumes.data()
            localMapping = false
        }
    }

    /// 外接盘：用户点了才分析
    func mapExternal(_ v: VolumeInfo) async {
        guard analyzing[v.mount] == nil else { return }
        analyzing[v.mount] = 0
        let mount = v.mount
        let tree = await Task.detached(priority: .userInitiated) {
            DiskMap.walk(mount, maxDepth: 8) { n in Task { @MainActor in
                if self.analyzing[mount] != nil { self.analyzing[mount] = n } } }
        }.value
        externalTrees[mount] = tree
        analyzing[mount] = nil
        refreshVolumes()
    }

    /// 云盘目录（OneDrive 等）：用户点了才分析，结果补进本机的目录树
    func mapCloud(node i: Int) async {
        guard let tree = localTree, i < tree.nodes.count else { return }
        let path = tree.nodes[i].path
        guard analyzing[path] == nil else { return }
        analyzing[path] = 0
        let depth = max(tree.maxDepth - tree.nodes[i].depth, 1)
        let sub = await Task.detached(priority: .userInitiated) {
            DiskMap.walk(path, maxDepth: depth) { n in Task { @MainActor in
                if self.analyzing[path] != nil { self.analyzing[path] = n } } }
        }.value
        localTree?.graft(sub, at: i)
        analyzing[path] = nil
    }

    /// 规则里在外接盘上的项：用户点了才统计
    func measurePending(_ ruleId: String, paths: [String]? = nil) async {
        guard let r = results.first(where: { $0.rule.id == ruleId }) else { return }
        let todo = r.items.filter { $0.pending && (paths?.contains($0.path) ?? true) && analyzing[$0.path] == nil }
        guard !todo.isEmpty else { return }
        for m in todo { analyzing[m.path] = 0 }
        let rule = r.rule
        let done = await Task.detached(priority: .userInitiated) {
            todo.map { Scanner.measure($0, rule: rule) }
        }.value
        for m in todo { analyzing[m.path] = nil }
        guard let idx = results.firstIndex(where: { $0.rule.id == ruleId }) else { return }
        let byPath = Dictionary(done.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let cur = results[idx]
        let items = cur.items.map { byPath[$0.path] ?? $0 }.sorted { $0.size > $1.size }
        results[idx] = RuleResult(rule: cur.rule, items: items, ruleKeep: cur.ruleKeep)
    }

    // MARK: 汇总

    func results(for level: Level) -> [RuleResult] {
        results.filter { $0.rule.level == level && !$0.isEmpty }
            .sorted { $0.totalSize > $1.totalSize }
    }

    var emptyResults: [RuleResult] {
        results.filter(\.isEmpty).sorted { $0.rule.name < $1.rule.name }
    }

    func cleanable(_ level: Level) -> Int64 {
        results(for: level).reduce(0) { $0 + $1.cleanableSize }
    }

    func total(_ level: Level) -> Int64 {
        results(for: level).reduce(0) { $0 + $1.totalSize }
    }

    var unreadableCount: Int { results.reduce(0) { $0 + $1.unreadable } }

    // MARK: 核对成片（视频工程）

    var verifications: [String: VerifyReport] = [:]
    var verifying: Set<String> = []
    private var oneDriveVideoIndex: [Int64: [String]]?

    func verify(_ path: String) async {
        guard !verifying.contains(path) else { return }
        verifying.insert(path)
        let cached = oneDriveVideoIndex
        let (report, index) = await Task.detached(priority: .userInitiated) {
            let idx = cached ?? Verifier.oneDriveIndex()
            return (Verifier.verify(path, index: idx), idx)
        }.value
        oneDriveVideoIndex = index
        verifications[path] = report
        verifying.remove(path)
    }

    // MARK: 勾选

    var selected: Set<String> = []

    enum CheckState { case on, off, mixed }

    func state(of r: RuleResult) -> CheckState {
        let ids = r.planItems.map(\.id)
        let n = ids.filter(selected.contains).count
        return n == 0 ? .off : (n == ids.count ? .on : .mixed)
    }

    func toggle(_ r: RuleResult) {
        let ids = r.planItems.map(\.id)
        if state(of: r) == .on { selected.subtract(ids) } else { selected.formUnion(ids) }
    }

    func toggle(id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    /// 在「本机硬盘占用」里勾选的目录：实际路径 → 统计到的大小
    var pickedDirs: [String: Int64] = [:]

    func togglePick(_ node: DirNode) {
        let path = DiskMap.realPath(node.path)
        if selected.contains(path) {
            selected.remove(path)
            pickedDirs[path] = nil
        } else {
            // 选了上级，下面已选的就不用再单独删
            for p in pickedDirs.keys where p.hasPrefix(path + "/") { selected.remove(p); pickedDirs[p] = nil }
            selected.insert(path)
            pickedDirs[path] = node.size
        }
    }

    /// 上级目录已经勾选了
    func pickedAncestor(of node: DirNode) -> String? {
        let path = DiskMap.realPath(node.path)
        return pickedDirs.keys.first { selected.contains($0) && path.hasPrefix($0 + "/") }
    }

    var selectedPlan: [PlanItem] {
        let ruleItems = results.flatMap(\.planItems).filter { selected.contains($0.id) }
        let ids = Set(ruleItems.map(\.id))
        let picked = pickedDirs.filter { selected.contains($0.key) && !ids.contains($0.key) }
            .map { PlanItem(id: $0.key, rule: DiskMap.pickRule, path: $0.key, size: $0.value, action: .trash) }
            .sorted { $0.size > $1.size }
        return ruleItems + picked
    }

    var selectedSize: Int64 { selectedPlan.reduce(0) { $0 + $1.size } }

    // MARK: 确认与执行

    enum Stage { case confirm, running, done }
    var stage: Stage?
    var checked: [CheckedItem] = []
    var acknowledged: Set<String> = []
    var runIndex = 0
    var runCurrent = ""
    var report: RunReport?

    static let askAck = "「要核对」的项目我已经核对过，确定要删"

    /// 需要用户逐条勾选确认的话
    var requiredAcks: [String] {
        var out: [String] = []
        for c in checked {
            if case .confirm(let text) = c.check, !out.contains(text) { out.append(text) }
        }
        if checked.contains(where: { $0.item.rule.level == .ask && !$0.check.isBlocked }) {
            out.append(Self.askAck)
        }
        return out
    }

    var runnable: [CheckedItem] { checked.filter { !$0.check.isBlocked } }
    var canExecute: Bool { !runnable.isEmpty && requiredAcks.allSatisfy(acknowledged.contains) }

    func prepareConfirm() {
        // 删除顺序：直接删 → 废纸篓 → 命令
        let order: [CleanAction: Int] = [.delete: 0, .trash: 1, .command: 2, .codexTrim: 3]
        checked = selectedPlan
            .sorted { (order[$0.action] ?? 9, -$0.size) < (order[$1.action] ?? 9, -$1.size) }
            .map { CheckedItem(item: $0, check: Prechecks.check($0)) }
        acknowledged = []
        report = nil
        snapshotsAtConfirm = LocalSnapshots.list().count
        stage = .confirm
    }

    /// 打开确认页时有几个本地快照（确认页据此提醒「删了空间不会马上回来」）
    var snapshotsAtConfirm = 0

    func recheck() {
        checked = checked.map { CheckedItem(item: $0.item, check: Prechecks.check($0.item)) }
    }

    func execute(dryRun: Bool = false) async {
        guard canExecute else { return }
        recheck()   // 确认页可能开了一会儿，执行前再查一次
        let items = checked
        stage = .running
        runIndex = 0
        let before = DiskInfo.current()
        let started = Date()
        let results = await Task.detached(priority: .userInitiated) {
            await Executor.run(items, dryRun: dryRun) { i, title in
                await MainActor.run {
                    self.runIndex = i
                    self.runCurrent = title
                }
            }
        }.value
        // APFS 释放空间有一点延迟，稍等再量
        try? await Task.sleep(for: .seconds(dryRun ? 0 : 2))
        var r = RunReport(results: results, before: before, after: DiskInfo.current(),
                          startedAt: started, dryRun: dryRun)
        r.snapshots = LocalSnapshots.list().count
        r.logPath = RunLog.write(r, machine: machineName)
        report = r
        disk = r.after
        let done = results.filter { $0.outcome.isDone }.map(\.item.id)
        selected.subtract(done)
        for p in done { pickedDirs[p] = nil }
        stage = .done
    }

    func finish() async {
        stage = nil
        checked = []
        if report?.dryRun == false { await scan() }
    }
}
