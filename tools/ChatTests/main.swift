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
    // 真 PNG 头 + 一点内容：外置之后要能读回**同样的字节**
    var pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    // 4 KB：小到测试够快，大到 base64 的膨胀（×1.33）明显压过 JSON 的元信息开销，
    // 「JSON 不含图片本体」这条断言才有意义。200 字节时 JSON 开销反而更大。
    pngBytes.append(Data(repeating: 0x5A, count: 4096))
    let b64 = pngBytes.base64EncodedString()
    let msgs = [ChatMsg(role: "user", text: "看看这张图", images: [b64]),
                ChatMsg(role: "assistant", text: "这是一只猫。")]
    let s = ChatSession(id: id, title: "看看这张图", createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                        updatedAt: Date(timeIntervalSince1970: 1_800_000_100), model: "qwen4-35b", messages: msgs)
    ok(ChatStore.save(s), "save 成功")

    guard let back = ChatStore.load(id) else {
        print("  FAIL load 返回 nil"); exit(1)
    }
    eq(back.messages.count, 2, "消息条数保住")
    eq(back.messages[0].text, "看看这张图", "文本保住")
    eq(back.messages[0].id, msgs[0].id, "消息 UUID 稳定（ForEach 不会把整列重建）")
    eq(back.model, "qwen4-35b", "模型名保住")
    eq(back.title, "看看这张图", "标题保住")
    eq(back.createdAt.timeIntervalSince1970, 1_800_000_000, "创建时间保住")

    // 图片不再以 base64 存在 JSON 里，而是换成文件引用
    let ref = back.messages[0].images.first ?? ""
    ok(ChatStore.isFileRef(ref), "落盘后图片变成 file: 引用，不再是大段 base64")
    ok(!ref.isEmpty && ref.hasPrefix("file:img/"), "引用形如 file:img/<name>.png")
    eq(ChatStore.imageData(sessionID: id, ref: ref), pngBytes, "按引用读回的字节与原始一致")
    eq(ChatStore.imageBase64(sessionID: id, ref: ref), b64, "发给模型时能还原成 base64")

    // JSON 本体必须变小：这张图 base64 有 280 字节左右，JSON 不该把图算进去
    let jsonSize = (try? Data(contentsOf: ChatStore.fileURL(id)).count) ?? 0
    ok(jsonSize < b64.count / 2,
       "会话 JSON 不含图片本体（\(jsonSize) 字节 vs base64 \(b64.count) 字节）")
}

print("\n== 图片外置 ==")
do {
    let id = "sess-img"
    var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    png.append(Data(repeating: 1, count: 32))
    let a = png.base64EncodedString()
    var png2 = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    png2.append(Data(repeating: 2, count: 32))
    let b = png2.base64EncodedString()

    eq(ChatStore.externalizeImage("file:img/x.png", sessionID: id), "file:img/x.png",
       "已是引用则原样返回（幂等，save 可以无条件调）")
    eq(ChatStore.externalizeImage("这不是base64!!", sessionID: id), nil, "坏 base64 返回 nil 而不是写出空文件")

    let r1 = ChatStore.externalizeImage(a, sessionID: id) ?? ""
    let r2 = ChatStore.externalizeImage(b, sessionID: id) ?? ""
    ok(r1.hasPrefix("file:img/") && r2.hasPrefix("file:img/"), "两张图各得一个引用")
    ok(r1 != r2, "同名不同图不会互相覆盖")
    eq(ChatStore.imageData(sessionID: id, ref: r1), png, "第一张读回正确")
    eq(ChatStore.imageData(sessionID: id, ref: r2), png2, "第二张读回正确")
    // 同一张图再外置一次会再写一个文件——所以调用方只在落盘前调一遍，
    // 内存里换成引用后就都是幂等路径
    ok(ChatStore.imageData(sessionID: id, ref: "file:img/不存在.png") == nil, "引用指向缺文件时返回 nil")

    // 路径穿越：会话文件是外部可改的，不能让它读到会话目录以外
    ok(ChatStore.imageData(sessionID: id, ref: "file:../../../etc/hosts") == nil, "拒绝 .. 穿越")
    ok(ChatStore.imageData(sessionID: id, ref: "file:/etc/hosts") == nil, "拒绝绝对路径")

    // 老会话：裸 base64 仍要能读（外置之前落盘的历史不能被弃掉）
    eq(ChatStore.imageData(sessionID: id, ref: a), png, "老会话的裸 base64 仍可读")
    eq(ChatStore.imageBase64(sessionID: id, ref: a), a, "裸 base64 直接透传")

    // 删除会话要把图片目录一起带走
    let msgs = [ChatMsg(role: "user", text: "图", images: [a]),
                ChatMsg(role: "assistant", text: "收到")]
    let s = ChatSession(id: id, title: "图", createdAt: Date(), updatedAt: Date(),
                        model: "m", messages: msgs)
    ChatStore.save(s)
    let dir = ChatStore.imageDir(id)
    ok(FileManager.default.fileExists(atPath: dir.path), "图片落在 chat/<id>/img/ 下")
    ChatStore.delete(id)
    ok(!FileManager.default.fileExists(atPath: dir.path), "删会话时图片目录一并删除")
    ok(!FileManager.default.fileExists(atPath: ChatStore.sessionDir(id).path), "会话目录整棵删掉")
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
