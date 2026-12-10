import Foundation

/// 把本机已装的科研技能接进 dsh 的技能目录。
///
/// 为什么要做这层搬运：
/// dsh 的 `skill-filesystem` 只扫四个根——
///   `<project>/.dsh/skills` / `<project>/.agents/skills` / `~/.dsh/skills` / `~/.agents/skills`
/// 而本机那 100 个技能在 `~/.workbuddy/skills`。位置对不上，agent 一个也看不见，
/// 于是「科研搭子」只能靠模型自己的常识说话——这正是实测里它敢编引用的一部分原因。
///
/// 为什么不直接把 `~/.workbuddy/skills` 整个挂上去：
/// 技能目录是在**每次请求之前**整份注入的。100 条简介（每条默认上限 500 字）
/// 约合 1.2 万 token，本地 32K 上下文直接吃掉一半，剩下的位置不够读文件。
/// 所以只挂科研线的那一撮，并且把简介上限压到 160 字（见 `DSHClient.patchYAML`）。
///
/// 为什么用符号链接而不是复制：
/// 技能会被持续更新（skill 仓库在拉新版本）。复制出来的是一份快照，几周后就悄悄过期，
/// 而界面上看不出来——这种「看起来接上了其实接的是旧版本」最难查。链接永远跟着源目录走。
enum ResearchSkills {
    /// 要挂过去的技能目录名（与 `~/.workbuddy/skills` 下同名）。
    ///
    /// 选题标准：一条完整的科研链路上，模型确实需要按流程办事的那些环节。
    /// 检索 → 核验 → 分析 → 写作 → 审稿回复 → 申报。工具类（github / drawio /
    /// wechat-cli 这类）不挂：模型自己会调命令行，用不着按章程走。
    static let curated: [String] = [
        // 检索与引用链
        "literature-review",
        "global-biblio-base-yan",
        "citation-validator",
        "nature-ref-verifier",
        "pdf-page-citation-backcheck",
        "academic-claim-calibration",
        // 数据与统计
        "research-data-analysis",
        "nature-statistics",
        "scientific-plotting",
        "scipilot-figure-skill",
        // 写作与理论
        "theory-formalization",
        "monograph-writing",
        "chinese-academic-writing-assistant",
        "sci-paper-cn",
        "academic-paper-optimizer",
        "affective-computing-domain",
        // 审稿与回复
        "nature-polishing",
        "nature-reviewer",
        "nature-response",
        // 申报与查重
        "grant-proposal",
        "plagiarism-check",
        // 降 AIGC 与选题雷达
        "aigc-reduce",
        "research-network-radar",
    ]

    /// 技能源目录（WorkBuddy 的技能库）
    static func sourceDir() -> String { NSHomeDirectory() + "/.workbuddy/skills" }

    /// 挂载目录。放 `~/.mindmodel/skills` 而不是 `~/.dsh/skills`：
    /// 后者是 dsh 自己的用户根，混进去会和 dsh 自带技能搅在一起，
    /// 将来卸载 MindModel 也分不清该删哪些。
    static func linkDir() -> String { NSHomeDirectory() + "/.mindmodel/skills" }

    struct InstallResult: Equatable {
        var linked: [String] = []
        var missing: [String] = []   // 本机没装这个技能（如实报，不静默跳过）
        var blocked: [String] = []   // 目标位置被真目录占了（不是链接），不动它
        var pruned: [String] = []    // 清单里已经删掉、但链接还留着的（下次会误导人）
        var dir: String = ""
        var total: Int { linked.count }
    }

    /// 建立/修复链接。幂等：链对的跳过，链错的改指，源缺失的记进 `missing`。
    ///
    /// 目标位置如果已经是**真目录**（用户自己放过东西），一律不碰，记进 `blocked`
    /// —— 宁可少挂一个，也不删别人的文件。
    @discardableResult
    static func install(source: String = sourceDir(), into dest: String = linkDir())
        -> InstallResult {
        let fm = FileManager.default
        var r = InstallResult(dir: dest)
        try? fm.createDirectory(atPath: dest, withIntermediateDirectories: true)

        for id in curated {
            let src = source + "/" + id
            let dst = dest + "/" + id
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: src, isDirectory: &isDir), isDir.boolValue,
                  fm.fileExists(atPath: src + "/SKILL.md") else {
                r.missing.append(id)
                continue
            }

            // 已是链接：指对了就算完成，指错了重建（源目录换位置时会出现）
            if let attrs = try? fm.attributesOfItem(atPath: dst),
               attrs[.type] as? FileAttributeType == .typeSymbolicLink {
                if (try? fm.destinationOfSymbolicLink(atPath: dst)) == src {
                    r.linked.append(id)
                } else {
                    try? fm.removeItem(atPath: dst)
                    if (try? fm.createSymbolicLink(atPath: dst, withDestinationPath: src)) != nil {
                        r.linked.append(id)
                    }
                }
                continue
            }

            // 已存在但不是链接：真目录，不动
            if fm.fileExists(atPath: dst) {
                r.blocked.append(id)
                continue
            }

            if (try? fm.createSymbolicLink(atPath: dst, withDestinationPath: src)) != nil {
                r.linked.append(id)
            }
        }

        // 清单里删掉的技能，链接会留在原地，dsh 照样扫到 —— 等于清单改了但没生效。
        // 只删「指向本源的符号链接」，绝不碰真目录或别人的链接。
        let keep = Set(curated)
        for entry in (try? fm.contentsOfDirectory(atPath: dest)) ?? [] where !keep.contains(entry) {
            let full = dest + "/" + entry
            guard let attrs = try? fm.attributesOfItem(atPath: full),
                  attrs[.type] as? FileAttributeType == .typeSymbolicLink,
                  let t = try? fm.destinationOfSymbolicLink(atPath: full),
                  t.hasPrefix(source + "/") else { continue }
            if (try? fm.removeItem(atPath: full)) != nil { r.pruned.append(entry) }
        }
        return r
    }

    /// 链完实际能被 dsh 看到的数量（读盘数，不信 install 的返回值）。
    ///
    /// 为什么要重数：创建链接成功不等于 dsh 能解析——SKILL.md 缺 frontmatter、
    /// 编码不对、链接指向空目录，都会在 provider 那一侧被静默丢掉。
    /// 这里只核「链接存在且能读到 SKILL.md 首行是 ---」，把明显坏的挑出来。
    static func visible(in dest: String = linkDir()) -> (ok: [String], broken: [String]) {
        let fm = FileManager.default
        var ok: [String] = [], broken: [String] = []
        for id in curated {
            let p = dest + "/" + id + "/SKILL.md"
            guard let raw = try? String(contentsOfFile: p, encoding: .utf8) else {
                broken.append(id); continue
            }
            let head = String(raw.prefix(400))
            // 取首行不能用 `split(separator: "\n")`：Swift 把 CRLF 当成**一个** Character，
            // 分隔符 "\n" 根本匹配不上，整份文件会被当成一行（global-biblio-base-yan
            // 就是 CRLF 行尾，实测在这里误判成「坏技能」）。改用 CharacterSet 扫描。
            let firstLine = (head as NSString).components(separatedBy: .newlines).first ?? ""
            let mark = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if mark == "---" { ok.append(id) } else { broken.append(id) }
        }
        return (ok, broken)
    }

    /// 一行结论，给界面用。
    static func summary(_ r: InstallResult) -> String {
        var s = "科研技能接入 \(r.linked.count)/\(curated.count)"
        if !r.missing.isEmpty { s += "，本机未装 \(r.missing.count) 个" }
        if !r.blocked.isEmpty { s += "，位置被占用 \(r.blocked.count) 个" }
        if !r.pruned.isEmpty { s += "，清掉过期链接 \(r.pruned.count) 个" }
        return s
    }
}
