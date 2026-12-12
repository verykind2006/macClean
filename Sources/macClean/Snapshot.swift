import SwiftUI
import AppKit

/// 调试用：把界面渲染成 PNG（不需要屏幕录制权限），以及删除功能的自检。
/// 都不会删除用户的任何东西：截图里的执行是「演练」，自检只动它自己建的临时文件。
@MainActor
enum Snapshot {
    static func run(model: AppModel, to path: String) async {
        let base = path.replacingOccurrences(of: ".png", with: "")
        model.monitor.start()
        await model.scan()
        await model.localMapTask?.value
        render(LocalUsageSection().padding(32), model: model, width: 1180, to: base + "-local.png")
        while model.monitor.samples < 4 { try? await Task.sleep(for: .milliseconds(300)) }
        for m in Metric.allCases {
            render(MonitorSection(initialOpen: m).padding(32), model: model, width: 1180, to: base + "-monitor-\(m.rawValue).png")
        }
        model.snapshotExpandFirst = true

        // 勾选：可以删的前 4 条规则 + 要核对里最大的一处
        for r in model.results(for: .safe).prefix(4) { model.toggle(r) }
        if let first = model.results(for: .ask).first?.planItems.first { model.toggle(id: first.id) }

        // 核对成片（只读）
        if let movies = model.results(for: .ask).first(where: { $0.rule.verify != nil }) {
            for it in movies.items.prefix(4) {
                let t = Date()
                await model.verify(it.path)
                let r = model.verifications[it.path]
                print("核对 \(Paths.display(it.path))：\(r?.checks.count ?? 0) 个视频，一致 \(r?.identical ?? 0)，仅大小 \(r?.sizeOnly ?? 0)，仅本地 \(r?.localOnly ?? 0)，用时 \(Int(Date().timeIntervalSince(t))) 秒")
            }
        }
        render(MainContent(), model: model, width: 1180, to: path)
        render(ActionBar().padding(.top, 20), model: model, width: 1180, to: base + "-bar.png")
        render(HealthSection().padding(32), model: model, width: 1180, to: base + "-health.png")
        render(HealthSection(initialOpen: model.findings.first?.id).padding(32), model: model, width: 1180, to: base + "-health-open.png")
        if let clutter = model.findings.first(where: { !$0.fixes.isEmpty }) {
            render(HealthSection(initialOpen: clutter.id).padding(32), model: model, width: 1180, to: base + "-clutter.png")
            let fx = model.fixer
            fx.open(clutter.fixes)
            fx.selected.formUnion(clutter.fixes.filter { fx.blocks[$0.id] == nil }.map(\.id))
            fx.acknowledged = true
            render(ClutterFixSheet(), model: model, width: 860, to: base + "-fix-confirm.png")
            await fx.run(dryRun: true)
            render(ClutterFixSheet(), model: model, width: 860, to: base + "-fix-result.png")
            fx.stage = nil
        }
        if let movies = model.results(for: .ask).first(where: { $0.rule.verify != nil }) {
            render(RuleRow(result: movies, startExpanded: true).padding(32), model: model, width: 1180, to: base + "-movies.png")
        }

        model.prepareConfirm()
        render(RunSheet(), model: model, width: 900, to: base + "-confirm.png")

        model.acknowledged = Set(model.requiredAcks)
        await model.execute(dryRun: true)
        render(RunSheet(), model: model, width: 900, to: base + "-result.png")
        exit(0)
    }

    /// 只渲染磁盘占用两块：本机前十目录 + 外接盘（分析第一块外接盘）。不跑规则扫描。
    static func runDisk(model: AppModel, to path: String) async {
        let base = path.replacingOccurrences(of: ".png", with: "")
        model.mapLocal()
        render(ExternalDisksSection().padding(32), model: model, width: 1180, to: base + "-ext-before.png")
        await model.localMapTask?.value
        if let t = model.localTree {
            print("本机：统计到 \(Fmt.bytes(t.size))，\(t.files) 个文件，\(t.unreadable) 个无权读，用时 \(Int(t.seconds)) 秒；数据卷已用 \(Fmt.bytes(model.dataVolume?.used ?? 0))")
            for i in t.top(0) { print("  \(Fmt.bytes(t.nodes[i].size))\t\(DiskMap.display(t.nodes[i].path))") }
            print("  云盘目录：", t.skipped.map { DiskMap.display(t.nodes[$0].path) })
        }
        render(LocalUsageSection().padding(32), model: model, width: 1180, to: base + "-local.png")
        // 家目录这一层：勾一个能删的（只勾不删），看勾选框、操作栏和确认页
        let homeData = DiskMap.dataRoot + Paths.home
        if let t = model.localTree, let h = t.trail(to: homeData)?.last {
            if let i = t.top(h, 10).first(where: { DiskMap.pickBlock(t.nodes[$0]) == nil }) { model.togglePick(t.nodes[i]) }
            render(LocalUsageSection(startAt: homeData).padding(32), model: model, width: 1180, to: base + "-local-home.png")
            render(ActionBar().padding(.top, 20), model: model, width: 1180, to: base + "-bar.png")
            model.prepareConfirm()
            render(RunSheet(), model: model, width: 900, to: base + "-confirm.png")
            model.stage = nil
        }
        if let pick = CommandLine.arguments.firstIndex(of: "--disk").map({ CommandLine.arguments[$0 + 1] }),
           let v = model.externalDisks.first(where: { $0.name == pick }) {
            await model.mapExternal(v)
            if let t = model.externalTrees[v.mount] { print("\(v.name)：\(Fmt.bytes(t.size))，\(t.files) 个文件，用时 \(Int(t.seconds)) 秒") }
            render(ExternalDisksSection(initialOpen: v.mount).padding(32), model: model, width: 1180, to: base + "-ext.png")
        }
        exit(0)
    }

    /// 只渲染「此刻状态」（不扫描磁盘，几秒就好）
    static func runMonitor(model: AppModel, to path: String) async {
        let base = path.replacingOccurrences(of: ".png", with: "")
        model.monitor.start()
        while model.monitor.samples < 8 { try? await Task.sleep(for: .milliseconds(300)) }
        render(VStack(alignment: .leading, spacing: 26) { PageHeader(); MonitorSection(); DiskHeader() }.padding(32),
               model: model, width: 1180, to: base + "-top.png")
        for m in Metric.allCases {
            render(MonitorSection(initialOpen: m).padding(32), model: model, width: 1180, to: base + "-\(m.rawValue).png")
        }
        exit(0)
    }

    static func render<V: View>(_ v: V, model: AppModel, width: CGFloat, to path: String) {
        let view = v
            .environment(model)
            .environment(\.colorScheme, .light)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .environment(\.snapshotMode, true)
            .frame(width: width)
            .background(Theme.paper)
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }
}

/// 自检：在 ~/Library/Caches/macClean-selftest 里建临时文件，验证删除、废纸篓和各道保护。
@MainActor
enum SelfTest {
    static func run() {
        let fm = FileManager.default
        let dir = Paths.home + "/Library/Caches/macClean-selftest"
        try? fm.removeItem(atPath: dir)
        try? fm.createDirectory(atPath: dir + "/a/b", withIntermediateDirectories: true)
        for f in ["a/b/x.txt", "c.txt"] { fm.createFile(atPath: "\(dir)/\(f)", contents: Data("hi".utf8)) }
        // 「移到废纸篓」会真的进 ~/.Trash：用独特的名字和内容，测完只清掉自己放进去的
        let trashName = "macClean-selftest-d.txt", trashMark = "macClean-selftest"
        fm.createFile(atPath: dir + "/" + trashName, contents: Data(trashMark.utf8))
        let trashDir = Paths.home + "/.Trash"
        let trashBefore = Set((try? fm.contentsOfDirectory(atPath: trashDir)) ?? [])

        let rule = Rule(id: "selftest", name: "自检", level: .safe, category: nil, paths: [], exclude: nil,
                        action: .delete, command: nil, olderThanDays: nil, preconditions: nil, apps: nil,
                        note: nil, regenerates: nil, cloneInflated: nil)
        func item(_ p: String, _ a: CleanAction) -> CheckedItem {
            let pi = PlanItem(id: p, rule: rule, path: p, size: 1, action: a)
            return CheckedItem(item: pi, check: Prechecks.check(pi))
        }
        var ok = true
        func expect(_ name: String, _ cond: Bool) {
            print((cond ? "PASS " : "FAIL ") + name)
            if !cond { ok = false }
        }

        let o1 = Executor.execute(item(dir + "/c.txt", .delete), dryRun: false)
        expect("直接删除文件", o1.isDone && !fm.fileExists(atPath: dir + "/c.txt"))
        let o2 = Executor.execute(item(dir + "/a", .delete), dryRun: false)
        expect("直接删除目录", o2.isDone && !fm.fileExists(atPath: dir + "/a"))
        let o3 = Executor.execute(item(dir + "/" + trashName, .trash), dryRun: false)
        expect("移到废纸篓", o3.isDone && !fm.fileExists(atPath: dir + "/" + trashName))
        let o4 = Executor.execute(item(dir + "/nope.txt", .delete), dryRun: false)
        expect("不存在的路径被跳过", { if case .skipped = o4 { true } else { false } }())

        let blockedPaths = [
            Paths.home + "/Library/CloudStorage/OneDrive-个人/projects/macClean/CLAUDE.md",
            Paths.home + "/OneDrive/projects/macClean/CLAUDE.md",
            Paths.home + "/.ssh",
            Paths.home + "/.claude/CLAUDE.md",
            Paths.home + "/Library/Caches",
            Paths.home + "/Library",
            Paths.home,
            Paths.home + "/Movies",
            Paths.home + "/Library/Caches/../Caches",
            "/Applications/Xcode.app",
            "/etc/hosts",
            Paths.home + "/Library/CloudStorage/OneDrive-个人/projects/kidStory/.git",
        ]
        for p in blockedPaths {
            // 两台机器的目录不完全一样（MacBook 没有 ~/OneDrive），不存在的路径只验证被拒绝
            let existed = fm.fileExists(atPath: p)
            let r = Executor.execute(item(p, .delete), dryRun: false)
            let skipped: Bool = { if case .skipped = r { true } else { false } }()
            expect("拒绝 \(Paths.display(p))：\(Guards.deletionBlock(p) ?? "（没有拒绝！）")",
                   skipped && Guards.deletionBlock(p) != nil && (!existed || fm.fileExists(atPath: p)))
        }
        // OneDrive 装着 / 卸载后：内部数据的保护、规则的显示（只读，不删任何东西）
        let odGroup = Paths.home + "/Library/Group Containers/UBF8T346G9.OneDriveSyncClientSuite"
        if OneDriveState.installed {
            expect("OneDrive 装着：内部数据受保护", Guards.protectionReason(odGroup + "/.Dbfs.x") != nil)
        } else {
            expect("OneDrive 已卸载：残留不再受保护", Guards.protectionReason(odGroup + "/.Dbfs.x") == nil)
            if fm.fileExists(atPath: odGroup) {
                expect("OneDrive 已卸载：残留目录能通过删除前检查", Guards.deletionBlock(odGroup) == nil)
            }
        }
        expect("OneDrive 已卸载：同步目录仍然受保护",
               Guards.protectionReason(Paths.home + "/Library/CloudStorage/OneDrive-个人/a.txt") != nil)
        var onlyIn = rule; onlyIn.onlyWhen = "onedrive-installed"
        var onlyOut = rule; onlyOut.onlyWhen = "onedrive-uninstalled"
        var unknown = rule; unknown.onlyWhen = "什么条件"
        expect("规则适用条件：装着时只显示 OneDrive 那一套",
               OneDriveState.applies(onlyIn, installed: true) && !OneDriveState.applies(onlyOut, installed: true))
        expect("规则适用条件：卸载后只显示残留那一套",
               !OneDriveState.applies(onlyIn, installed: false) && OneDriveState.applies(onlyOut, installed: false))
        expect("规则适用条件：没写条件的都显示、不认识的条件不显示",
               OneDriveState.applies(rule, installed: true) && OneDriveState.applies(rule, installed: false)
               && !OneDriveState.applies(unknown, installed: false))
        if let res = Bundle.main.resourcePath,
           let data = try? Data(contentsOf: URL(fileURLWithPath: res + "/rules.json")),
           let all = try? JSONDecoder().decode(RuleFile.self, from: data).rules {
            let known: Set<String?> = [nil, "onedrive-installed", "onedrive-uninstalled"]
            expect("rules.json：适用条件都认识", all.allSatisfy { known.contains($0.onlyWhen) })
            expect("rules.json：前提条件都有说明",
                   all.flatMap { $0.preconditions ?? [] }.allSatisfy { Precondition.label($0) != $0 })
            let leftover = all.first { $0.id == "onedrive-leftover" }
            expect("rules.json：OneDrive 残留规则删前要再确认已卸载",
                   leftover?.preconditions?.contains("onedrive-uninstalled") == true
                   && leftover?.onlyWhen == "onedrive-uninstalled")
        } else {
            expect("rules.json 能读出来", false)
        }
        if OneDriveState.installedNow() {
            let r = Rule(id: "t", name: "t", level: .safe, category: nil, paths: [], exclude: nil,
                         action: .delete, command: nil, olderThanDays: nil, preconditions: ["onedrive-uninstalled"], apps: nil,
                         note: nil, regenerates: nil, cloneInflated: nil)
            let it = PlanItem(id: odGroup, rule: r, path: odGroup, size: 1, action: .delete)
            expect("OneDrive 装着时残留规则被拦下", Prechecks.check(it).isBlocked)
        }
        // 命令类：用一条无害的命令验证执行和输出
        let cmdRule = Rule(id: "selftest-cmd", name: "自检命令", level: .safe, category: nil, paths: [], exclude: nil,
                           action: .command, command: "echo macClean-ok", olderThanDays: nil, preconditions: nil, apps: nil,
                           note: nil, regenerates: nil, cloneInflated: nil)
        let cmdItem = PlanItem(id: "rule:selftest-cmd", rule: cmdRule, path: nil, size: 0, action: .command)
        let oc = Executor.execute(CheckedItem(item: cmdItem, check: Prechecks.check(cmdItem)), dryRun: false)
        expect("运行命令并取得输出", { if case .done(let n) = oc { n == "macClean-ok" } else { false } }())
        let badRule = Rule(id: "selftest-bad", name: "不存在的命令", level: .safe, category: nil, paths: [], exclude: nil,
                           action: .command, command: "no-such-tool-xyz --clean", olderThanDays: nil, preconditions: nil, apps: nil,
                           note: nil, regenerates: nil, cloneInflated: nil)
        let badItem = PlanItem(id: "rule:selftest-bad", rule: badRule, path: nil, size: 0, action: .command)
        expect("找不到的命令被拦下", Prechecks.check(badItem).isBlocked)
        // 体检解析
        let snaps = LocalSnapshots.parse("Snapshots for disk /:\ncom.apple.TimeMachine.2026-12-08-232509.local\ncom.apple.TimeMachine.2026-12-09-013000.local\n")
        expect("本地快照：解析 tmutil 的输出", snaps.count == 2 && LocalSnapshots.name(snaps[0]) == "2026-12-08-232509")
        expect("本地快照：没有快照时为空", LocalSnapshots.parse("Snapshots for disk /:\n").isEmpty)
        expect("解析 FilesToUpload", Detectors.number(after: "FilesToUpload = ", in: "a\nFilesToUpload = 103390\nb") == 103390)

        // Codex 数据库整理：只在传入的副本上测（--codex-copy <路径>）
        if let i = CommandLine.arguments.firstIndex(of: "--codex-copy"), i + 1 < CommandLine.arguments.count {
            let copy = CommandLine.arguments[i + 1]
            let est = CodexTrim.estimate(copy, days: 7)
            print("估算：\(String(describing: est))")
            let r = CodexTrim.run(copy, days: 7)
            print("执行：\(r)")
            expect("Codex 副本整理成功且完整性通过", r.isDone)
            expect("整理后没有 7 天以前的对话", CodexTrim.estimate(copy, days: 7)?.threads == 0)
        }

        // 保留清单：存取 + 套用（用临时文件，不碰用户的清单）
        let dfile = dir + "/decisions-test.json"
        let ds = [Decision(ruleId: nil, path: "~/Movies/demo", note: "测试", date: "2026-11-16"),
                  Decision(ruleId: "bun-cache", path: nil, note: "整条", date: "2026-11-16")]
        try? DecisionStore.save(ds, to: dfile)
        let back = (try? DecisionStore.load(from: dfile)) ?? []
        expect("保留清单存取", back.count == 2 && back[0].path == "~/Movies/demo")
        expect("保留清单不存在时为空", ((try? DecisionStore.load(from: dir + "/none.json")) ?? [Decision(ruleId: "x", path: nil, note: "", date: nil)]).isEmpty)
        let demo = Paths.home + "/Movies/demo"
        let rr = RuleResult(rule: rule, items: [
            MatchedItem(path: demo, size: 5, modified: nil, unreadable: 0, keep: nil, containsKept: nil, protection: nil),
            MatchedItem(path: demo + "2", size: 7, modified: nil, unreadable: 0, keep: nil, containsKept: nil, protection: nil)],
            ruleKeep: nil)
        let applied = Scanner.apply(back, to: rr)
        expect("保留后该项不能勾选、别的项不受影响", applied.planItems.map(\.path) == [demo + "2"])

        // 零碎文件一键整理：在临时的「projects」里测，不碰 OneDrive
        let proj = dir + "/projects"
        func sh(_ c: String) { _ = Shell.zsh(c) }
        try? fm.createDirectory(atPath: proj + "/web/node_modules/pkg", withIntermediateDirectories: true)
        fm.createFile(atPath: proj + "/web/package.json", contents: Data("{}".utf8))
        fm.createFile(atPath: proj + "/web/node_modules/pkg/index.js", contents: Data("x".utf8))
        try? fm.createDirectory(atPath: proj + "/py/.venv", withIntermediateDirectories: true)       // 没有 pyvenv.cfg
        try? fm.createDirectory(atPath: proj + "/web/src", withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: proj + "/py/node_modules", withDestinationPath: proj + "/web/src")
        fm.createFile(atPath: proj + "/py/package.json", contents: Data("{}".utf8))
        expect("整理：带 package.json 的 node_modules 允许", ClutterFix.trashBlock(proj + "/web/node_modules", root: proj) == nil)
        expect("整理：没有 pyvenv.cfg 的 .venv 拒绝", ClutterFix.trashBlock(proj + "/py/.venv", root: proj) != nil)
        expect("整理：链接形式的 node_modules 拒绝", ClutterFix.trashBlock(proj + "/py/node_modules", root: proj) != nil)
        expect("整理：普通源码目录拒绝", ClutterFix.trashBlock(proj + "/web/src", root: proj) != nil)
        expect("整理：更深一层的 node_modules 拒绝", ClutterFix.trashBlock(proj + "/web/node_modules/pkg", root: proj) != nil)
        expect("整理：真实 OneDrive 里的源码目录拒绝", ClutterFix.trashBlock(ClutterFix.projectsRoot + "/macClean/Sources") != nil)
        expect("整理：项目根目录拒绝", ClutterFix.trashBlock(ClutterFix.projectsRoot + "/macClean") != nil)
        expect("整理：常规删除仍然拒绝 OneDrive 里的 node_modules",
               Guards.deletionBlock(ClutterFix.projectsRoot + "/games/node_modules") != nil)
        try? fm.createDirectory(atPath: proj + "/web/.xcbuild/Build", withIntermediateDirectories: true)
        expect("整理：没有 info.plist 的 .xcbuild 拒绝", ClutterFix.trashBlock(proj + "/web/.xcbuild", root: proj) != nil)
        fm.createFile(atPath: proj + "/web/.xcbuild/info.plist", contents: Data())
        expect("整理：xcodebuild 的 .xcbuild 允许", ClutterFix.trashBlock(proj + "/web/.xcbuild", root: proj) == nil)
        let nm = FixTarget(kind: .trashDir, path: proj + "/web/node_modules", label: "web/node_modules", files: 1)
        let tr = ClutterFix.execute(nm, root: proj)
        expect("整理：node_modules 移到废纸篓", tr.outcome.isDone && !fm.fileExists(atPath: proj + "/web/node_modules")
               && fm.fileExists(atPath: proj + "/web/package.json"))
        // 清掉这两项测试放进废纸篓的东西：只认新出现的、名字和内容都对得上的
        let added = Set((try? fm.contentsOfDirectory(atPath: trashDir)) ?? []).subtracting(trashBefore)
        var leftover = 0
        for n in added {
            let p = trashDir + "/" + n
            let mine = (n.hasPrefix("macClean-selftest-d") && (try? String(contentsOfFile: p, encoding: .utf8)) == trashMark)
                || (n.hasPrefix("node_modules") && (try? String(contentsOfFile: p + "/pkg/index.js", encoding: .utf8)) == "x"
                    && ((try? fm.contentsOfDirectory(atPath: p)) ?? []) == ["pkg"])
            if mine { if (try? fm.removeItem(atPath: p)) == nil { leftover += 1 } }
        }
        expect("自检不在废纸篓里留下测试文件", leftover == 0
               && !Set((try? fm.contentsOfDirectory(atPath: trashDir)) ?? []).contains(where: { $0.hasPrefix("macClean-selftest-d") && !trashBefore.contains($0) }))
        // git：造 30 个松散对象，gc 后应该打包
        sh("cd '\(proj)/web' && git init -q && for i in $(seq 1 30); do echo $i > f$i; done && git add . && git -c user.name=t -c user.email=t@t commit -qm t")
        let (before, _) = Detectors.looseObjects(proj + "/web/.git/objects")
        let gr = ClutterFix.execute(FixTarget(kind: .gitGC, path: proj + "/web", label: "web", files: before), root: proj)
        expect("整理：git gc 打包松散对象（\(before) → \(gr.after ?? -1)）", gr.outcome.isDone && before >= 30 && (gr.after ?? 99) == 0)
        let fsck = Shell.zsh("cd '\(proj)/web' && git fsck --no-progress && git log --oneline | wc -l | tr -d ' '")
        expect("整理：gc 后仓库完好（fsck 通过、提交还在）", fsck.status == 0 && fsck.output.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("1"))
        fm.createFile(atPath: proj + "/web/.git/index.lock", contents: nil)
        expect("整理：有 index.lock 时不 gc", ClutterFix.gcBlock(proj + "/web", root: proj) != nil)
        try? fm.removeItem(atPath: proj + "/web/.git/index.lock")
        let obj = proj + "/web/.git/objects/ab"
        try? fm.createDirectory(atPath: obj, withIntermediateDirectories: true)
        fm.createFile(atPath: obj + "/cdef0123456789012345678901234567890123", contents: Data())
        expect("整理：有空对象时不 gc", ClutterFix.gcBlock(proj + "/web", root: proj)?.contains("空对象") == true)

        // 外接盘：穿过软链接落到别的盘上的，不算本机空间
        expect("外接盘：家目录算本机", Paths.externalVolume(Paths.home) == nil)
        expect("外接盘：同一 APFS 容器的卷（/、Recovery）算本机",
               Paths.externalVolume("/") == nil && Paths.externalVolume("/Volumes/Recovery") == nil)
        try? fm.createSymbolicLink(atPath: dir + "/gone", withDestinationPath: "/Volumes/macClean-no-such-disk/x")
        expect("外接盘：断掉的软链接不报错、算本机", Paths.externalVolume(dir + "/gone") == nil
               && Paths.glob(dir + "/gone/*").isEmpty && Scanner.allocatedSize(of: URL(fileURLWithPath: dir + "/gone")).0 == 0)
        let mixed = RuleResult(rule: rule, items: [
            MatchedItem(path: dir + "/c.txt", size: 5, modified: nil, unreadable: 0, keep: nil, containsKept: nil, protection: nil),
            MatchedItem(path: "/Volumes/ext/x", size: 7, modified: nil, unreadable: 0, keep: nil, containsKept: nil, protection: nil, volume: "ext")],
            ruleKeep: nil)
        expect("外接盘：汇总只算本机、外接盘单列", mixed.totalSize == 5 && mixed.cleanableSize == 5
               && mixed.externalSize == 7 && mixed.externalVolumes == ["ext"] && mixed.keptSize == 0
               && mixed.planItems.localSize == 5 && mixed.planItems.externalSize == 7)
        expect("外接盘：保留后仍记得在哪块盘", Scanner.apply([], to: mixed).items.last?.volume == "ext")
        // 真机上有外接盘时，顺带核对一条真实路径（没有就跳过）
        if let ext = (try? fm.contentsOfDirectory(atPath: "/Volumes"))?.first(where: { Paths.externalVolume("/Volumes/" + $0) != nil }) {
            try? fm.createSymbolicLink(atPath: dir + "/ext", withDestinationPath: "/Volumes/" + ext)
            expect("外接盘：经软链接认出 \(ext)", Paths.externalVolume(dir + "/ext") == ext)
            let extRule = Rule(id: "selftest-ext", name: "自检", level: .safe, category: nil, paths: [dir + "/ext"],
                               exclude: nil, action: .delete, command: nil, olderThanDays: nil, preconditions: nil,
                               apps: nil, note: nil, regenerates: nil, cloneInflated: nil)
            let er = Scanner.scan(extRule, decisions: [])
            expect("外接盘：规则扫描时不自动统计，标成未分析",
                   er.items.count == 1 && er.items[0].pending && er.items[0].size == 0 && er.pendingItems.count == 1)
        }

        // 本机目录统计：大小向上汇总、硬链接只算一次、读不了的目录不把统计弄乱、云盘目录不进去
        let tree = dir + "/tree"
        try? fm.createDirectory(atPath: tree + "/a/deep/er", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: tree + "/b", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: tree + "/locked/x", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: tree + "/cloud", withIntermediateDirectories: true)
        let mb = Data(repeating: 7, count: 1 << 20)
        fm.createFile(atPath: tree + "/a/deep/er/f1", contents: mb)
        fm.createFile(atPath: tree + "/b/f2", contents: mb + mb)
        fm.createFile(atPath: tree + "/cloud/f3", contents: mb)
        try? fm.linkItem(atPath: tree + "/b/f2", toPath: tree + "/b/f2-link")
        chmod(tree + "/locked", 0)
        let t = DiskMap.walk(tree, maxDepth: 2, skip: [tree + "/cloud"])
        chmod(tree + "/locked", 0o755)
        func node(_ p: String) -> DirNode? { t.nodes.first { $0.path == tree + p } }
        let a = node("/a")?.size ?? 0, b = node("/b")?.size ?? 0
        expect("目录统计：深层大小汇总到上级（a ≈ 1 MB）", a >= 1 << 20 && a < 2 << 20)
        expect("目录统计：硬链接只算一次（b ≈ 2 MB）", b >= 2 << 20 && b < 3 << 20)
        expect("目录统计：读不了的目录记一笔，根的大小仍然对", t.unreadable >= 1 && t.size >= a + b && t.size < a + b + (1 << 20))
        expect("目录统计：只记到 maxDepth 层", node("/a/deep") != nil && node("/a/deep/er") == nil)
        expect("目录统计：云盘目录不进去、标成未统计", node("/cloud")?.skipped == true && (node("/cloud")?.size ?? 0) < 1 << 20)
        var g = t
        if let ci = g.nodes.firstIndex(where: { $0.path == tree + "/cloud" }) {
            g.graft(DiskMap.walk(tree + "/cloud", maxDepth: 1), at: ci)
            expect("目录统计：点「分析」后补进来，上级一起变大", g.nodes[ci].grafted && g.size >= t.size + (1 << 20))
        }
        expect("目录统计：面包屑能找到路径", t.trail(to: tree + "/a/deep").map { $0.count } == 3)
        func dn(_ p: String) -> DirNode { DirNode(path: DiskMap.dataRoot + p, size: 1, parent: 0, depth: 1) }
        expect("勾选删除：家目录、~/Library、/Applications、/System 勾不上",
               DiskMap.pickBlock(dn(Paths.home)) != nil && DiskMap.pickBlock(dn(Paths.home + "/Library")) != nil
               && DiskMap.pickBlock(dn("/Applications")) != nil && DiskMap.pickBlock(dn("/System/Library")) != nil)
        expect("勾选删除：OneDrive、iCloud 云盘、.claude 勾不上",
               DiskMap.pickBlock(dn(Paths.home + "/Library/CloudStorage/OneDrive-个人")) != nil
               && DiskMap.pickBlock(dn(Paths.home + "/Library/Mobile Documents")) != nil
               && DiskMap.pickBlock(dn(Paths.home + "/.claude")) != nil)
        expect("勾选删除：家目录里的普通目录可以勾", DiskMap.pickBlock(dn(tree + "/b")) == nil)

        // 演练不删
        fm.createFile(atPath: dir + "/e.txt", contents: Data("hi".utf8))
        let o5 = Executor.execute(item(dir + "/e.txt", .delete), dryRun: true)
        expect("演练模式不删除", o5.isDone && fm.fileExists(atPath: dir + "/e.txt"))

        try? fm.removeItem(atPath: dir)
        print(ok ? "ALL PASS" : "SOME FAILED")
        exit(ok ? 0 : 1)
    }
}
