import Foundation
import Darwin

/// 目录树里的一个目录（只记到 maxDepth 层，更深的大小汇总到这一层）
struct DirNode: Sendable {
    let path: String
    var size: Int64
    var children: [Int] = []
    let parent: Int          // 根是 -1
    let depth: Int           // 相对整棵树的根
    /// 云盘目录：没有自动往里统计（点「分析」才统计）
    var skipped = false
    /// 已经点过「分析」并补进来了
    var grafted = false
}

/// 一次只读统计的结果。nodes[0] 是根。
struct DirTree: Sendable {
    var nodes: [DirNode]
    var files = 0
    var unreadable = 0
    var seconds = 0.0
    let maxDepth: Int

    var size: Int64 { nodes.first?.size ?? 0 }

    /// 子目录按大小排前 n 个（大小为 0 的不列）
    func top(_ i: Int, _ n: Int = 10) -> [Int] {
        Array(nodes[i].children.filter { nodes[$0].size > 0 }
            .sorted { nodes[$0].size > nodes[$1].size }.prefix(n))
    }

    /// 从根到某个路径的下标链（面包屑用）；树里没有这个目录时返回 nil
    func trail(to path: String) -> [Int]? {
        var out = [0], cur = 0
        while nodes[cur].path != path {
            guard let next = nodes[cur].children.first(where: { path == nodes[$0].path || path.hasPrefix(nodes[$0].path + "/") })
            else { return nil }
            out.append(next); cur = next
        }
        return out
    }

    /// 没有自动统计的云盘目录
    var skipped: [Int] { nodes.indices.filter { nodes[$0].skipped || nodes[$0].grafted } }

    /// 把单独分析出来的子树接到第 i 个节点上，并把多出来的大小加到所有上级
    mutating func graft(_ sub: DirTree, at i: Int) {
        guard let subRoot = sub.nodes.first else { return }
        let offset = nodes.count - 1          // sub 的 0 号对应现有的 i
        func map(_ k: Int) -> Int { k == 0 ? i : k + offset }
        for (k, n) in sub.nodes.enumerated() where k > 0 {
            nodes.append(DirNode(path: n.path, size: n.size, children: n.children.map(map),
                                 parent: map(n.parent), depth: n.depth + nodes[i].depth))
        }
        let delta = subRoot.size - nodes[i].size
        nodes[i].children = subRoot.children.map(map)
        nodes[i].skipped = false
        nodes[i].grafted = true
        var p = i
        while p >= 0 { nodes[p].size += delta; p = nodes[p].parent }
        files += sub.files
        unreadable += sub.unreadable
    }
}

enum DiskMap {
    /// 「本机硬盘占用」里勾选删除时用的规则：移到废纸篓，按「要核对」处理（确认页要再勾一次）
    static let pickRule = Rule(
        id: "picked-dir", name: "你在「本机硬盘占用」里选的目录", level: .ask, category: nil, paths: [],
        exclude: nil, action: .trash, command: nil, olderThanDays: nil, preconditions: ["app-not-running"],
        apps: nil, note: nil, regenerates: nil, cloneInflated: nil)

    /// 这个目录为什么不能勾选；nil = 可以勾选（执行前确认页还会再查一遍）
    static func pickBlock(_ node: DirNode) -> String? {
        if node.skipped || node.grafted { return "云盘目录：请在 Finder 里操作，删了可能连云端一起删" }
        let path = realPath(node.path)
        if path.hasPrefix(Paths.home + "/Library/Mobile Documents") { return "iCloud 云盘：请在 Finder 里操作" }
        if path.hasPrefix(Paths.home + "/Library/CloudStorage/") { return "云盘目录：请在 Finder 里操作" }
        if let r = Guards.deletionBlock(path) {
            return r.hasPrefix("不在允许") ? "只能删家目录里的东西；系统和 App 目录请在 Finder 里处理" : r
        }
        return nil
    }

    /// 本机数据卷：你的文件、App、缓存都在这里（/Users、/Applications 等都映射到这下面）
    static let dataRoot = "/System/Volumes/Data"

    /// 显示用：去掉 /System/Volumes/Data 前缀，家目录写成 ~
    static func display(_ path: String) -> String {
        Paths.display(realPath(path))
    }

    /// /System/Volumes/Data/Users/x → /Users/x（Finder 里打开也用这个）
    static func realPath(_ path: String) -> String {
        if path == dataRoot { return "/" }
        if path.hasPrefix(dataRoot + "/") { return String(path.dropFirst(dataRoot.count)) }
        return path
    }

    /// 云盘目录（OneDrive、Google Drive、Dropbox、iCloud 云盘等）。
    /// 这些是 File Provider 管的：往里列目录可能让它去云端拉目录，所以整盘统计时不进去，点「分析」才统计。
    static func cloudDirs() -> [String] {
        var out = Paths.glob(Paths.home + "/Library/CloudStorage/*")
        let icloud = Paths.home + "/Library/Mobile Documents"
        if FileManager.default.fileExists(atPath: icloud) { out.append(icloud) }
        return out
    }

    /// 统计本机数据卷（只在本机硬盘上走，不跨到外接盘；云盘目录不进去）
    static func walkLocal(progress: @escaping @Sendable (Int) -> Void) -> DirTree {
        let skip = Set(cloudDirs().map { dataRoot + $0 })
        return walk(dataRoot, maxDepth: 10, skip: skip, progress: progress)
    }

    /// 只读遍历：不跟随软链接、不跨卷（FTS_XDEV），按实际分配的块统计；硬链接只算一次。
    static func walk(_ root: String, maxDepth: Int, skip: Set<String> = [],
                     progress: @escaping @Sendable (Int) -> Void = { _ in }) -> DirTree {
        let start = Date()
        var nodes: [DirNode] = []
        var files = 0, unreadable = 0
        // 每层一个累加器：(大小, 节点下标；超过 maxDepth 的为 -1)
        var stack: [(size: Int64, node: Int)] = []
        var seenLinks = Set<UInt64>()

        let cpath = strdup(root)
        defer { free(cpath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cpath, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else {
            return DirTree(nodes: [DirNode(path: root, size: 0, parent: -1, depth: 0)], unreadable: 1, maxDepth: maxDepth)
        }
        defer { fts_close(fts) }

        func blocks(_ e: UnsafeMutablePointer<FTSENT>) -> Int64 {
            guard let st = e.pointee.fts_statp else { return 0 }
            return Int64(st.pointee.st_blocks) * 512
        }

        while let e = fts_read(fts) {
            let info = Int32(e.pointee.fts_info)
            let level = Int(e.pointee.fts_level)
            switch info {
            case FTS_D:
                var idx = -1
                if level <= maxDepth {
                    idx = nodes.count
                    let parent = stack.last?.node ?? -1
                    let path = String(cString: e.pointee.fts_path)
                    nodes.append(DirNode(path: path, size: 0, parent: parent, depth: level))
                    if parent >= 0 { nodes[parent].children.append(idx) }
                    if skip.contains(path) {
                        nodes[idx].skipped = true
                        fts_set(fts, e, FTS_SKIP)   // 之后会收到这个目录的 FTS_DP
                    }
                }
                stack.append((blocks(e), idx))
            case _ where info == FTS_DP || ((info == FTS_DNR || info == FTS_ERR) && stack.count == level + 1):
                // 目录的「离开」。读不了的目录：先收到 FTS_D，下一次同一个目录变成 FTS_DNR / FTS_ERR 返回，
                // 之后不会再有 FTS_DP，所以这里也要出栈
                if info != FTS_DP { unreadable += 1 }
                let top = stack.removeLast()
                if top.node >= 0 { nodes[top.node].size = top.size }
                if !stack.isEmpty { stack[stack.count - 1].size += top.size }
            case FTS_DNR, FTS_ERR, FTS_NS:
                unreadable += 1
            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                if let st = e.pointee.fts_statp?.pointee,
                   st.st_nlink > 1, (st.st_mode & S_IFMT) == S_IFREG,
                   !seenLinks.insert(UInt64(st.st_ino)).inserted { continue }
                if !stack.isEmpty { stack[stack.count - 1].size += blocks(e) }
                files += 1
                if files % 20_000 == 0 { progress(files) }
            default:
                break   // FTS_DC（目录循环）、FTS_DOT
            }
        }
        if nodes.isEmpty { nodes = [DirNode(path: root, size: 0, parent: -1, depth: 0)] }
        return DirTree(nodes: nodes, files: files, unreadable: unreadable,
                       seconds: Date().timeIntervalSince(start), maxDepth: maxDepth)
    }
}

/// 一个已挂载的卷
struct VolumeInfo: Identifiable, Sendable {
    var id: String { mount }
    let name: String
    let mount: String
    let total: Int64
    let free: Int64
    let used: Int64
    let isNetwork: Bool
}

enum Volumes {
    private static func mounts() -> [(statfs, String, String)] {
        var buf: UnsafeMutablePointer<statfs>?
        let n = getmntinfo(&buf, MNT_NOWAIT)
        guard n > 0, let buf else { return [] }
        func str<T>(_ t: T) -> String {
            withUnsafeBytes(of: t) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        }
        var seen = Set<String>()
        var out: [(statfs, String, String)] = []
        for i in 0..<Int(n) {
            let s = buf[i]
            let dev = str(s.f_mntfromname), mount = str(s.f_mntonname)
            if !seen.insert(dev + "|" + mount).inserted { continue }
            out.append((s, dev, mount))
        }
        return out
    }

    /// 这个卷自己用了多少（和 df 的「Used」一致）。APFS 同一容器里的卷共用空间，
    /// statfs 的 blocks − free 是整个容器的已用，不能拿来当单个卷的。
    static func spaceUsed(_ mount: String) -> Int64? {
        var al = attrlist(bitmapcount: u_short(ATTR_BIT_MAP_COUNT), reserved: 0, commonattr: 0,
                          volattr: attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_SPACEUSED),
                          dirattr: 0, fileattr: 0, forkattr: 0)
        var buf = [UInt8](repeating: 0, count: 64)
        guard getattrlist(mount, &al, &buf, buf.count, 0) == 0 else { return nil }
        return buf.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
    }

    private static func info(_ s: statfs, name: String, mount: String) -> VolumeInfo {
        let bs = Int64(s.f_bsize)
        return VolumeInfo(name: name, mount: mount,
                          total: Int64(s.f_blocks) * bs, free: Int64(s.f_bavail) * bs,
                          used: spaceUsed(mount) ?? (Int64(s.f_blocks) - Int64(s.f_bfree)) * bs,
                          isNetwork: (s.f_flags & UInt32(MNT_LOCAL)) == 0)
    }

    /// 和数据卷同一个 APFS 容器里的系统卷（共用本机硬盘空间，但都不能清理）
    static func systemParts() -> [VolumeInfo] {
        guard let local = Paths.homeContainer else { return [] }
        let names: [String: String] = [
            "/": "macOS 系统",
            "/System/Volumes/VM": "虚拟内存",
            "/System/Volumes/Preboot": "启动数据",
            "/System/Volumes/Update": "系统更新",
            "/Volumes/Recovery": "恢复系统",
            "/System/Volumes/Recovery": "恢复系统",
        ]
        var seenDev = Set<String>()
        return mounts().compactMap { s, dev, mount in
            guard Paths.container(dev) == local, mount != DiskMap.dataRoot,
                  seenDev.insert(dev).inserted else { return nil }
            return info(s, name: names[mount] ?? (mount as NSString).lastPathComponent, mount: mount)
        }
        .filter { $0.used > 0 }
        .sorted { $0.used > $1.used }
    }

    /// 本机数据卷
    static func data() -> VolumeInfo? {
        mounts().first { $0.2 == DiskMap.dataRoot }.map { info($0.0, name: "数据", mount: $0.2) }
    }

    /// 外接盘、网络盘（不在本机硬盘的容器里）
    static func external() -> [VolumeInfo] {
        let local = Paths.homeContainer
        return mounts().compactMap { s, dev, mount in
            guard mount.hasPrefix("/Volumes/"),
                  (s.f_flags & UInt32(MNT_DONTBROWSE)) == 0,
                  Paths.container(dev) != local else { return nil }
            return info(s, name: (mount as NSString).lastPathComponent, mount: mount)
        }
        .sorted { $0.name < $1.name }
    }
}
