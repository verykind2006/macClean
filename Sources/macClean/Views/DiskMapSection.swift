import SwiftUI

// 版式参考 Ant Design Pro：卡片头（标题 + 右侧操作）→ 统计数值 → 面包屑 → 表格（序号 / 名称 / 占比 / 大小 / 操作）。
// 配色、字号沿用 macClean 自己的高可读性主题。

// MARK: 通用小部件（Ant 风格）

/// Ant 的 Card：标题栏 + 分隔线 + 内容
struct AntCard<Extra: View, Content: View>: View {
    let title: String
    let symbol: String
    var tags: [(String, String, Color)] = []
    @ViewBuilder var extra: () -> Extra
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                Text(title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.ink)
                ForEach(tags.indices, id: \.self) { i in
                    AntTag(text: tags[i].0, symbol: tags[i].1, color: tags[i].2)
                }
                Spacer()
                extra()
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            Rectangle().fill(Theme.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 18) { content() }
                .padding(24)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .card()
    }
}

/// Ant 的 Tag：小圆角方块（不是胶囊），符号 + 文字
struct AntTag: View {
    let text: String
    var symbol: String? = nil
    var color: Color = Theme.neutral

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .semibold)) }
            Text(text).font(.system(size: Theme.small, weight: .medium))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).fill(color.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(color.opacity(0.35), lineWidth: 1))
        .fixedSize()
    }
}

/// Ant 的 Statistic：小标题 + 大数字
struct AntStatistic: View {
    let title: String
    let value: String
    var note: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: Theme.small))
                .foregroundStyle(Theme.ink2)
            Text(value)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.ink)
            if let note {
                Text(note)
                    .font(.system(size: Theme.small))
                    .foregroundStyle(Theme.ink3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Ant 的 Progress（line）：条 + 右侧百分比文字
struct AntProgress: View {
    let fraction: Double
    var color: Color = Theme.primary

    var body: some View {
        HStack(spacing: 10) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line)
                    Capsule().fill(color).frame(width: max(g.size.width * min(max(fraction, 0), 1), fraction > 0 ? 3 : 0))
                }
            }
            .frame(height: 8)
            Text(fraction >= 0.995 ? "100%" : (fraction < 0.01 ? "<1%" : "\(Fmt.int(fraction * 100))%"))
                .font(.system(size: Theme.small, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Theme.ink2)
                .frame(width: 46, alignment: .trailing)
        }
    }
}

/// Ant 表格里的操作链接：主色文字，没有底色
struct LinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: Theme.small + 1, weight: .medium))
            .foregroundStyle(configuration.isPressed ? Theme.primaryPressed : Theme.primary)
            .contentShape(Rectangle())
    }
}

/// Ant 的 Alert：左侧图标，标题 + 说明，右侧可放操作
struct AntAlert<Action: View>: View {
    let symbol: String
    let color: Color
    let title: String
    var text: String? = nil
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(color)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: Theme.body, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                if let text {
                    Text(text)
                        .font(.system(size: Theme.small + 1))
                        .foregroundStyle(Theme.ink2)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            action()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.3), lineWidth: 1))
    }
}

extension AntAlert where Action == EmptyView {
    init(symbol: String, color: Color, title: String, text: String? = nil) {
        self.init(symbol: symbol, color: color, title: title, text: text) { EmptyView() }
    }
}

// MARK: 前十目录表（可逐层点进去）

struct DirTable: View {
    let tree: DirTree
    let rootTitle: String
    /// 云盘目录点「分析」
    var onAnalyze: ((Int) -> Void)? = nil
    /// 本机硬盘：可以勾选目录去删（外接盘只看不删）
    var canPick = false
    @Environment(AppModel.self) private var model
    @State private var trail: [Int]

    init(tree: DirTree, rootTitle: String, onAnalyze: ((Int) -> Void)? = nil, canPick: Bool = false, startAt: String? = nil) {
        self.tree = tree
        self.rootTitle = rootTitle
        self.onAnalyze = onAnalyze
        self.canPick = canPick
        _trail = State(initialValue: startAt.flatMap { tree.trail(to: $0) } ?? [0])
    }

    private var homeTrail: [Int]? { canPick ? tree.trail(to: DiskMap.dataRoot + Paths.home) : nil }

    var body: some View {
        let cur = min(trail.last ?? 0, tree.nodes.count - 1)
        let node = tree.nodes[cur]
        let rows = tree.top(cur, 10)
        let listed = rows.reduce(Int64(0)) { $0 + tree.nodes[$1].size }
        let rest = node.size - listed
        let restCount = node.children.filter { tree.nodes[$0].size > 0 }.count - rows.count

        VStack(alignment: .leading, spacing: 12) {
            breadcrumb
            VStack(spacing: 0) {
                headerRow
                ForEach(Array(rows.enumerated()), id: \.element) { rank, i in
                    DirRow(tree: tree, index: i, rank: rank + 1, parentSize: node.size, canPick: canPick,
                           onEnter: { trail.append(i) }, onAnalyze: onAnalyze)
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
                if rest > 0 {
                    restRow(rest: rest, count: restCount, parentSize: node.size)
                }
                if rows.isEmpty && rest <= 0 {
                    Text("这里是空的")
                        .font(.system(size: Theme.body))
                        .foregroundStyle(Theme.ink2)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
            }
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line, lineWidth: 1))
        }
        .onChange(of: tree.nodes.count) { _, n in trail = trail.filter { $0 < n } .isEmpty ? [0] : trail.filter { $0 < n } }
    }

    private var breadcrumb: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ink2)
            ForEach(Array(trail.enumerated()), id: \.offset) { pos, i in
                if pos > 0 {
                    Text("/").font(.system(size: Theme.body)).foregroundStyle(Theme.ink3)
                }
                let name = pos == 0 ? rootTitle : (tree.nodes[i].path as NSString).lastPathComponent
                if pos == trail.count - 1 {
                    Text(name)
                        .font(.system(size: Theme.body, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                } else {
                    Button(name) { trail = Array(trail.prefix(pos + 1)) }
                        .buttonStyle(LinkButtonStyle())
                }
            }
            Spacer()
            if let home = homeTrail, trail.last != home.last, !(trail.count > home.count && trail.prefix(home.count).elementsEqual(home)) {
                Button { trail = home } label: { Label("直接看家目录 ~", systemImage: "house") }
                    .buttonStyle(LinkButtonStyle())
                    .help("家目录里的东西才可以勾选删除")
            }
            if trail.count > 1 {
                Button { trail.removeLast() } label: { Label("返回上一层", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(LinkButtonStyle())
            }
            Text("本层共 \(Fmt.bytes(tree.nodes[trail.last ?? 0].size))")
                .font(.system(size: Theme.small))
                .monospacedDigit()
                .foregroundStyle(Theme.ink2)
        }
    }

    private var headerRow: some View {
        HStack(spacing: 14) {
            if canPick { Text("选").frame(width: 30) }
            Text("#").frame(width: 30, alignment: .center)
            Text("目录").frame(maxWidth: .infinity, alignment: .leading)
            Text("占本层").frame(width: 210, alignment: .leading)
            Text("大小").frame(width: 96, alignment: .trailing)
            Text("操作").frame(width: 176, alignment: .leading)
        }
        .font(.system(size: Theme.small, weight: .semibold))
        .foregroundStyle(Theme.ink2)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.well)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func restRow(rest: Int64, count: Int, parentSize: Int64) -> some View {
        HStack(spacing: 14) {
            if canPick { Color.clear.frame(width: 30, height: 1) }
            Text("…").frame(width: 30, alignment: .center)
            Text(count > 0 ? "其余 \(Fmt.count(count)) 个目录，以及这一层的文件" : "这一层的文件")
                .font(.system(size: Theme.body))
                .frame(maxWidth: .infinity, alignment: .leading)
            AntProgress(fraction: Double(rest) / Double(max(parentSize, 1)), color: Theme.ink3)
                .frame(width: 210)
            Text(Fmt.bytes(rest))
                .font(.system(size: Theme.body, weight: .semibold))
                .monospacedDigit()
                .frame(width: 96, alignment: .trailing)
            Color.clear.frame(width: 176, height: 1)
        }
        .foregroundStyle(Theme.ink2)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct DirRow: View {
    @Environment(AppModel.self) private var model
    let tree: DirTree
    let index: Int
    let rank: Int
    let parentSize: Int64
    let canPick: Bool
    let onEnter: () -> Void
    let onAnalyze: ((Int) -> Void)?
    @State private var hovered = false

    var body: some View {
        let n = tree.nodes[index]
        let canEnter = !n.children.isEmpty
        HStack(spacing: 14) {
            if canPick {
                let path = DiskMap.realPath(n.path)
                if let up = model.pickedAncestor(of: n) {
                    CheckBox(state: .on, disabledReason: "已经选了上级目录 \(Paths.display(up))") {}
                        .frame(width: 30)
                } else {
                    CheckBox(state: model.selected.contains(path) ? .on : .off,
                             disabledReason: DiskMap.pickBlock(n)) { model.togglePick(n) }
                        .frame(width: 30)
                }
            }
            Text("\(rank)")
                .font(.system(size: Theme.body, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(rank <= 3 ? Theme.primary : Theme.ink2)
                .frame(width: 30, alignment: .center)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text((n.path as NSString).lastPathComponent)
                        .font(.system(size: Theme.body, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if n.skipped { AntTag(text: "云盘目录 · 未统计", symbol: "icloud", color: Theme.keep) }
                    if n.grafted { AntTag(text: "云盘目录", symbol: "icloud", color: Theme.keep) }
                }
                Text(DiskMap.display(n.path))
                    .font(.system(size: Theme.mono, design: .monospaced))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            AntProgress(fraction: Double(n.size) / Double(max(parentSize, 1)))
                .frame(width: 210)
            Text(Fmt.bytes(n.size))
                .font(.system(size: Theme.body, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.ink)
                .frame(width: 96, alignment: .trailing)
            HStack(spacing: 16) {
                if n.skipped, let onAnalyze {
                    if model.analyzing[n.path] != nil {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("分析中").font(.system(size: Theme.small)) }
                    } else {
                        Button { onAnalyze(index) } label: { Label("分析", systemImage: "magnifyingglass") }
                            .buttonStyle(LinkButtonStyle())
                    }
                } else if canEnter {
                    Button(action: onEnter) { Label("进入", systemImage: "chevron.right") }
                        .buttonStyle(LinkButtonStyle())
                }
                Button { Finder.reveal(DiskMap.realPath(n.path)) } label: { Label("显示", systemImage: "arrow.up.forward.app") }
                    .buttonStyle(LinkButtonStyle())
                    .help("在 Finder 中显示")
            }
            .frame(width: 176, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(hovered ? Theme.well : Theme.card)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(count: 2) { if canEnter { onEnter() } }
    }
}

// MARK: 本机硬盘占用

struct LocalUsageSection: View {
    @Environment(AppModel.self) private var model
    var startAt: String? = nil

    var body: some View {
        AntCard(title: "本机硬盘占用", symbol: "internaldrive",
                tags: [("最大的 10 个目录", "list.number", Theme.primary), ("勾选后要你确认才删", "hand.raised", Theme.keep)]) {
            if model.localTree != nil && !model.localMapping {
                Button { model.mapLocal() } label: { Label("重新统计", systemImage: "arrow.clockwise") }
                    .buttonStyle(LinkButtonStyle())
            }
        } content: {
            if let tree = model.localTree, !model.localMapping {
                stats(tree)
                DirTable(tree: tree, rootTitle: "本机硬盘",
                         onAnalyze: { i in Task { await model.mapCloud(node: i) } }, canPick: true, startAt: startAt)
                cloudAlert(tree)
                footnote(tree)
            } else {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("正在统计本机硬盘…　已数过 \(Fmt.count(model.localFiles)) 个文件")
                        .font(.system(size: Theme.body))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink2)
                }
                Text("只在本机硬盘上统计；外接盘和云盘目录不会自动去数。")
                    .font(.system(size: Theme.small))
                    .foregroundStyle(Theme.ink3)
            }
        }
    }

    @ViewBuilder
    private func stats(_ tree: DirTree) -> some View {
        let sys = model.systemVolumes.reduce(Int64(0)) { $0 + $1.used }
        HStack(alignment: .top, spacing: 24) {
            AntStatistic(title: "数据卷已用（你的文件和 App）",
                         value: Fmt.bytes(model.dataVolume?.used ?? 0))
            AntStatistic(title: "逐个目录统计到", value: Fmt.bytes(tree.size),
                         note: "\(Fmt.count(tree.files)) 个文件 · 用时 \(Int(tree.seconds.rounded())) 秒")
            AntStatistic(title: "系统自己占用（不能清理）", value: Fmt.bytes(sys),
                         note: model.systemVolumes.prefix(3).map { "\($0.name) \(Fmt.bytes($0.used))" }.joined(separator: " · "))
        }
    }

    @ViewBuilder
    private func cloudAlert(_ tree: DirTree) -> some View {
        let clouds = tree.skipped.filter { tree.nodes[$0].skipped }
        if !clouds.isEmpty {
            AntAlert(symbol: "icloud", color: Theme.keep,
                     title: "有 \(clouds.count) 个云盘目录没有自动统计",
                     text: clouds.map { DiskMap.display(tree.nodes[$0].path) }.joined(separator: "、")
                        + "。OneDrive、iCloud 云盘这类目录，一列目录就可能让它去云端拉取，所以要你点了才统计。") {
                if clouds.contains(where: { model.analyzing[tree.nodes[$0].path] != nil }) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("分析中").font(.system(size: Theme.small)).foregroundStyle(Theme.ink2)
                    }
                } else {
                    Button { Task { for i in clouds { await model.mapCloud(node: i) } } } label: {
                        Label("分析云盘目录", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }

    private func footnote(_ tree: DirTree) -> some View {
        let used = model.dataVolume?.used ?? 0
        let gap = used - tree.size
        var parts: [String] = []
        if gap > (1 << 30) {
            parts.append("数据卷已用比统计到的多 \(Fmt.bytes(gap))：是没有权限读的目录、本地快照和系统记录占的")
        }
        if tree.unreadable > 0 { parts.append("\(Fmt.count(tree.unreadable)) 个目录没有权限读，没算进去") }
        parts.insert("勾选的目录会移到废纸篓，删前有确认页再查一遍；系统、App、云盘目录和受保护的路径勾不上（锁形图标，鼠标停上去看原因）", at: 0)
        parts.append("同一份 APFS 克隆按完整大小算，所以单个目录可能偏大，删了以后以顶部的「可用」为准")
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(parts, id: \.self) { t in
                Text("· " + t + "。")
                    .font(.system(size: Theme.small))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: 外接盘与网络盘

struct ExternalDisksSection: View {
    @Environment(AppModel.self) private var model
    @State private var open: Set<String> = []
    var initialOpen: String? = nil

    var body: some View {
        if !model.externalDisks.isEmpty {
            AntCard(title: "外接盘与网络盘", symbol: "externaldrive",
                    tags: [("不占本机硬盘", "checkmark.shield", Theme.keep), ("点了才分析", "hand.tap", Theme.neutral)]) {
                Button { model.refreshVolumes() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                    .buttonStyle(LinkButtonStyle())
            } content: {
                Text("这些盘上的东西不占本机硬盘，所以不会自动去数。要看哪块盘里什么最大，就点它的「分析」。")
                    .font(.system(size: Theme.body))
                    .foregroundStyle(Theme.ink2)
                VStack(spacing: 0) {
                    ForEach(Array(model.externalDisks.enumerated()), id: \.element.id) { i, v in
                        if i > 0 { Rectangle().fill(Theme.line).frame(height: 1) }
                        diskRow(v)
                    }
                }
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line, lineWidth: 1))
            }
            .onAppear { if let initialOpen { open.insert(initialOpen) } }
        }
    }

    @ViewBuilder
    private func diskRow(_ v: VolumeInfo) -> some View {
        let tree = model.externalTrees[v.mount]
        let isOpen = open.contains(v.mount) && tree != nil
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: v.isNetwork ? "network" : "externaldrive.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.keep)
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(v.name)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        AntTag(text: v.isNetwork ? "网络盘" : "外接盘", color: Theme.neutral)
                        if tree != nil { AntTag(text: "已分析", symbol: "checkmark", color: Level.safe.color) }
                        else { AntTag(text: "未分析", symbol: "clock", color: Theme.warn) }
                    }
                    Text("已用 \(Fmt.bytes(v.used)) / 共 \(Fmt.bytes(v.total))　·　可用 \(Fmt.bytes(v.free))")
                        .font(.system(size: Theme.small + 1))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink2)
                        .fixedSize()
                }
                .frame(minWidth: 340, alignment: .leading)
                AntProgress(fraction: Double(v.used) / Double(max(v.total, 1)), color: Theme.keep)
                    .frame(maxWidth: 260)
                Spacer(minLength: 12)
                if let n = model.analyzing[v.mount] {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在分析…　\(Fmt.count(n)) 个文件")
                            .font(.system(size: Theme.small))
                            .monospacedDigit()
                            .foregroundStyle(Theme.ink2)
                    }
                } else if tree == nil {
                    Button {
                        open.insert(v.mount)
                        Task { await model.mapExternal(v) }
                    } label: { Label("分析", systemImage: "magnifyingglass") }
                        .buttonStyle(SecondaryButtonStyle())
                } else {
                    HStack(spacing: 16) {
                        Button {
                            if isOpen { open.remove(v.mount) } else { open.insert(v.mount) }
                        } label: { Label(isOpen ? "收起" : "展开", systemImage: isOpen ? "chevron.up" : "chevron.down") }
                            .buttonStyle(LinkButtonStyle())
                        Button { Task { await model.mapExternal(v) } } label: { Label("重新分析", systemImage: "arrow.clockwise") }
                            .buttonStyle(LinkButtonStyle())
                    }
                }
            }
            if isOpen, let tree {
                DirTable(tree: tree, rootTitle: v.name)
                Text("统计到 \(Fmt.bytes(tree.size))，\(Fmt.count(tree.files)) 个文件，用时 \(Int(tree.seconds.rounded())) 秒"
                     + (tree.unreadable > 0 ? "；\(Fmt.count(tree.unreadable)) 个目录没有权限读" : "") + "。")
                    .font(.system(size: Theme.small))
                    .foregroundStyle(Theme.ink2)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }
}
