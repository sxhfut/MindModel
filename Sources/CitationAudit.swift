import Foundation

// MARK: - 引用核验
//
// 为什么需要它：实测（2026-12-10）dsh 拿到「不要编造、检索不到就不写」的明确指令后，
// 仍然写出了一篇笔记，里面三个 arXiv 号**真实存在**但内容完全错配
// （2305.12345 是黑洞物理论文，被安上「多模态连续情绪识别」的标题），
// 三个 DOI 全部 404。而文末还写着「严格遵循检索不到就不写」。
//
// 提示词压不住这种事，只能机器核。判定必须区分三种失败：
//   - notFound：标识解析不到（404 / arXiv 返回 Error entry）
//   - mismatch：标识能解析、但标题对不上 ← 最难发现，也最危险
//   - unknown：网络或接口挂了，**不能当成通过**

struct Citation: Equatable {
    /// 笔记里写的标题，可能为空（只给了号）
    var claimedTitle: String
    /// 归一化后的 arXiv id，例如 "2305.12345"（去掉 vN）
    var arxivID: String?
    var doi: String?
    /// 出处行，报错时指给人看
    var sourceLine: String
}

enum CiteVerdict: String {
    case ok        // 解析到，标题对得上
    case mismatch  // 解析到，标题对不上
    case notFound  // 解析不到那个标识
    case unknown   // 没法判定（网络/接口错误）

    var label: String {
        switch self {
        case .ok: return "通过"
        case .mismatch: return "标题错配"
        case .notFound: return "标识不存在"
        case .unknown: return "无法核验"
        }
    }
}

struct CiteResult {
    var citation: Citation
    var verdict: CiteVerdict
    /// 接口返回的真实标题（有就填，报错时最有说服力）
    var actualTitle: String?
    var note: String
}

enum CitationAudit {

    /// 网络取数注入点：返回 (HTTP 状态码, 正文)，拿不到就 nil。
    /// 注入是为了能测——核验器的判定逻辑不该依赖真实网络。
    typealias Fetcher = (URL) async -> (code: Int, body: String)?

    // MARK: 解析

    static func parse(_ markdown: String) -> [Citation] {
        var out: [Citation] = []
        let lines = markdown.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() {
            let ids = arxivIDs(in: line)
            let dois = dois(in: line)
            guard !ids.isEmpty || !dois.isEmpty else { continue }
            let title = claimedTitle(lines: lines, at: i)
            for id in ids {
                out.append(Citation(claimedTitle: title, arxivID: id, doi: nil, sourceLine: trimmed(line)))
            }
            for d in dois {
                out.append(Citation(claimedTitle: title, arxivID: nil, doi: d, sourceLine: trimmed(line)))
            }
        }
        return out
    }

    private static func trimmed(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.count > 120 ? String(t.prefix(120)) + "…" : t
    }

    /// `arXiv:2305.12345v2` / `arxiv.org/abs/2305.12345` / 裸 `2305.12345`
    static func arxivIDs(in line: String) -> [String] {
        let patterns = [
            #"(?i)arxiv[:\s/]*([0-9]{4}\.[0-9]{4,5})"#,
            #"arxiv\.org/abs/([0-9]{4}\.[0-9]{4,5})"#,
            #"(?<![0-9./])([0-9]{4}\.[0-9]{4,5})(?![0-9])"#,
        ]
        var out: [String] = []
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            let ns = line as NSString
            for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length))
            where m.numberOfRanges > 1 {
                let id = ns.substring(with: m.range(at: 1))
                if !out.contains(id) { out.append(id) }
            }
        }
        return out
    }

    /// DOI 只认规范形状，别把 `2023.123456` 这种数字当 DOI
    static func dois(in line: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"10\.[0-9]{4,9}/[A-Za-z0-9._;()/:+-]{3,}"#) else {
            return []
        }
        let ns = line as NSString
        var out: [String] = []
        for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            // 行尾常见标点会被吞进来，削掉
            var d = ns.substring(with: m.range)
            while let c = d.last, ".,;)]}>".contains(c) { d.removeLast() }
            if !out.contains(d) { out.append(d) }
        }
        return out
    }

    /// 往上找「标题 / Title」标记；找不到就用最近的小标题。
    /// 只往回看 8 行：再远就跨到下一条文献了。
    private static func claimedTitle(lines: [String], at index: Int) -> String {
        let up = max(0, index - 8)
        for j in stride(from: index, through: up, by: -1) {
            let l = lines[j]
            for key in ["标题", "题名", "Title", "title"] {
                if let r = l.range(of: key) {
                    let rest = l[r.upperBound...]
                        .trimmingCharacters(in: CharacterSet(charactersIn: " :：*-—"))
                        .trimmingCharacters(in: .whitespaces)
                    let clean = rest.replacingOccurrences(of: "**", with: "")
                    if clean.count >= 4 { return clean }
                }
            }
            if l.hasPrefix("#") {
                let h = l.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                if h.count >= 4 { return h }
            }
        }
        return ""
    }

    // MARK: 标题比对

    private static let stop: Set<String> = ["the", "a", "an", "of", "for", "and", "to", "in",
                                            "on", "with", "via", "from", "by", "is", "are",
                                            "towards", "toward", "using", "based"]

    static func tokens(_ s: String) -> Set<String> {
        let lowered = s.lowercased()
        let parts = lowered.split { !($0.isLetter || $0.isNumber) }
        return Set(parts.map(String.init).filter { $0.count >= 3 && !stop.contains($0) })
    }

    /// 声称标题被真实标题覆盖的比例。0 表示毫无交集。
    /// 用「覆盖」而不是 Jaccard：真实标题往往更长，Jaccard 会无端压低正常匹配。
    static func coverage(claimed: String, actual: String) -> Double {
        let c = tokens(claimed)
        guard !c.isEmpty else { return 0 }
        let a = tokens(actual)
        return Double(c.intersection(a).count) / Double(c.count)
    }

    /// 0.5 以下判错配。取这个值是因为改写过的标题（加副标题、换序）通常仍能覆盖一半词，
    /// 而「黑洞物理论文」对上「情感计算」这种错配覆盖率基本为 0。
    static let matchThreshold = 0.5

    // MARK: 核验

    static func audit(markdown: String, fetcher: @escaping Fetcher) async -> [CiteResult] {
        let list = parse(markdown)
        var out: [CiteResult] = []
        for c in list {
            out.append(await verify(c, fetcher: fetcher))
        }
        return out
    }

    static func verify(_ c: Citation, fetcher: @escaping Fetcher) async -> CiteResult {
        if let id = c.arxivID {
            let u = URL(string: "https://export.arxiv.org/api/query?id_list=\(id)")!
            guard let r = await fetcher(u) else {
                return CiteResult(citation: c, verdict: .unknown, actualTitle: nil,
                                  note: "arXiv 接口没能取到数据（网络或超时）")
            }
            guard r.code == 200 else {
                return CiteResult(citation: c, verdict: .unknown, actualTitle: nil,
                                  note: "arXiv 返回 HTTP \(r.code)")
            }
            guard let title = arxivTitle(r.body) else {
                return CiteResult(citation: c, verdict: .notFound, actualTitle: nil,
                                  note: "arXiv 里没有 arXiv:\(id) 这条记录")
            }
            return judge(c, actual: title, source: "arXiv:\(id)")
        }
        if let doi = c.doi {
            let u = URL(string: "https://api.crossref.org/works/\(doi)")!
            guard let r = await fetcher(u) else {
                return CiteResult(citation: c, verdict: .unknown, actualTitle: nil,
                                  note: "Crossref 接口没能取到数据（网络或超时）")
            }
            if r.code == 404 {
                return CiteResult(citation: c, verdict: .notFound, actualTitle: nil,
                                  note: "Crossref 里没有 DOI \(doi)")
            }
            guard r.code == 200 else {
                return CiteResult(citation: c, verdict: .unknown, actualTitle: nil,
                                  note: "Crossref 返回 HTTP \(r.code)")
            }
            guard let title = crossrefTitle(r.body) else {
                return CiteResult(citation: c, verdict: .unknown, actualTitle: nil,
                                  note: "Crossref 返回 200 但没解析出标题")
            }
            return judge(c, actual: title, source: "DOI \(doi)")
        }
        return CiteResult(citation: c, verdict: .unknown, actualTitle: nil, note: "没有可核验的标识")
    }

    private static func judge(_ c: Citation, actual: String, source: String) -> CiteResult {
        guard !c.claimedTitle.isEmpty else {
            // 只给号不给标题：号存在就算过，但要说明「标题未核」
            return CiteResult(citation: c, verdict: .ok, actualTitle: actual,
                              note: "\(source) 存在；笔记里没写标题，标题未比对")
        }
        let cov = coverage(claimed: c.claimedTitle, actual: actual)
        if cov >= matchThreshold {
            return CiteResult(citation: c, verdict: .ok, actualTitle: actual,
                              note: "\(source) 标题吻合（覆盖 \(Int(cov * 100))%）")
        }
        return CiteResult(citation: c, verdict: .mismatch, actualTitle: actual,
                          note: "\(source) 真实标题与笔记不符（覆盖 \(Int(cov * 100))%）")
    }

    /// arXiv 对不存在的 id 会回一条 `<title>Error</title>`，所以不能只看有没有 entry。
    static func arxivTitle(_ body: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: #"<entry>[\s\S]*?<title>([\s\S]*?)</title>"#) else {
            return nil
        }
        let ns = body as NSString
        guard let m = re.firstMatch(in: body, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1 else { return nil }
        let t = ns.substring(with: m.range(at: 1))
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if t.lowercased().hasPrefix("error") { return nil }
        return t.isEmpty ? nil : t
    }

    /// Crossref 的 title 是数组：`"title":["..."]`
    static func crossrefTitle(_ body: String) -> String? {
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = obj["message"] as? [String: Any],
              let arr = msg["title"] as? [String],
              let first = arr.first else { return nil }
        return first.isEmpty ? nil : first
    }

    // MARK: 该核验哪一份

    /// 从多份笔记里挑出该核验的那一份，返回下标与「有没有引用」。
    ///
    /// 规则：从后往前找第一份**带引用**的。为什么不是直接取最后一份——
    /// agent 常常一轮同时写 `notes.md` 和 `report.md`，引用在前一份里，
    /// 按最后一份选会漏核，卡片还显示「0 条引用」，看着像没出问题。
    ///
    /// 一份都不带时把最后一份交回去并标 `has=false`：自动核验据此静默结束
    /// （普通任务不该多出这张卡片），手动核验据此提示「这份里没有引用」。
    static func pick(_ docs: [(name: String, text: String)]) -> (index: Int, has: Bool)? {
        guard !docs.isEmpty else { return nil }
        for i in stride(from: docs.count - 1, through: 0, by: -1)
        where !parse(docs[i].text).isEmpty {
            return (i, true)
        }
        return (docs.count - 1, false)
    }

    // MARK: 报告

    static func summary(_ results: [CiteResult]) -> String {
        guard !results.isEmpty else { return "没有找到可核验的引用" }
        let ok = results.filter { $0.verdict == .ok }.count
        let bad = results.filter { $0.verdict == .mismatch || $0.verdict == .notFound }.count
        let unknown = results.filter { $0.verdict == .unknown }.count
        var s = "\(results.count) 条引用：通过 \(ok)，有问题 \(bad)，无法核验 \(unknown)"
        // 不用 `**` 强调：这段文字会进 SwiftUI 的 Text(String)，那里不解析 Markdown，
        // 星号会原样显示出来（截图核对时看到的）。强调交给界面上的颜色与单独一行红字。
        if bad > 0 { s += "。有问题的条目不能进论文或申报书" }
        if unknown > 0 { s += "；无法核验不等于通过" }
        return s
    }

    /// 给人看的一行式：结论 + 声称标题 + 真实标题
    static func line(_ r: CiteResult) -> String {
        var s = "[\(r.verdict.label)] "
        if let id = r.citation.arxivID { s += "arXiv:\(id) " }
        if let d = r.citation.doi { s += "DOI \(d) " }
        let claimed = r.citation.claimedTitle.isEmpty ? "（未写标题）" : r.citation.claimedTitle
        s += "｜声称：\(claimed)"
        if let a = r.actualTitle { s += "｜实际：\(a)" }
        if !r.note.isEmpty { s += "｜\(r.note)" }
        return s
    }
}
