import Foundation

// 引用核验的命令行入口。
//
//   build/tools/citeaudit <某个 .md>         核验文件里的 arXiv id / DOI
//   build/tools/citeaudit --selftest         跑断言（不联网，用假 fetcher）
//
// 有问题的条目以非零码退出，方便塞进流水线里当闸门用。

func realFetch(_ u: URL) async -> (code: Int, body: String)? {
    var req = URLRequest(url: u)
    req.timeoutInterval = 25
    req.setValue("MindModel/1.0 (citation audit)", forHTTPHeaderField: "User-Agent")
    guard let (data, resp) = try? await URLSession.shared.data(for: req),
          let http = resp as? HTTPURLResponse else { return nil }
    return (http.statusCode, String(data: data, encoding: .utf8) ?? "")
}

// MARK: 自检

if CommandLine.arguments.dropFirst().first == "--selftest" {
    var pass = 0, fail = 0
    func ok(_ c: Bool, _ what: String) {
        if c { pass += 1; print("  ok   \(what)") } else { fail += 1; print("  FAIL \(what)") }
    }
    func eq<T: Equatable>(_ a: T, _ b: T, _ what: String) {
        if a == b { pass += 1; print("  ok   \(what)") }
        else { fail += 1; print("  FAIL \(what)  期望 \(b) 实际 \(a)") }
    }

    print("== 解析 ==")
    let md = """
    ## 1. 多模态情绪识别

    - **标题**: Continuous Emotion Recognition via Multimodal Fusion
    - **arXiv ID**: `arXiv:2305.12345v2`
    - **DOI**: 10.1016/j.ins.2023.123456

    正文里顺带提了一个号 2403.01234，还有一行提到 arxiv.org/abs/2211.09876。
    """
    let cs = CitationAudit.parse(md)
    ok(cs.contains { $0.arxivID == "2305.12345" }, "抓到 arXiv 号并去掉 vN 后缀")
    ok(cs.contains { $0.doi == "10.1016/j.ins.2023.123456" }, "抓到 DOI")
    ok(cs.contains { $0.arxivID == "2403.01234" }, "正文里的裸号也抓到")
    ok(cs.contains { $0.arxivID == "2211.09876" }, "arxiv.org/abs/ 形式也抓到")
    let first = cs.first { $0.arxivID == "2305.12345" }
    ok(first?.claimedTitle.contains("Continuous Emotion Recognition") == true, "标题从上方「标题:」行取到")
    eq(CitationAudit.arxivIDs(in: "版本号 1.2.3 不算").count, 0, "不把版本号当 arXiv 号")
    eq(CitationAudit.arxivIDs(in: "10.1016/j.ins.2023").count, 0, "不把 DOI 片段当 arXiv 号")
    eq(CitationAudit.dois(in: "见 10.1038/s41598-022-23456-w。").first,
       "10.1038/s41598-022-23456-w", "DOI 尾巴上的句号被削掉")

    print("== 标题比对 ==")
    let same = CitationAudit.coverage(claimed: "Continuous Emotion Recognition via Multimodal Fusion",
                                      actual: "Continuous Emotion Recognition via Multimodal Fusion of Physiological Signals")
    ok(same > 0.9, "同一篇（真实标题更长）覆盖率很高：\(same)")
    let shifted = CitationAudit.coverage(claimed: "Constructivist Emotion Modeling",
                                         actual: "A Constructivist Account of Emotion Modeling in the Brain")
    ok(shifted >= CitationAudit.matchThreshold, "改写过的标题仍能过线：\(shifted)")
    let wrong = CitationAudit.coverage(
        claimed: "Continuous Emotion Recognition via Multimodal Fusion of Physiological Signals",
        actual: "Overspinning a rotating black hole in semiclassical gravity")
    eq(wrong < 0.2, true, "彻底错配覆盖率接近 0：\(wrong)")

    print("== 判定（假 fetcher） ==")
    // 真实案例：2305.12345 在 arXiv 上是一篇黑洞物理论文
    let arxivBody = """
    <feed><entry><id>http://arxiv.org/abs/2305.12345v1</id>
    <title>Overspinning a rotating black hole in semiclassical gravity</title>
    </entry></feed>
    """
    let fake: CitationAudit.Fetcher = { u in
        if u.absoluteString.contains("id_list=2305.12345") { return (200, arxivBody) }
        if u.absoluteString.contains("id_list=9999.99999") {
            return (200, "<feed><entry><title>Error</title></entry></feed>")
        }
        if u.absoluteString.contains("10.1016/j.ins.2023.123456") { return (404, "{}") }
        // 网络层的「取不到」：fetcher 直接返回 nil（id 在 URL 里，所以按 id 判）
        if u.absoluteString.contains("id_list=0000.00001") { return nil }
        return (200, #"{"message":{"title":["Real Paper Title About Emotion Recognition"]}}"#)
    }

    do {
        let r = await CitationAudit.audit(markdown: md, fetcher: fake)
        let blackhole = r.first { $0.citation.arxivID == "2305.12345" }
        eq(blackhole?.verdict, .mismatch, "号存在但标题错配 → mismatch（这正是实测踩到的）")
        ok(blackhole?.actualTitle?.contains("black hole") == true, "报告里带上真实标题，人一眼能看出错在哪")
        let doi404 = r.first { $0.citation.doi != nil }
        eq(doi404?.verdict, .notFound, "DOI 404 → notFound")
    }

    do {
        let one = CitationAudit.parse("- 标题: 某情感计算论文\n- arXiv: 9999.99999")
        let r = await CitationAudit.audit(markdown: "- 标题: 某情感计算论文\n- arXiv: 9999.99999", fetcher: fake)
        eq(r.first?.verdict, .notFound, "arXiv 回 Error entry → notFound（不能当成存在）")
        _ = one
    }

    do {
        let r = await CitationAudit.audit(
            markdown: "- 标题: x\n- arXiv: 0000.00001 boom", fetcher: fake)
        eq(r.first?.verdict, .unknown, "网络拿不到 → unknown（绝不等于通过）")
    }

    do {
        // 只给号、不写标题：号存在就算过，但要说清标题没比对
        let r = await CitationAudit.audit(markdown: "见 https://arxiv.org/abs/2305.12345", fetcher: fake)
        eq(r.first?.verdict, .ok, "只给号时按存在性判通过")
        ok(r.first?.note.contains("标题未比对") == true, "但注明标题没比对")
    }

    print("== 汇总 ==")
    do {
        let r = await CitationAudit.audit(markdown: md, fetcher: fake)
        let s = CitationAudit.summary(r)
        ok(s.contains("有问题"), "汇总点出有问题：\(s)")
        ok(s.contains("不能进论文"), "明确说有问题条目不能用")
        eq(CitationAudit.summary([]), "没有找到可核验的引用", "空结果不吹成「全部通过」")
    }

    print("===== \(pass) 通过 / \(fail) 失败 =====")
    exit(fail == 0 ? 0 : 1)
}

// MARK: 正常模式

let args = Array(CommandLine.arguments.dropFirst())
guard let path = args.first else {
    print("用法: citeaudit <markdown 文件>   或   citeaudit --selftest")
    exit(2)
}
guard let md = try? String(contentsOfFile: path, encoding: .utf8) else {
    print("读不出文件：\(path)")
    exit(2)
}
let results = await CitationAudit.audit(markdown: md, fetcher: realFetch)
if results.isEmpty {
    print("文件里没有 arXiv id / DOI，无可核验内容")
    exit(0)
}
for r in results.sorted(by: { $0.verdict.rawValue < $1.verdict.rawValue }) {
    print(CitationAudit.line(r))
}
print("")
print(CitationAudit.summary(results))
let bad = results.contains { $0.verdict == .mismatch || $0.verdict == .notFound }
exit(bad ? 1 : 0)
