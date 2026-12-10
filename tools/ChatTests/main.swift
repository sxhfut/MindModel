import Foundation

// 对话会话存储的回归测试。只跑纯文件读写，不需要 UI、不需要模型。
//
// 这一层最容易错的地方是**往返**：图片是 base64、消息带 UUID、标题从首条消息裁出来。
// 任何一处漏编，症状都是「重开应用后历史少了半截」或「列表里多出一条空白会话」，
// 而这两种错在界面上都看不出来（空白条目用户根本点不中）。

var pass = 0
var fail = 0

func ok(_ cond: Bool, _ what: String) {
    if cond { pass += 1; print("  ok   \(what)") }
    else { fail += 1; print("  FAIL \(what)") }
}

func eq<T: Equatable>(_ a: T, _ b: T, _ what: String) {
    if a == b { pass += 1; print("  ok   \(what)") }
    else { fail += 1; print("  FAIL \(what)\n         期望: \(b)\n         实际: \(a)") }
}

let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("mm-chat-test-\(UUID().uuidString.prefix(8))")
try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
ChatStore.rootOverride = tmp
defer { try? FileManager.default.removeItem(at: tmp) }

print("== 标题裁取 ==")
do {
    let msgs = [ChatMsg(role: "assistant", text: "欢迎"),
                ChatMsg(role: "user", text: "帮我把这份周报\n改成三段式"),
                ChatMsg(role: "assistant", text: "好")]
    eq(ChatStore.title(from: msgs), "帮我把这份周报 改成三段式", "取首条用户消息，换行压成空格")
    let long = [ChatMsg(role: "user", text: String(repeating: "很", count: 60))]
    eq(ChatStore.title(from: long).hasSuffix("…"), true, "超长标题以省略号收尾")
    eq(ChatStore.title(from: long).count, 29, "28 字 + 省略号")
    eq(ChatStore.title(from: [ChatMsg(role: "assistant", text: "只有助手")]), "新会话",
       "没有用户消息时给「新会话」，不能给空串")
    eq(ChatStore.title(from: [ChatMsg(role: "user", text: "   ")]), "新会话", "空白消息不算标题")
}

print("\n== 保存与读取往返 ==")
do {
    let id = "sess-roundtrip"
    let msgs = [ChatMsg(role: "user", text: "看看这张图", images: ["iVBORw0KGgoAAAANSUhEUg=="]),
                ChatMsg(role: "assistant", text: "这是一只猫。")]
    let s = ChatSession(id: id, title: "看看这张图", createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                        updatedAt: Date(timeIntervalSince1970: 1_800_000_100), model: "qwen4-35b", messages: msgs)
    ok(ChatStore.save(s), "save 成功")

    guard let back = ChatStore.load(id) else {
        print("  FAIL load 返回 nil"); exit(1)
    }
    eq(back.messages.count, 2, "消息条数保住")
    eq(back.messages[0].text, "看看这张图", "文本保住")
    eq(back.messages[0].images.first, "iVBORw0KGgoAAAANSUhEUg==", "base64 图片保住（漏编就是这里）")
    eq(back.messages[0].id, msgs[0].id, "消息 UUID 稳定（ForEach 不会把整列重建）")
    eq(back.model, "qwen4-35b", "模型名保住")
    eq(back.title, "看看这张图", "标题保住")
    eq(back.createdAt.timeIntervalSince1970, 1_800_000_000, "创建时间保住")
}

print("\n== 索引 ==")
do {
    let a = ChatSessionMeta(id: "a", title: "旧", createdAt: Date(timeIntervalSince1970: 100),
                            updatedAt: Date(timeIntervalSince1970: 100), messageCount: 2)
    let b = ChatSessionMeta(id: "b", title: "新", createdAt: Date(timeIntervalSince1970: 200),
                            updatedAt: Date(timeIntervalSince1970: 200), messageCount: 4)
    var list: [ChatSessionMeta] = []
    list = ChatStore.upsert(a, into: list)
    list = ChatStore.upsert(b, into: list)
    eq(list.map { $0.id }, ["b", "a"], "按更新时间倒序，最新的在前")

    var renamed = a
    renamed.title = "旧（改名）"
    renamed.updatedAt = Date(timeIntervalSince1970: 300)
    list = ChatStore.upsert(renamed, into: list)
    eq(list.count, 2, "同 id 更新而非追加")
    eq(list.first?.title, "旧（改名）", "改名后按新时间排到最前")

    // 索引里的条目只有在对应会话文件存在时才被 loadIndex 认（幽灵项会被剔掉），
    // 所以这里先把两个会话真写出来，才能验顺序。
    for m in [a, b] {
        _ = ChatStore.save(ChatSession(id: m.id, title: m.title, createdAt: m.createdAt,
                                       updatedAt: m.updatedAt, model: "m",
                                       messages: [ChatMsg(role: "user", text: "hi")]))
    }
    ChatStore.saveIndex(list)
    eq(ChatStore.loadIndex().map { $0.id }, ["a", "b"], "索引落盘后再读出来一致，且按时间倒序")
}

print("\n== 索引是缓存，坏了能重建 ==")
do {
    // 上面写了 a/b 两个索引项，但只有 session 文件才算真会话
    _ = ChatSession(id: "c", title: "重建", createdAt: Date(), updatedAt: Date(),
                    model: "m", messages: [ChatMsg(role: "user", text: "hi")])
    ok(ChatStore.save(ChatSession(id: "c", title: "重建", createdAt: Date(), updatedAt: Date(),
                                  model: "m", messages: [ChatMsg(role: "user", text: "hi")])), "写入第三个会话")
    try? FileManager.default.removeItem(at: tmp.appendingPathComponent("index.json"))

    let rebuilt = ChatStore.rebuildIndex()
    ok(rebuilt.contains { $0.id == "c" }, "索引丢了也能从会话文件重建出来")

    // 只在索引里、没有会话文件的条目（上次删除时写盘失败留下的）不该被重建回来
    var withGhost = ChatStore.loadIndex()
    withGhost.append(ChatSessionMeta(id: "ghost-only-index", title: "幽灵",
                                     createdAt: Date(), updatedAt: Date(), messageCount: 1))
    ChatStore.saveIndex(withGhost)
    ok(!ChatStore.rebuildIndex().contains { $0.id == "ghost-only-index" },
       "只有索引、没有会话文件的幽灵条目不重建")
    ok(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("index.json").path),
       "重建后把索引写回磁盘")

    // 索引里留着已删除的会话时，读的时候要剔掉
    var list = ChatStore.loadIndex()
    list.append(ChatSessionMeta(id: "ghost", title: "幽灵", createdAt: Date(),
                                updatedAt: Date(), messageCount: 1))
    ChatStore.saveIndex(list)
    ok(!ChatStore.loadIndex().contains { $0.id == "ghost" }, "索引写坏时 loadIndex 自动剔除")
}

print("\n== 删除 ==")
do {
    eq(ChatStore.load("sess-roundtrip") != nil, true, "删除前可读")
    ChatStore.delete("sess-roundtrip")
    eq(ChatStore.load("sess-roundtrip"), nil, "删除后读不到")
    ok(!FileManager.default.fileExists(atPath: tmp.appendingPathComponent("sess-roundtrip.json").path),
       "磁盘文件确实没了")
    ChatStore.delete("不存在的 id")
    pass += 1
    print("  ok   删不存在的会话不崩")
}

print("\n== 坏文件不炸 ==")
do {
    let bad = tmp.appendingPathComponent("broken.json")
    try? "{\"id\":\"broken\", 这不是 JSON".write(to: bad, atomically: true, encoding: .utf8)
    eq(ChatStore.load("broken"), nil, "解析失败返回 nil 而不是崩")
}

print("\n===== \(pass) 通过 / \(fail) 失败 =====")
if fail > 0 { exit(1) }
