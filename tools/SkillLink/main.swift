import Foundation

// 科研技能接入的命令行入口。
//
//   build/tools/skilllink --install     真的去挂链接，打印结果
//   build/tools/skilllink --selftest    跑断言（在临时目录里造源，不碰真实技能库）
//
// 为什么值得单独一个工具：技能挂不上是**静默失败**——dsh 扫到一个空根，
// agent 那边只是「没有技能可用」，不报错。所以要有地方能把「挂了几个、
// 坏了几个」直接打出来。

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

    let fm = FileManager.default
    let tmp = NSTemporaryDirectory() + "mm-skilllink-\(UUID().uuidString)"
    let src = tmp + "/src", dst = tmp + "/dst"
    try? fm.createDirectory(atPath: src, withIntermediateDirectories: true)

    /// 在源目录里造一个像样的技能
    func makeSkill(_ id: String, good: Bool = true) {
        try? fm.createDirectory(atPath: src + "/" + id, withIntermediateDirectories: true)
        let body = good ? "---\nname: \(id)\ndescription: 测试用\n---\n\n正文\n" : "没有 frontmatter\n"
        try? body.write(toFile: src + "/" + id + "/SKILL.md", atomically: true, encoding: .utf8)
    }

    print("== 挂链接 ==")
    // curated 里前三个造齐，其余故意不造——漏装必须如实报出来
    for id in ResearchSkills.curated.prefix(3) { makeSkill(id) }
    let r1 = ResearchSkills.install(source: src, into: dst)
    eq(r1.linked.count, 3, "装了几个就挂几个")
    eq(r1.missing.count, ResearchSkills.curated.count - 3, "没装的如实记进 missing，不静默跳过")
    ok(r1.missing.contains(ResearchSkills.curated[3]), "missing 点得出是哪一个")
    eq(r1.dir, dst, "结果里带挂载目录，界面能显示落点")

    print("== 幂等 ==")
    let r2 = ResearchSkills.install(source: src, into: dst)
    eq(r2.linked.count, 3, "再跑一次仍是三个（不重复也不报错）")
    ok(r2.missing.count == r1.missing.count, "重复跑不改变 missing 的判定")

    print("== 链接指向 ==")
    let link = dst + "/" + ResearchSkills.curated[0]
    let target = (try? fm.destinationOfSymbolicLink(atPath: link)) ?? ""
    eq(target, src + "/" + ResearchSkills.curated[0], "链到源目录的同名技能，不是复制")
    ok(fm.fileExists(atPath: link + "/SKILL.md"), "顺着链接能读到 SKILL.md")

    print("== 源换位置后改指 ==")
    let src2 = tmp + "/src2"
    try? fm.createDirectory(atPath: src2 + "/" + ResearchSkills.curated[0],
                            withIntermediateDirectories: true)
    // 新源只补第一个技能；改指后它应指向新源，其余两个因为不在新源里记成 missing
    try? "---\nname: x\n---\n".write(toFile: src2 + "/" + ResearchSkills.curated[0] + "/SKILL.md",
                                     atomically: true, encoding: .utf8)
    let r3 = ResearchSkills.install(source: src2, into: dst)
    let t3 = (try? fm.destinationOfSymbolicLink(atPath: link)) ?? ""
    eq(t3, src2 + "/" + ResearchSkills.curated[0], "指错了会改指，不是留在旧源上")
    eq(r3.linked.count, 1, "新源里只有第一个技能")
    ok(r3.missing.contains(ResearchSkills.curated[1]), "旧源里那两个不在新源，判成 missing")

    print("== 真目录不碰 ==")
    let occupied = dst + "/" + ResearchSkills.curated[0]
    try? fm.removeItem(atPath: occupied)                       // 拆掉链接
    try? fm.createDirectory(atPath: occupied, withIntermediateDirectories: true)
    try? "别人的东西\n".write(toFile: occupied + "/keep.txt", atomically: true, encoding: .utf8)
    let r4 = ResearchSkills.install(source: src, into: dst)
    ok(r4.blocked.contains(ResearchSkills.curated[0]), "目标位置被真目录占了就记进 blocked")
    ok(fm.fileExists(atPath: occupied + "/keep.txt"), "而且不删人家的文件")

    print("== 数得清才敢报 ==")
    // 造一个「链接指对了但 SKILL.md 没有 frontmatter」的坏技能
    let bad = ResearchSkills.curated[4]
    try? fm.createDirectory(atPath: src + "/" + bad, withIntermediateDirectories: true)
    try? "没有 frontmatter\n".write(toFile: src + "/" + bad + "/SKILL.md",
                                    atomically: true, encoding: .utf8)
    _ = ResearchSkills.install(source: src, into: dst)
    let v = ResearchSkills.visible(in: dst)
    ok(v.broken.contains(bad), "缺 frontmatter 的被挑成 broken，不冒充可见")
    ok(v.ok.count >= 2, "正常的仍在 ok 里")

    print("== CRLF 行尾 ==")
    // 实测踩过一次：Swift 把 "\r\n" 当成**一个** Character，`split(separator: "\n")`
    // 匹配不上，整份文件被当成一行，首行"---"取不到，于是把我们自己的技能误判成坏的
    // （global-biblio-base-yan 就是 CRLF）。dsh 那边会先 `replace(/\r$/, "")`，它认。
    let crlf = ResearchSkills.curated[5]
    try? fm.createDirectory(atPath: src + "/" + crlf, withIntermediateDirectories: true)
    try? "---\r\nname: \(crlf)\r\ndescription: 测试\r\n---\r\n\r\n正文\r\n"
        .write(toFile: src + "/" + crlf + "/SKILL.md", atomically: true, encoding: .utf8)
    _ = ResearchSkills.install(source: src, into: dst)
    let v2 = ResearchSkills.visible(in: dst)
    ok(!v2.broken.contains(crlf), "CRLF 的技能判成可见（不能因为行尾把人自己的技能判坏）")
    ok(v2.ok.contains(crlf), "并且进了 ok 列表")

    print("== 汇总文案 ==")
    let s = ResearchSkills.summary(r1)
    ok(s.contains("科研技能接入 3/"), "汇总带接入数与总数：\(s)")
    ok(s.contains("未装"), "汇总说出有没装的")

    print("== 选题清单 ==")
    eq(Set(ResearchSkills.curated).count, ResearchSkills.curated.count, "清单里没有重复项")
    ok(ResearchSkills.curated.count <= 30,
       "不超过 30 条（技能目录每次请求前整份注入，太多会吃掉本地上下文）")
    ok(ResearchSkills.curated.contains("citation-validator"), "引用核验在清单里")
    ok(ResearchSkills.curated.contains("literature-review"), "文献综述在清单里")

    try? fm.removeItem(atPath: tmp)
    print("===== \(pass) 通过 / \(fail) 失败 =====")
    exit(fail == 0 ? 0 : 1)
}

// MARK: 正常模式

if CommandLine.arguments.dropFirst().first == "--install" {
    let r = ResearchSkills.install()
    print("源：\(ResearchSkills.sourceDir())")
    print("落点：\(r.dir)")
    print(ResearchSkills.summary(r))
    if !r.linked.isEmpty { print("已挂：\(r.linked.joined(separator: ", "))") }
    if !r.missing.isEmpty { print("本机没装：\(r.missing.joined(separator: ", "))") }
    if !r.blocked.isEmpty { print("位置被占：\(r.blocked.joined(separator: ", "))") }
    let v = ResearchSkills.visible(in: r.dir)
    if !v.broken.isEmpty {
        print("读不出 frontmatter（dsh 会静默丢掉）：\(v.broken.joined(separator: ", "))")
    }
    exit(v.broken.isEmpty ? 0 : 1)
}

print("用法: skilllink --install | --selftest")
exit(2)
