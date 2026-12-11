import Foundation

/// 问 Ollama「这个模型自己声明了哪些能力」。
///
/// 为什么要探这个：dsh 会把用户级设置里的 `reasoningEffort: high` 原样带进请求。
/// 不支持 thinking 的模型，Ollama 直接 400（`does not support thinking`），
/// 而 dsh 收到 400 **不报错、直接转 idle** —— 界面上就是「点了开始，什么都没发生」。
/// 反过来，支持 thinking 的模型不该被一律关掉：`qwen4-35b-a3b`（Q8_0，55.5B）
/// 开着 thinking 才把鹈鹕测试里的车架、脚踏、鸟腿几何关系摆对，关掉明显掉质量。
///
/// 为什么不是查 `/api/tags` 的 config blob：那里**没有** capabilities 字段
/// （2026-12 实测，model_format / model_family / architecture / rootfs 之外就没了）。
/// `/api/show` 才有：`['tools', 'thinking', 'completion', 'vision']` 这种原生数组。
///
/// 为什么同步 + 超时：调用点在写覆盖层之前，那里是同步路径；这是 loopback 请求，
/// 通常几十毫秒。探不到就按「不能 thinking」处理（宁可少推理，也不要启动即死），
/// 超时压在 1.5 秒内，不让一次网络抖动卡住整个「开始」按钮。
enum OllamaCapabilities {
    private static var cache: [String: Set<String>] = [:]
    private static let lock = NSLock()

    static func cacheKey(_ base: String, _ model: String) -> String { base + "|" + model }

    static func clearCache() {
        lock.lock(); cache.removeAll(); lock.unlock()
    }

    /// 探能力。返回 nil 表示探不到（端点不是 Ollama、模型不存在、超时）。
    static func probe(_ baseURL: String, _ model: String,
                      timeout: TimeInterval = 1.5) -> Set<String>? {
        let key = cacheKey(baseURL, model)
        lock.lock()
        let hit = cache[key]
        lock.unlock()
        if let hit { return hit }

        var b = baseURL
        while b.hasSuffix("/") { b.removeLast() }
        // normalizedBase 对 ollamaNative 会剥掉 /v1；这里再防一手
        if b.hasSuffix("/v1") { b.removeLast(3) }
        guard let url = URL(string: b + "/api/show") else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model])

        let sem = DispatchSemaphore(value: 0)
        var caps: Set<String>?
        URLSession.shared.dataTask(with: req) { data, _, _ in
            defer { sem.signal() }
            guard let data,
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = o["capabilities"] as? [String] else { return }
            caps = Set(list)
        }.resume()
        _ = sem.wait(timeout: .now() + timeout)

        if let caps {
            lock.lock(); cache[key] = caps; lock.unlock()
        }
        return caps
    }

    /// 一行诊断，给界面与日志用。
    static func describe(_ baseURL: String, _ model: String) -> String {
        guard let caps = probe(baseURL, model) else { return "探不到能力（可能不是 Ollama 端点）" }
        let sorted = caps.sorted().joined(separator: ", ")
        return "能力：[\(sorted)]\(caps.contains("thinking") ? "，保留 thinking" : "，关掉 thinking（否则 Ollama 400）")"
    }
}
