import SwiftUI
import Combine
import AppKit
import UniformTypeIdentifiers

/// 输入意图的轻量识别。只用来在界面上提前说明能力边界，不参与请求构造。
enum ChatIntent {
    /// 用户是不是在要求「画图 / 生成图片」。
    /// Ollama 里的模型只有文本生成与看图理解，没有任何文生图能力；
    /// 不提示的话，模型会自己编一句「图片生成调用失败」，用户以为软件坏了。
    nonisolated static func looksLikeImageGen(_ text: String) -> Bool {
        let t = text.lowercased()
        let keys = ["生成图片", "生成照片", "生成一张图", "生成一幅", "画一张", "画个",
                    "画一幅", "帮我画", "来一张图", "来张图", "文生图", "出图",
                    "画出来", "image generation", "generate an image", "draw me", "make a picture"]
        return keys.contains { t.contains($0) }
    }
}

/// 一次导入的完整模型：主文件 + 可选投影器 + 其余分片
struct ModelBundle {
    var main: GGUFInfo
    var projector: GGUFInfo?
    var shards: [String] = []
    var suspectVision = false
    var missingProjector = false
    var onlyProjectorSelected = false
    /// 被主动跳过的投影器及原因（例如 n_embd 不匹配），界面上要说明而不是静默丢弃
    var projectorNote: String? = nil
}

/// 导入队列里的一项。模型名可改，注册状态独立，便于批量导入时逐条看结果。
enum ImportStatus: Equatable {
    case idle
    case running
    case ok(String)       // 注册成功的模型名
    case failed(String)   // 可直接展示的原因
}

struct ImportItem: Identifiable {
    /// 唯一 id 必须是实例级 UUID，不能用文件路径：同一路径被登记两次时
    /// 会产生两个相同 id，导致 ForEach 重复渲染、状态只更新第一条、
    /// 「移出队列」一次删掉两条。路径另存为 path 供去重与展示。
    let uid = UUID()
    var id: String { uid.uuidString }
    var path: String { bundle.main.path }
    var bundle: ModelBundle
    var name: String
    var status: ImportStatus = .idle
}

/// 批量下载队列里的一个待下载文件。
struct QueueItem: Identifiable, Equatable {
    enum Status: Equatable {
        case queued      // 排队等待
        case downloading // 正在下载
        case done        // 已完成
        case failed(String) // 失败（含原因）
    }
    let id: String          // 用 fileName 或 url 唯一标识
    let fileName: String
    let totalSize: Int64
    let source: String      // ms / hf
    let remoteURL: String
    let sha256: String?
    var status: Status = .queued

    var sizeText: String {
        let gb = Double(totalSize) / 1_073_741_824.0
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", Double(totalSize) / 1_048_576.0)
    }
}

/// 下载速度/剩余时间估算器。喂入 (已下载字节, 总字节) 样本，用滑动窗口算实时速度与 ETA。
/// 纯值类型，AppState 持有并在每次进度回调里 update，避免频繁刷新整份 UI。
struct SpeedTracker {
    private struct Sample { let t: TimeInterval; let bytes: Int64 }
    private var samples: [Sample] = []
    private let window: TimeInterval = 5.0   // 只看最近 5 秒
    private let maxSamples = 40

    mutating func update(received: Int64, total: Int64) -> (bytesPerSec: Double, etaSeconds: Double)? {
        let now = Date().timeIntervalSince1970
        samples.append(Sample(t: now, bytes: received))
        // 淘汰过旧样本
        while samples.count > maxSamples || (samples.first.map { now - $0.t > window } ?? false) {
            samples.removeFirst()
        }
        guard samples.count >= 2, let first = samples.first, let last = samples.last else { return nil }
        let dt = last.t - first.t
        guard dt > 0.2 else { return nil }
        let speed = Double(last.bytes - first.bytes) / dt
        let remaining = total - received
        let eta = speed > 0 ? Double(remaining) / speed : 0
        return (bytesPerSec: speed, etaSeconds: eta)
    }

    mutating func reset() { samples.removeAll() }
}

@MainActor
final class AppState: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case overview = "概览"
        case hardware = "硬件体检"
        case recommend = "模型推荐"
        case task = "任务匹配"
        case installed = "已装与引擎"
        case online = "在线模型"
        case importGGUF = "导入 GGUF"
        case bench = "实测基准"
        case chat = "对话"
        case imageGen = "生图"
        case agent = "智能体"
        case about = "关于"
        var id: String { rawValue }
        /// 英文键，供 `MM_TAB=task` 这类自动化/截图脚本定位页签
        var key: String {
            switch self {
            case .overview: return "overview"
            case .hardware: return "hardware"
            case .recommend: return "recommend"
            case .task: return "task"
            case .installed: return "installed"
            case .online: return "online"
            case .importGGUF: return "import"
            case .bench: return "bench"
            case .chat: return "chat"
            case .imageGen: return "image"
            case .agent: return "agent"
            case .about: return "about"
            }
        }
        var icon: String {
            switch self {
            case .overview: return "square.grid.2x2"
            case .hardware: return "cpu"
            case .recommend: return "sparkles"
            case .task: return "target"
            case .installed: return "internaldrive"
            case .online: return "globe"
            case .importGGUF: return "shippingbox"
            case .bench: return "speedometer"
            case .chat: return "bubble.left.and.bubble.right"
            case .imageGen: return "photo.artframe"
            case .agent: return "wrench.and.screwdriver"
            case .about: return "info.circle"
            }
        }
    }

    @Published var tab: Tab = .overview
    /// 生图页的状态。独立对象：生成时每秒刷进度与日志，并回 AppState 会带着整窗重算。
    let img = ImageGenState()
    @Published var hw = Hardware()
    @Published var bandwidth: Double?
    @Published var measuring = false
    @Published var contextTokens = 16384
    @Published var category: ModelCategory?
    @Published var installed: [InstalledModel] = []
    @Published var engines: [Engine] = []
    @Published var benchRecords: [String: BenchRecord] = [:] {
        didSet { saveBench() }
    }
    @Published var benchRunning: String?
    @Published var benchQueue: (done: Int, total: Int)?
    @Published var benchMsg = ""
    @Published var pickedModel = ""
    @Published var log = ""
    @Published var busy: String?

    // 长上下文稳定性测试（needle-in-haystack）
    @Published var lctxRunning = false
    @Published var lctxResult: String?      // 测试结论文字
    @Published var lctxDetail: String?      // 详细（上下文长度、是否答对、token 数）
    @Published var lctxTokens = 32768       // 测试上下文档位，默认 32K
    /// 长上下文测试结果（按模型名存，含是否通过 + 测过的上下文档位），供报告与推荐筛选用
    @Published var lctxRecords: [String: LctxRecord] = [:] {
        didSet { saveLctx() }
    }
    /// 推荐页「只看长上下文通过」筛选开关
    @Published var lctxOnly = false

    // 模型拉取进度（ollama pull 实时解析）
    /// 正在拉取的模型 tag；nil 表示当前没有进行中的拉取
    @Published var pullTag: String?
    /// 当前层正在拉取：hash、百分比（0~1）、已下载/总大小、速度、剩余时间
    @Published var pullLayer: (hash: String, pct: Double, done: String, total: String, speed: String, eta: String)?
    /// 是否正在校验已有层（断点续传时 Ollama 会先 verify，无百分比）
    @Published var pullVerifying = false
    private var pullProc: Process?
    @Published var imports: [ImportItem] = []
    @Published var dragged = false
    @Published var toast: String?

    // 在线模型搜索（HuggingFace + ModelScope 魔搭 GGUF）
    @Published var hfQuery = ""
    @Published var hfResults: [HFModel] = []
    @Published var msResults: [MSModel] = []
    @Published var hfSearching = false
    @Published var hfError: String?
    @Published var hfSearched = false
    /// 搜索源：0 = HuggingFace，1 = 魔搭 ModelScope（国内默认）
    @Published var searchSource = 1
    /// 模型格式过滤（仅 GGUF / 全部格式），可设置并持久化
    @Published var modelFormat: ModelFormat = .ggufOnly { didSet { saveModelFormat() } }
    /// 参数量筛选（搜索结果的本地二次筛选）
    @Published var paramFilter: ParamFilter = .all
    /// 结果排序方式
    @Published var sortOrder: SortOrder = .downloads
    /// 只显示本机跑得动的模型
    @Published var fitOnly = false

    // 魔搭应用内直下
    /// 当前正在浏览文件的仓库（org/name），非空时展示文件列表弹层
    @Published var msListing: MSListing?
    /// 仓库文件列表（.gguf / .mmproj）
    @Published var msFiles: [MSFile] = []
    @Published var msFilesLoading = false
    /// 正在下载的总进度（label 为描述、received/total 为跨文件跨分段的累计字节）
    @Published var msDownloading: (path: String, received: Int64, total: Int64)?
    /// 每个文件各自的实时进度（filePath -> 已下载/总字节），用于文件行 spinner 与细粒度展示
    @Published var msFileProgress: [String: (received: Int64, total: Int64)] = [:]
    @Published var msDownloaded: URL?
    /// 魔搭下载任务句柄（供取消用）
    private var msDownloadTask: Task<Void, Never>?

    // HuggingFace 应用内直下（与魔搭并行的一套状态）
    @Published var hfListing: HFListing?
    @Published var hfFiles: [HFFile] = []
    @Published var hfFilesLoading = false
    @Published var hfDownloading: (path: String, received: Int64, total: Int64)?
    /// 每个文件各自的实时进度（filePath -> 已下载/总字节）
    @Published var hfFileProgress: [String: (received: Int64, total: Int64)] = [:]
    /// HF 下载任务句柄（供取消用）
    private var hfDownloadTask: Task<Void, Never>?
    /// 磁盘上「未完成/可续传」的下载记录（启动时加载，用于断点续传提示）
    @Published var resumeRecords: [DownloadRecord] = []
    /// 文件列表多选（勾选加入批量队列）——魔搭
    @Published var msSelected: Set<String> = []
    /// 文件列表多选——HF
    @Published var hfSelected: Set<String> = []
    /// 正在查看详情的模型（非空时弹出详情层）
    @Published var detailModel: MSModel?
    /// 术语词典弹层是否显示
    @Published var showTermDict = false
    /// 详情内容（点详情后异步加载）
    @Published var modelDetail: ModelDetail?
    @Published var detailLoading = false
    /// 已完成下载的历史清单
    @Published var downloadHistory: [HistoryRecord] = []
    /// 并发分段数（持久化到 UserDefaults，可在设置里调）
    @Published var downloadSegments: Int = 8 { didSet { saveDownloadSegments() } }
    /// 是否暂停当前下载（区分「暂停」与「取消」）
    @Published var downloadPaused = false
    /// 实时速度（字节/秒）与预计剩余时间（秒），由进度回调的滑动窗口估算
    @Published var downloadSpeed: (bytesPerSec: Double, etaSeconds: Double)?
    /// 速度估算器（非 @Published，纯内部计算）
    private var speedTracker = SpeedTracker()

    // 批量下载队列
    /// 队列项（用户勾选加入的待下载文件）
    @Published var queueItems: [QueueItem] = []
    /// 队列是否正在处理中
    @Published var queueRunning = false
    /// 队列当前项的进度（fileName -> 已下/总）
    @Published var queueProgress: (fileName: String, received: Int64, total: Int64)?
    private var queueTask: Task<Void, Never>?

    // 模型仓库
    @Published var disk = DiskScan()
    @Published var issues: [HealthIssue] = []
    @Published var auditing = false
    @Published var picked = Set<String>()          // 已勾选的 InstalledModel.id
    @Published var pendingDelete: [InstalledModel] = []
    @Published var confirmDelete = false
    /// 回收无主数据块的二次确认（原来是无确认直接 removeItem）
    @Published var confirmReclaim = false
    @Published var searchModel = ""
    @Published var sortBy: ModelSort = .size

    // 对话
    @Published var chat: [ChatMsg] = []
    /// 会话列表（索引）与当前会话 id。空 id = 还没开始的草稿会话。
    @Published var chatSessions: [ChatSessionMeta] = []
    @Published var chatSessionID = ""
    /// 重命名对话框的输入。放这里而不是 @State：swiftc 直编没有 SwiftUI 宏插件，
    /// `@State` 用不了（试过，报 StateMacro not found）。
    @Published var chatRenameDraft = ""
    @Published var chatRenameTarget = ""
    /// 对话框开关。同样是 AppState 字段而非 @State（无 SwiftUI 宏插件）。
    @Published var renamingChat = false
    @Published var deletingChat = ""
    /// 会话搜索框的内容。会话多了以后，下拉里靠肉眼翻不现实。
    @Published var chatQuery = ""
    /// 会话目录占用（含孤儿图片目录）。后台算，主线程只落一个值。
    @Published var chatUsage = ChatStorage()
    @Published var confirmReclaimChat = false
    @Published var chatModel = ""
    @Published var chatInput = ""
    @Published var chatBusy = false
    @Published var chatError: String?
    @Published var chatCtx = 8192
    @Published var pendingImages: [String] = []
    /// 思考通道的内容。思考型模型前几秒全在这里，界面要显示出来，
    /// 否则看起来像「点了没反应」。
    @Published var chatThinking = ""
    private var chatTask: Task<Void, Never>?

    // 推理后端（只覆盖文本这条线）
    //
    // 范围说明：生图与改图跑在 sd-cli 上，oMLX / Ollama 都不提供扩散模型，
    // 那条线保持自立，不在这里。这里解决的是「对话、智能体、实测」不要把
    // 11434 焊死在代码里——换个 OpenAI 兼容服务器就能用。
    @Published var backends: [BackendEndpoint] = [] {
        didSet { saveBackends() }
    }
    @Published var activeBackendID = "" {
        didSet { UserDefaults.standard.set(activeBackendID, forKey: "mm.activeBackend") }
    }
    /// 端点 id → 最近一次健康探测的结果
    @Published var backendHealth: [String: String] = [:]

    var activeBackend: LLMBackend {
        let e = backends.first { $0.id == activeBackendID } ?? backends.first ?? .ollama
        return LLMBackend(e)
    }

    var activeBackendLabel: String {
        backends.first { $0.id == activeBackendID }?.label ?? "Ollama"
    }

    // 智能体（工具调用）
    @Published var agentModel = ""
    @Published var agentInput = ""
    @Published var agentBusy = false
    @Published var agentError: String?
    @Published var agentSteps: [AgentStep] = []
    @Published var agentCwd = NSHomeDirectory()
    /// 是否允许写文件与执行命令。默认关，模型第一次想动手时弹确认。
    @Published var agentAllowWrite = false
    /// 需要用户确认的待执行工具（写文件/命令）
    @Published var agentPendingConfirm: ToolCall?
    /// 用户对确认框的选择。三态：nil=未响应，true=允许，false=拒绝。
    @Published var agentConfirmChoice: Bool? = nil
    private var agentTask: Task<Void, Never>?

    // 智能体引擎：内置工具环 或 外部 dsh 子进程
    @Published var agentEngine: AgentEngine = .builtin {
        // 截图自检会临时切引擎，那种切换不能落盘——否则跑一次 MM_DEMO_DSH
        // 就把用户的真实偏好改成 dsh 了（这个坑踩过一次）。
        didSet { if !seedingDemo { UserDefaults.standard.set(agentEngine.rawValue, forKey: "mm.agentEngine") } }
    }
    private var seedingDemo = false
    /// 本机 dsh 的探测结果（nil = 没装）。启动时探一次，装了才在界面给出选项。
    @Published var dshAvailable: DSHLocation?
    /// dsh 会话状态（running / idle），只用于界面显示
    @Published var dshStatus = ""
    /// dsh 是否处于计划模式（来自 `plan/mode` 事件）
    @Published var dshPlanActive = false
    /// dsh 的待办清单（`todo/write` 是整表替换，这里直接覆盖）
    @Published var dshTodos: [DSHTodo] = []
    /// 子代理：子会话 id → 状态（started / finished）。按出现顺序排，不排序。
    @Published var dshChildren: [(id: String, status: String)] = []
    /// 本轮主会话 id。事件流里混着子代理会话的事件，靠它区分谁是主、谁是子。
    @Published var dshMainSession = ""
    /// 过程显示密度。默认精简：工具参数与输出各占一行，不再铺开整段 JSON。
    @Published var agentCompact = true {
        didSet { UserDefaults.standard.set(agentCompact, forKey: "mm.agentCompact") }
    }
    /// 本轮开始时间。交付物扫描只认这之后落盘的文件，
    /// 否则智能体凡是"读过"的旧文件都会被当成产物。
    @Published var agentStartedAt = Date()
    /// 「展开其余 N 条」是一次性的查看动作，不落盘：换任务后仍从精简看起
    /// 引用核验结果。agent 写完文献笔记后**收尾自动跑一次**（也可手点重跑）——
    /// 提示词压不住编造，实测它会把真实 arXiv 号安上假标题（2305.12345 是黑洞物理论文）。
    @Published var citeResults: [CiteResult] = []
    @Published var citeSummary = ""
    @Published var citeRunning = false
    /// 这批结果是自动跑出来的（界面据此加一句「任务结束时自动核验」）
    @Published var citeAuto = false
    @Published var citeFile = ""
    /// 科研技能接入状况（`ResearchSkills.install` 的结论，一行文字）
    @Published var skillLinkNote = ""
    /// 动画命令是否就位（没有 `mm-anim` 时，提示里要说明「这轮生成不了动画」）
    @Published var animCLINote = ""
    @Published var agentAllSteps = false
    /// 本轮真实落到磁盘上的产物（图片、文档、代码…）
    @Published var agentArtifacts: [URL] = []
    private var dshClient: DSHClient?

    /// 当前选中的推理后端端点（不是 LLMBackend 包装，要拿到 apiKey 与 kind）
    var activeEndpoint: BackendEndpoint {
        backends.first { $0.id == activeBackendID } ?? backends.first ?? .ollama
    }

    let ctxOptions = [4096, 8192, 16384, 32768, 65536, 131072]

    /// 离屏截图模式。AppKit 支撑的控件（TextField / segmented Picker / Stepper / 拖放区）
    /// 在 ImageRenderer 里会被画成黄色 ⊗ 占位块，截图时统一换成等高的静态替代
    /// （见 WideSearchField / StaticSegmented / StaticStepper / SearchBox），
    /// 保证视觉回归图反映的是页面真实排版，而不是渲染器的占位块。
    let snapshot: Bool

    init() {
        snapshot = ProcessInfo.processInfo.environment["MM_SNAPSHOT"] != nil
        // 自动化截图 / 回归用：MM_TAB=task 直接落在指定页签，不影响正常使用
        if let k = ProcessInfo.processInfo.environment["MM_TAB"],
           let t = Tab.allCases.first(where: { $0.key == k }) {
            tab = t
        }
        loadBench()
        loadLctx()
        loadChatSessions()
        // 截图核对用：MM_DEMO_CHAT=1 塞几条会话，只改内存不写盘——
        // 写盘的话跑一次截图就在用户真实列表里留下假会话。
        if ProcessInfo.processInfo.environment["MM_DEMO_CHAT"] != nil { seedChatDemo() }
        loadBackends()
        refreshResumeRecords()
        refreshDownloadHistory()
        downloadSegments = UserDefaults.standard.integer(forKey: "mm.segments") == 0
            ? 8 : UserDefaults.standard.integer(forKey: "mm.segments")
        MSDownload.segmentCount = downloadSegments
        if let fmt = UserDefaults.standard.string(forKey: "mm.format"),
           let f = ModelFormat(rawValue: fmt) {
            modelFormat = f
        }
        if let eng = UserDefaults.standard.string(forKey: "mm.agentEngine"),
           let e = AgentEngine(rawValue: eng) {
            agentEngine = e
        }
        // dsh 探测是同步的文件系统扫描（几毫秒），放 init 里可以接受：
        // 界面要靠它决定「DeepSeek Harness」这个选项是否可选。
        probeDSH()
        // 把本机生图能力交给智能体。不注入的话 generate_image 会返回
        // 「没有可用运行时」——那是诚实但没用的答复，本机的 sd-cli 明明在。
        AgentExecutor.imageRunner = { await ImgAgentTool.run($0) }
        // 布局自检：MM_DEMO_DSH=1 塞一组假数据，只用于截图核对面板排版，
        // 不参与真实运行（真实数据全部来自事件流）。
        if ProcessInfo.processInfo.environment["MM_DEMO_DSH"] != nil { seedDSHDemo() }
    }

    /// 仅用于视觉核对的面板假数据。真实运行时一个字段都不会走到这里。
    private func seedDSHDemo() {
        seedingDemo = true
        defer { seedingDemo = false }
        agentEngine = .dsh
        dshPlanActive = true
        dshMainSession = "mm-demo-main"
        dshStatus = "running"
        dshTodos = [
            DSHTodo(content: "读 data.txt 并确认编码", status: "completed"),
            DSHTodo(content: "统计行数与非空行占比", status: "in_progress"),
            DSHTodo(content: "把结论写进 report.md", status: "pending"),
        ]
        dshChildren = [(id: "child-3f9a2c71", status: "started"),
                       (id: "child-8b1d4e02", status: "finished")]
        agentSteps = [
            AgentStep(kind: .thought, title: "第 1 轮",
                      detail: "提交任务，模型开始规划。", session: "mm-demo-main"),
            AgentStep(kind: .thought, title: "思考",
                      detail: "先确认 data.txt 在不在当前目录，再决定读法。", session: "mm-demo-main"),
            AgentStep(kind: .tool, title: "调用 fs-search",
                      detail: "{\n  \"pattern\" : \"data.txt\",\n  \"path\" : \"/Users/sxhfut/Desktop\"\n}",
                      session: "mm-demo-main"),
            AgentStep(kind: .tool, title: "调用 read",
                      detail: "{\n  \"file_path\" : \"data.txt\",\n  \"limit\" : 1\n}",
                      session: "mm-demo-main"),
            AgentStep(kind: .result, title: "工具结果",
                      detail: "1: alpha line\n[callId: call_a1b2c3]", session: "mm-demo-main"),
            AgentStep(kind: .thought, title: "第 2 轮",
                      detail: "提交任务，模型开始规划。", session: "mm-demo-main"),
            AgentStep(kind: .tool, title: "调用 bash",
                      detail: "{\n  \"command\" : \"wc -l data.txt\",\n  \"cwd\" : \"/Users/sxhfut/Desktop\"\n}",
                      session: "mm-demo-main"),
            AgentStep(kind: .result, title: "工具结果",
                      detail: "4 data.txt", session: "mm-demo-main"),
            AgentStep(kind: .tool, title: "调用 subagent",
                      detail: "{\n  \"task\" : \"统计非空行占比\"\n}", session: "mm-demo-main"),
            AgentStep(kind: .answer, title: "答复",
                      detail: "第一行是 alpha line。", session: "child-3f9a2c71"),
        ]
        agentArtifacts = Self.demoArtifacts()

        // 引用核验的造数：直接给结论，不去打网络（截图不该依赖外网可达性）。
        // 数据取自 2026-12-10 的真实核验结果——dsh 写过一份笔记，三个 arXiv 号真实存在
        // 但内容完全错配，三个 DOI 全是 404。这里照抄，正是卡片要拦下来的样子。
        citeFile = "notes.md"
        citeResults = [
            CiteResult(
                citation: Citation(claimedTitle: "Continuous Emotion Recognition via Multimodal Fusion of Physiological Signals",
                                   arxivID: "2305.12345", doi: nil,
                                   sourceLine: "- **arXiv ID**: arXiv:2305.12345v2"),
                verdict: .mismatch,
                actualTitle: "Overspinning a rotating black hole in semiclassical gravity with type-A trace anomaly",
                note: "arXiv:2305.12345 真实标题与笔记不符（覆盖 0%）"),
            CiteResult(
                citation: Citation(claimedTitle: "Constructivist Emotion Modeling",
                                   arxivID: nil, doi: "10.1038/s41598-022-23456-w",
                                   sourceLine: "- **DOI**: 10.1038/s41598-022-23456-w"),
                verdict: .notFound, actualTitle: nil,
                note: "Crossref 里没有 DOI 10.1038/s41598-022-23456-w"),
            CiteResult(
                citation: Citation(claimedTitle: "Towards affective computing that works for everyone",
                                   arxivID: "2309.10780", doi: nil,
                                   sourceLine: "- **arXiv ID**: arXiv:2309.10780v1"),
                verdict: .ok,
                actualTitle: "Towards affective computing that works for everyone",
                note: "arXiv:2309.10780 标题吻合（覆盖 100%）"),
        ]
        citeSummary = CitationAudit.summary(citeResults)
        citeAuto = true   // 真实任务收尾会自动跑（autoAuditIfNeeded），造数按真实形态给
        skillLinkNote = ResearchSkills.summary(ResearchSkills.install())
    }

    /// 截图核对用的假交付物：真的在临时目录造两张 PNG 与一个 md。
    ///
    /// 造真文件而不是塞几个假 URL —— 缩略图是 `NSImage(contentsOf:)` 读出来的，
    /// 文件不存在就只剩占位方块，看不出「交付物卡片」实际长什么样。
    private static func demoArtifacts() -> [URL] {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mindmodel-demo-artifacts")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let specs: [(String, NSColor)] = [
            ("hfut_rainy_1920x1080.png", NSColor(calibratedRed: 0.20, green: 0.26, blue: 0.36, alpha: 1)),
            ("hfut_rainy_original.png",  NSColor(calibratedRed: 0.34, green: 0.40, blue: 0.46, alpha: 1)),
        ]
        for (name, color) in specs {
            let u = dir.appendingPathComponent(name)
            guard !FileManager.default.fileExists(atPath: u.path) else { continue }
            let size = NSSize(width: 480, height: 300)
            let img = NSImage(size: size)
            img.lockFocus()
            color.setFill()
            NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
            NSColor(calibratedWhite: 1, alpha: 0.22).setStroke()
            // 几道斜线纯粹是为了让缩略图看上去像张图，不是纯色块
            for i in 0..<6 {
                let y = CGFloat(30 + i * 45)
                let p = NSBezierPath()
                p.lineWidth = 1
                p.move(to: NSPoint(x: 0, y: y))
                p.line(to: NSPoint(x: 480, y: y + 40))
                p.stroke()
            }
            img.unlockFocus()
            if let tiff = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: u)
            }
        }

        let md = dir.appendingPathComponent("report.md")
        if !FileManager.default.fileExists(atPath: md.path) {
            try? "# 本轮结论\n\n非空行 3 / 4。\n".write(to: md, atomically: true, encoding: .utf8)
        }
        // 视频产物：演示数据不该硬编码某台机器上的路径，所以由环境变量指一个真文件进来
        // （截图核对「交付物卡片里的视频行」时用）。没有就跳过，卡片只显示图片与文档。
        if let src = ProcessInfo.processInfo.environment["MM_DEMO_MP4"],
           FileManager.default.fileExists(atPath: src) {
            let dst = dir.appendingPathComponent((src as NSString).lastPathComponent)
            try? FileManager.default.removeItem(at: dst)
            try? FileManager.default.copyItem(atPath: src, toPath: dst.path)
        }
        var out = [dir.appendingPathComponent("hfut_rainy_1920x1080.png"),
                   dir.appendingPathComponent("hfut_rainy_original.png"),
                   md]
        if let extra = ProcessInfo.processInfo.environment["MM_DEMO_MP4"] {
            out.append(dir.appendingPathComponent((extra as NSString).lastPathComponent))
        }
        return out.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// 截图用的会话样例。刻意不调 persistCurrentChat——那是真写盘。
    private func seedChatDemo() {
        let now = Date()
        chatSessions = [
            ChatSessionMeta(id: "demo-a", title: "周报改成三段式", createdAt: now,
                            updatedAt: now, messageCount: 6),
            ChatSessionMeta(id: "demo-b", title: "解释一下 LoRA 合并为什么只能 8 位", createdAt: now,
                            updatedAt: now.addingTimeInterval(-3600), messageCount: 4),
            ChatSessionMeta(id: "demo-c", title: "把这段 Python 改成并行", createdAt: now,
                            updatedAt: now.addingTimeInterval(-86400), messageCount: 8),
        ]
        chatSessionID = "demo-a"
        chat = [
            ChatMsg(role: "user", text: "帮我把这份周报改成三段式：进度、问题、下步计划。"),
            ChatMsg(role: "assistant", text: """
            好的，按三段式重排如下：

            **一、本周进度**
            完成 MOSS 去审查权重的本机合并，产物 5.63 GB，与清单登记体积逐字节一致。

            **二、遇到的问题**
            dsh 侧的审批事件只能显示不能回应，协议没有回写通道。

            **三、下步计划**
            补对话历史持久化，并让智能体用上本机 sd-cli。
            """),
            ChatMsg(role: "user", text: "第二段再展开一点。"),
        ]
        // 孤儿提示条 & 搜索命中这两块，只有造出对应状态才截得到。
        // 只在内存里造，不写盘——真实目录一个字节都不动。
        chatUsage = ChatStorage(totalBytes: 13_162_400, imageCount: 11,
                                orphanIDs: ["demo-ghost-a", "demo-ghost-b"],
                                orphanBytes: 5_871_616)
        if let q = ProcessInfo.processInfo.environment["MM_DEMO_QUERY"], !q.isEmpty {
            chatQuery = q
        }
    }

    /// 探测本机是否装了 dsh。没装就把引擎退回内置，避免用户选了跑不起来。
    func probeDSH() {
        let loc = DSHLocation.discover()
        dshAvailable = loc
        if loc == nil && agentEngine == .dsh { agentEngine = .builtin }
    }

    private func saveModelFormat() {
        UserDefaults.standard.set(modelFormat.rawValue, forKey: "mm.format")
    }

    /// 魔搭搜索结果：先按参数量筛选，再按排序方式排列（供 UI 消费，不落盘）。
    var msResultsFiltered: [MSModel] {
        var list = msResults.filter { paramFilter.accepts(ModelNameDecoder.paramsB($0.name)) }
        if fitOnly {
            list = list.filter { m in
                guard let f = onlineFit(m.name) else { return true }  // 规格不明的不隐藏
                return f.level != .tooHeavy
            }
        }
        if sortOrder == .params {
            list.sort {
                let a = ModelNameDecoder.paramsB($0.name) ?? -1
                let b = ModelNameDecoder.paramsB($1.name) ?? -1
                return a < b
            }
        }
        return list
    }

    /// HuggingFace 搜索结果：同上。
    var hfResultsFiltered: [HFModel] {
        var list = hfResults.filter { paramFilter.accepts(ModelNameDecoder.paramsB($0.modelId)) }
        if fitOnly {
            list = list.filter { m in
                guard let f = onlineFit(m.modelId) else { return true }
                return f.level != .tooHeavy
            }
        }
        if sortOrder == .params {
            list.sort {
                let a = ModelNameDecoder.paramsB($0.modelId) ?? -1
                let b = ModelNameDecoder.paramsB($1.modelId) ?? -1
                return a < b
            }
        }
        return list
    }

    private func saveDownloadSegments() {
        UserDefaults.standard.set(downloadSegments, forKey: "mm.segments")
        MSDownload.segmentCount = downloadSegments
    }

    /// 喂入总进度样本，更新速度与 ETA。
    private func updateSpeed(received: Int64, total: Int64) {
        if let r = speedTracker.update(received: received, total: total) {
            downloadSpeed = r
        }
    }

    private func resetSpeed() {
        speedTracker.reset()
        downloadSpeed = nil
    }

    /// 刷新已完成下载的历史清单。
    func refreshDownloadHistory() {
        downloadHistory = HistoryStore.load()
    }

    /// 刷新「可续传」下载记录：读持久化记录，筛掉已完整下载（或文件已不存在）的，保留半截的。
    func refreshResumeRecords() {
        // 只刷新 UI，绝不写回删除。
        // 旧实现会顺手 save(filter 后的列表)，一旦分片累计被脏数据推过 total，
        // 就会把用户的续传凭据永久抹掉 —— 表现正是「进度停在某个百分比、恢复列表变空」。
        // 记录只在用户显式丢弃、或续传成功时才移除。
        resumeRecords = DownloadStore.load().filter { $0.downloadedBytes > 0 && !$0.isComplete }
    }

    /// 继续下载某个中断的任务（从持久化记录恢复，靠 Range 断点续传）。
    func resumeDownload(_ rec: DownloadRecord) {
        guard let url = rec.remote else {
            toast = "下载地址无效，无法续传"
            return
        }
        let dir = Self.downloadDir()
        let total = rec.totalSize

        // 复用通用下载入口：底层已支持 Range 断点续传（单连接 & 分段）
        Task {
            self.msDownloading = (path: "续传 \(rec.fileName)", received: rec.downloadedBytes, total: total)
            do {
                let saved = try await MSDownload.download(url: url, saveName: rec.fileName, to: dir) { recv, tot in
                    Task { @MainActor in
                        self.msDownloading = (path: "续传 \(rec.fileName)", received: recv, total: tot)
                        self.updateSpeed(received: recv, total: tot)
                    }
                }
                // 完成后校验 + 写历史
                var verifyMsg = ""
                if let ok = MSDownload.verify(saved, sha256: rec.sha256), !ok {
                    verifyMsg = "；SHA256 校验失败，文件可能损坏"
                }
                HistoryStore.upsert(HistoryRecord(
                    fileName: rec.fileName, source: rec.source, totalSize: rec.totalSize,
                    sha256: rec.sha256, completedAt: Int64(Date().timeIntervalSince1970)))
                await MainActor.run {
                    self.msDownloading = nil
                    self.resetSpeed()
                    DownloadStore.remove(rec.fileName)
                    self.refreshResumeRecords()
                    self.refreshDownloadHistory()
                    self.toast = "已续传完成 \(rec.fileName)，正在解析…\(verifyMsg)"
                    self.loadGGUF(paths: [saved.path])
                }
            } catch {
                if Task.isCancelled {
                    await MainActor.run { self.msDownloading = nil; self.resetSpeed(); self.toast = "已取消续传，已下部分保留" }
                    return
                }
                await MainActor.run {
                    self.msDownloading = nil
                    self.resetSpeed()
                    self.toast = "续传失败：\(error.localizedDescription)"
                }
            }
        }
    }

    /// 删除某个中断任务及磁盘上的半截文件/分片。
    func discardDownload(_ rec: DownloadRecord) {
        try? FileManager.default.removeItem(at: rec.localPath)
        try? FileManager.default.removeItem(at: rec.localPartsDir)
        DownloadStore.remove(rec.fileName)
        refreshResumeRecords()
        toast = "已删除半截文件 \(rec.fileName)"
    }

    /// 删除一条已完成下载的历史记录（及其磁盘文件）。
    func discardHistory(_ rec: HistoryRecord) {
        try? FileManager.default.removeItem(at: rec.localPath)
        HistoryStore.remove(rec.fileName)
        refreshDownloadHistory()
        toast = "已删除 \(rec.fileName)"
    }

    /// 实测记录只暴露成 [模型名: tok/s] 给推荐引擎，历史细节留在 benchRecords 里
    var benchmarks: [String: Double] { benchRecords.mapValues { $0.tps } }

    /// 估算公式的本机自校准状态（含真正生效的实测条数，供 UI 如实显示）
    var fitCalibration: FitCalibration {
        OnlineFitEngine.calibration(benchmarks: benchmarks, bandwidth: bandwidth ?? 0)
    }

    /// 云端模型没有本地权重，跑实测没有意义，也不占磁盘
    func isCloud(_ m: InstalledModel) -> Bool { manifest(m.name)?.remote ?? false }

    var ollamaPath: String? { engines.first(where: { $0.name == "Ollama" && $0.ready })?.path }

    /// 已就绪的文生图后端（ComfyUI 或 stable-diffusion.cpp），Ollama 跑不了图
    var imageBackends: [Engine] {
        engines.filter { ($0.name == "ComfyUI" || $0.name == "stable-diffusion.cpp") && $0.ready }
    }

    /// 文生图后端是否至少有一个可用
    var hasImageBackend: Bool { !imageBackends.isEmpty }

    /// 可用于权重的统一内存预算：取 Metal 建议工作集与 80% 物理内存的较小值
    var budgetGB: Double {
        let m = hw.metalWorkingSetGB > 0 ? hw.metalWorkingSetGB : hw.ramGB * 0.75
        return min(m, hw.ramGB * 0.80)
    }

    /// 推荐引擎（纯逻辑，见 Advisor.swift）
    var advisor: Advisor {
        Advisor(budgetGB: budgetGB,
                bandwidth: bandwidth ?? 0,
                contextTokens: contextTokens,
                benchmarks: benchmarks,
                ctxOptions: ctxOptions)
    }

    /// 在线模型的「本机适配 + 性能」评估（纯逻辑，见 OnlineFit.swift）。
    /// - Parameters:
    ///   - weightGB: 已知的真实权重体积（非分片场景）
    ///   - siblings: 同仓库全部文件（含本文件），用于把分片模型的各片体积合并
    func onlineFit(_ name: String, weightGB: Double? = nil,
                   siblings: [(path: String, sizeGB: Double)]? = nil) -> OnlineFit? {
        var w = weightGB
        if let sib = siblings {
            w = OnlineFitEngine.totalWeightGB(name, siblings: sib)
        }
        return OnlineFitEngine.evaluate(name: name,
                                        weightGB: w,
                                        budgetGB: budgetGB,
                                        bandwidth: bandwidth ?? 0,
                                        context: contextTokens,
                                        benchmarks: benchmarks)
    }

    @Published var purpose: Purpose = .writing
    @Published var role: WorkRole = .researcher { didSet { saveSelection() } }
    /// 多选：场景通常不是一个 —— 写论文时同时在跑数据分析、还要看图表
    @Published var tasks: Set<WorkTask> = [.paper] { didSet { saveSelection() } }

    /// 按固定顺序展开（Set 无序，直接遍历会让芯片顺序在每次重绘时跳动）
    var pickedTasks: [WorkTask] { WorkTask.allCases.filter { tasks.contains($0) } }
    var blend: TaskBlend { TaskBlend(tasks: pickedTasks) }

    // MARK: - 选择持久化（下次打开还是上次那套）

    private enum Pref {
        static let role = "mm.role"
        static let tasks = "mm.tasks"
    }

    private func saveSelection() {
        let d = UserDefaults.standard
        d.set(role.rawValue, forKey: Pref.role)
        d.set(pickedTasks.map { $0.rawValue }.joined(separator: ","), forKey: Pref.tasks)
    }

    func restoreSelection() {
        let d = UserDefaults.standard
        // 先把两个值都读出来再赋值：role 的 didSet 会立刻回写一次，
        // 若边读边写，刚读到的 tasks 会被这次回写覆盖掉（曾因此丢过多选）。
        let savedRole = d.string(forKey: Pref.role)
        let savedTasks = d.string(forKey: Pref.tasks)

        let set = Set((savedTasks ?? "").split(separator: ",")
                        .compactMap { WorkTask(rawValue: String($0)) })
        if !set.isEmpty { tasks = set }
        if let r = savedRole, let rr = WorkRole(rawValue: r) { role = rr }
    }

    // MARK: - 实测记录持久化

    private static let benchKey = "mm.bench"

    private func saveBench() {
        guard let data = try? JSONEncoder().encode(Array(benchRecords.values)) else { return }
        UserDefaults.standard.set(data, forKey: Self.benchKey)
    }

    private func loadBench() {
        guard let data = UserDefaults.standard.data(forKey: Self.benchKey),
              let list = try? JSONDecoder().decode([BenchRecord].self, from: data) else { return }
        // 用合并而不是直接赋值：init 阶段 didSet 不会触发，但后续恢复时会
        benchRecords = Dictionary(uniqueKeysWithValues: list.map { ($0.model, $0) })
    }

    // MARK: - 长上下文测试记录持久化

    private static let lctxKey = "mm.lctx"

    private func saveLctx() {
        guard let data = try? JSONEncoder().encode(Array(lctxRecords.values)) else { return }
        UserDefaults.standard.set(data, forKey: Self.lctxKey)
    }

    private func loadLctx() {
        guard let data = UserDefaults.standard.data(forKey: Self.lctxKey),
              let list = try? JSONDecoder().decode([LctxRecord].self, from: data) else { return }
        lctxRecords = Dictionary(uniqueKeysWithValues: list.map { ($0.model, $0) })
    }

    // MARK: - 推理后端持久化

    private static let backendKey = "mm.backends"

    /// 首次启动时用探测到的端点做种子；之后完全以用户选择为准，
    /// 不再每次覆盖（否则用户手动改的端口会被「自动发现」冲掉）。
    private func loadBackends() {
        if let data = UserDefaults.standard.data(forKey: Self.backendKey),
           let list = try? JSONDecoder().decode([BackendEndpoint].self, from: data),
           !list.isEmpty {
            backends = list
        } else {
            let found = BackendRegistry.discover()
            backends = found.isEmpty ? [.ollama] : found
        }
        let saved = UserDefaults.standard.string(forKey: "mm.activeBackend") ?? ""
        if backends.contains(where: { $0.id == saved }) {
            activeBackendID = saved
        } else {
            activeBackendID = backends.first?.id ?? ""
        }
        // 启动就探一次，否则卡片会一直停在「未探测」，
        // 而「连不上」和「没探过」在界面上长得一样。
        probeBackends()
    }

    private func saveBackends() {
        guard let data = try? JSONEncoder().encode(backends) else { return }
        UserDefaults.standard.set(data, forKey: Self.backendKey)
    }

    /// 探测所有端点的健康状态。连不上 / 401 / 路径错要能区分开——
    /// 这三种在界面上是完全不同的处置方式。
    func probeBackends() {
        let list = backends
        for e in list { backendHealth[e.id] = "探测中…" }
        Task {
            for e in list {
                let h = await LLMBackend(e).health()
                await MainActor.run {
                    self.backendHealth[e.id] = (h.ok ? "✓ " : "✗ ") + h.detail
                }
            }
        }
    }

    /// 拉一次远端模型清单，合并进「已装」列表（仅 OpenAI 兼容端点需要：
    /// 那些模型不在 Ollama 的 manifests 里）。
    @Published var remoteModels: [String: [BackendModelInfo]] = [:]

    func refreshRemoteModels(_ e: BackendEndpoint) {
        Task {
            do {
                let ms = try await LLMBackend(e).listModels()
                await MainActor.run {
                    let chatable = ms.filter { $0.chatCapable }
                    let ids = chatable.map(\.id)
                    self.remoteModels[e.id] = ms
                    self.backendHealth[e.id] = chatable.count == ms.count
                        ? "✓ \(ms.count) 个模型 · \(e.kind.label)"
                        : "✓ \(chatable.count)/\(ms.count) 个可对话 · \(e.kind.label)"
                    // 清单是异步拉回来的：切后端那一刻还看不到模型名，
                    // chatModel 会被清空。这里补一次回填，否则用户要手动再选。
                    if e.id == self.activeBackendID, self.chatModel.isEmpty,
                       let first = ids.first {
                        self.chatModel = first
                        if self.agentModel.isEmpty { self.agentModel = first }
                    }
                }
            } catch {
                await MainActor.run { self.backendHealth[e.id] = "✗ \(error.localizedDescription)" }
            }
        }
    }

    /// 新增一个 OpenAI 兼容端点。优先用 oMLX 配置里的真实端口与 key；
    /// 没有就落到 8080（常见默认），让用户自己改。
    func addOpenAIEndpoint() {
        let base = BackendRegistry.omlxFromSettings()
        var n = 1
        var id = "openai-\(n)"
        while backends.contains(where: { $0.id == id }) { n += 1; id = "openai-\(n)" }
        let e = BackendEndpoint(
            id: id, label: "OpenAI 兼容 \(n)", kind: .openAICompat,
            baseURL: base?.baseURL ?? "http://127.0.0.1:\(BackendRegistry.suggestFreePort())",
            apiKey: base?.apiKey ?? "",
            note: base != nil ? "端口与 key 取自 ~/.omlx/settings.json" : "手填")
        backends.append(e)
        activeBackendID = id
        probeBackends()
        refreshRemoteModels(e)
    }

    func removeBackend(_ id: String) {
        backends.removeAll { $0.id == id }
        if activeBackendID == id { activeBackendID = backends.first?.id ?? "" }
    }

    /// 改端点字段（端口 / key / 名称）。改完立刻重新探测，避免界面显示旧状态。
    func updateBackend(_ id: String, mutate: (inout BackendEndpoint) -> Void) {
        guard let i = backends.firstIndex(where: { $0.id == id }) else { return }
        var e = backends[i]
        mutate(&e)
        backends[i] = e
        backendHealth[id] = "探测中…"
        Task {
            let h = await LLMBackend(e).health()
            await MainActor.run { self.backendHealth[id] = (h.ok ? "✓ " : "✗ ") + h.detail }
        }
    }

    func need(_ m: LocalModel, ctx: Int? = nil) -> Double { advisor.need(m, ctx: ctx) }
    func level(_ m: LocalModel) -> FitLevel { advisor.level(m) }
    func ratio(_ m: LocalModel) -> Double { advisor.ratio(m) }
    func estTokS(_ m: LocalModel) -> Double { advisor.estTokS(m) }
    func maxContext(_ m: LocalModel) -> Int { advisor.maxContext(m) }
    func match(_ p: Purpose) -> (Advice, String)? { advisor.match(p) }
    func topMatches(_ p: Purpose, limit: Int = 3) -> [Advice] { advisor.topMatches(p, limit: limit) }

    var ranked: [Advice] {
        let base = advisor.ranked(category: category)
        // 「只看长上下文通过」：仅保留在长上下文测试中答对的模型
        guard lctxOnly else { return base }
        return base.filter { lctxRecords[$0.model.name]?.passed == true }
    }
    func taskMatches(_ b: TaskBlend, limit: Int = 4) -> [Advice] { advisor.taskMatches(b, limit: limit) }
    func taskMatchesWithReport(_ b: TaskBlend, limit: Int = 4) -> ([Advice], GateReport) {
        advisor.taskMatchesWithReport(b, limit: limit)
    }
    func taskReason(_ b: TaskBlend, _ a: Advice) -> String { advisor.taskReason(b, a) }
    func capabilityScore(_ m: LocalModel, _ b: TaskBlend) -> Double { advisor.capabilityScore(m, b) }
    func taskScore(_ m: LocalModel, _ b: TaskBlend) -> Double { advisor.taskScore(m, b) }
    var sweetSpot: String { advisor.sweetSpot }
    var fitCount: Int { advisor.fitCount(Catalog.all) }

    // MARK: - 任务选择

    func toggleTask(_ t: WorkTask) {
        if tasks.contains(t) {
            // 至少保留一个：全空会让整个推荐页没有结论，比"选错"更糟
            guard tasks.count > 1 else {
                toast = "至少保留一个任务；想换就先点中意的那个，再取消这个"
                return
            }
            tasks.remove(t)
        } else {
            tasks.insert(t)
        }
    }

    func pickRole(_ r: WorkRole) {
        role = r
        // 角色切换：保留仍属于新角色的已选任务；一个都不剩就取该角色第一个
        let keep = tasks.intersection(Set(r.tasks))
        // prefix(1) 而不是 r.tasks[0]：以后若新增一个暂时没配任务的角色，也不会崩
        tasks = keep.isEmpty ? Set(r.tasks.prefix(1)) : keep
    }

    // MARK: - 加载

    func boot() {
        restoreSelection()
        engines = Runtime.detect()
        DispatchQueue.global(qos: .userInitiated).async {
            let h = Probe.probe()
            let b = Probe.measureBandwidth()
            let inst = Runtime.installed(ollamaPath: self.ollamaPathSnapshot())
            DispatchQueue.main.async {
                self.hw = h
                self.bandwidth = b > 1 ? b : nil
                self.installed = inst
            }
        }
    }

    private nonisolated func ollamaPathSnapshot() -> String? { Sh.find("ollama") }

    func measureBandwidth() {
        measuring = true
        DispatchQueue.global(qos: .userInitiated).async {
            let b = Probe.measureBandwidth()
            DispatchQueue.main.async {
                self.bandwidth = b > 1 ? b : nil
                self.measuring = false
            }
        }
    }

    func refreshInstalled() {
        let p = ollamaPath
        DispatchQueue.global(qos: .userInitiated).async {
            let list = Runtime.installed(ollamaPath: p)
            DispatchQueue.main.async { self.installed = list }
        }
    }

    // MARK: - 动作

    func runPull(_ tag: String) {
        guard let p = ollamaPath else { toast = "未检测到 Ollama"; return }
        guard pullProc == nil else { toast = "已有模型在拉取中，请先等它完成或取消"; return }
        busy = "拉取 \(tag)"
        log = ""
        pullTag = tag
        pullLayer = nil
        pullVerifying = false
        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: p)
            proc.arguments = ["pull", tag]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            DispatchQueue.main.async { self.pullProc = proc }

            // 残留缓冲：ollama pull 的进度用 \r（回车）覆盖刷新、\n 才换行，
            // 所以 stdout 里大量内容是被 \r 黏在一起的"覆盖序列"。这里同时按 \r 和 \n
            // 切段，只把每段里的最新一条进度交给解析；段尾不完整则留在 rest 等下一块拼。
            var rest = ""
            pipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                guard !d.isEmpty, let s = String(data: d, encoding: .utf8) else { return }
                let chunk = rest + s
                rest = ""
                // 用 \r 或 \n 作为段边界；覆盖动画里只有最后一个 \r 之后才是"当前"进度
                var segs = chunk.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
                // 若 chunk 不是以 \r/\n 结尾，最后一段不完整，留下次拼，且不参与本次解析
                if !chunk.hasSuffix("\r") && !chunk.hasSuffix("\n") {
                    if let last = segs.last, !last.isEmpty {
                        rest = last
                        segs.removeLast()
                    }
                }
                for seg in segs {
                    let line = seg.trimmingCharacters(in: .whitespaces)
                    guard !line.isEmpty else { continue }
                    DispatchQueue.main.async { self.consumePullLine(line) }
                }
            }
            try? proc.run()
            proc.waitUntilExit()
            pipe.fileHandleForReading.readabilityHandler = nil
            let code = proc.terminationStatus
            DispatchQueue.main.async {
                self.pullProc = nil
                let ok = code == 0
                self.pullTag = nil
                self.pullLayer = nil
                self.pullVerifying = false
                self.busy = nil
                self.log += ok
                    ? "\n[完成] \(tag) 拉取成功\n"
                    : "\n[失败] \(tag) 退出码 \(code)。中断未完成的部分已保留，重新点「拉取」即可断点续传。\n"
                if ok {
                    // 自动装载：刷新已装列表后，直接落到对话页签并选中该模型
                    self.refreshInstalled()
                    self.toast = "\(tag) 已就绪，已为你切到「对话」可直接用"
                    // refreshInstalled 是异步的，稍等列表回来再切页签选中
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        guard let m = self.installed.first(where: { $0.name == tag }) else { return }
                        self.chatModel = m.name
                        self.tab = .chat
                    }
                }
            }
        }
    }

    /// 取消当前拉取。Ollama 会在当前层下完后退出，已下载层全部保留，下次拉取自动续传。
    func cancelPull() {
        guard let proc = pullProc else { return }
        proc.terminate()
        log += "\n[取消] 已请求中断，当前层完成后停止；已下载部分保留，可断点续传。\n"
    }

    /// 解析 ollama pull 的每一行输出，更新进度状态。
    /// 已知格式（Ollama 0.40.x）：
    ///   pulling c5396e06af29:  13% ▕██     ▏  52 MB/397 MB  17 MB/s  19s
    ///   pulling manifest
    ///   pulling 8934d96d3f08: 100% ▕█████▏ 397 MB
    ///   verifying sha256 digest
    ///   writing manifest
    ///   success
    private func consumePullLine(_ raw: String) {
        // 清掉 Ollama 的 ANSI 控制码（如 \u{1B}[?25l 隐藏光标），否则日志出现乱码
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.contains("\u{1B}") {
            line = line.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[a-zA-Z]", with: "",
                                             options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        guard !line.isEmpty else { return }

        if line.hasPrefix("pulling manifest") || line.hasPrefix("writing manifest")
            || line.hasPrefix("success") || line.hasPrefix("verifying")
            || line.hasPrefix("Error") || line.hasPrefix("error") {
            // 关键事件才进日志；进度条（pulling <hash>: …）是 \r 覆盖的动画，
            // 若每段都写日志会灌入几千条重复行，这里只留里程碑。
            self.log += line + "\n"
        }

        if line.hasPrefix("pulling manifest") || line.hasPrefix("writing manifest")
            || line.hasPrefix("success") {
            return
        }
        if line.hasPrefix("verifying") {
            self.pullVerifying = true
            return
        }

        // pulling <hash>: <pct>% ▕...▏ <done>/<total> <speed> <eta>
        if line.hasPrefix("pulling ") {
            let body = String(line.dropFirst("pulling ".count))
            // 层 hash 冒号后的部分
            let parts = body.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return }
            let hash = String(parts[0]).trimmingCharacters(in: .whitespaces)
            let rest = String(parts[1])

            // 百分比
            var pct = 0.0
            if let r = rest.range(of: #"\d{1,3}%"#, options: .regularExpression),
               let v = Double(String(rest[r]).dropLast()) {
                pct = v / 100.0
            }
            // 大小：done/total
            var done = "", total = ""
            if let r = rest.range(of: #"\d+(\.\d+)?\s*[KMGTP]?B\s*/\s*\d+(\.\d+)?\s*[KMGTP]?B"#, options: .regularExpression) {
                let pair = String(rest[r]).split(separator: "/")
                if pair.count == 2 {
                    done = pair[0].trimmingCharacters(in: .whitespaces)
                    total = pair[1].trimmingCharacters(in: .whitespaces)
                }
            }
            // 速度与剩余时间
            var speed = "", eta = ""
            if let r = rest.range(of: #"\d+(\.\d+)?\s*[KMGTP]?B/s"#, options: .regularExpression) {
                speed = String(rest[r])
            }
            if let r = rest.range(of: #"\d+[smh](?=\s|$)"#, options: .regularExpression) {
                eta = String(rest[r])
            }

            self.pullVerifying = false
            self.pullLayer = (hash: hash, pct: pct, done: done, total: total, speed: speed, eta: eta)
        }
    }

    func openHF(_ name: String) {
        // 不跳出应用：跳转到「在线模型」页签并预填搜索词，应用内搜魔搭（国内直连）
        hfQuery = name
        tab = .online
        searchHF()
    }

    /// 在应用内搜索 GGUF 模型（HuggingFace + 魔搭双源，不跳浏览器）。
    /// 双源独立容错：一个源失败不拖垮另一个。
    func searchHF() {
        let q = hfQuery
        hfSearching = true
        hfError = nil
        Task {
            async let hf: [HFModel]? = try? HFSearch.search(q, format: modelFormat, limit: 50)
            async let ms: [MSModel]? = try? MSSearch.search(q, format: modelFormat, limit: 50)
            let (hfR, msR) = await (hf, ms)

            await MainActor.run {
                self.hfSearching = false
                self.hfSearched = true
                if let r = hfR { self.hfResults = r }
                if let r = msR { self.msResults = r }
                if hfR == nil && msR == nil {
                    self.hfError = "双源都失败。HuggingFace 源默认走 hf-mirror 镜像（可用 HF_ENDPOINT 改），魔搭直连，请检查网络。"
                } else if hfR == nil || msR == nil {
                    self.hfError = "部分源失败：\(hfR == nil ? "HuggingFace" : "魔搭") 未返回结果。"
                } else {
                    self.hfError = nil
                }
            }
        }
    }

    /// 打开某个 HF 模型的详情页（浏览器）。与搜索/下载共用站点根，并且要转义仓库名。
    func openHFModel(_ modelId: String) {
        if let u = URL(string: "\(HFSearch.root)/\(urlPathEscape(modelId))") {
            NSWorkspace.shared.open(u)
        }
    }

    /// 把某个 HF 模型仓库的 .gguf 文件下载到本地（走 huggingface-cli 或直链）。
    /// 这里用 `huggingface-cli download`（若装了）或引导用户手动下。
    /// 通过 HF_ENDPOINT 让 huggingface-cli 走 hf-mirror 镜像，否则国内直连会失败。
    func downloadHF(_ modelId: String) {
        let p = Sh.find("huggingface-cli") ?? Sh.find("hf")
        if let cli = p {
            busy = "下载 \(modelId)"
            log = ""
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: cli)
                proc.arguments = ["download", modelId, "--include", "*.gguf"]
                var env = ProcessInfo.processInfo.environment
                // 用户若自己指定了 HF_ENDPOINT（官方站/自建镜像），不要覆盖掉；
                // 否则给 CLI 一个与应用内搜索一致的默认站点。
                if env["HF_ENDPOINT"]?.isEmpty ?? true {
                    env["HF_ENDPOINT"] = HFSearch.root
                }
                proc.environment = env
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = pipe
                pipe.fileHandleForReading.readabilityHandler = { h in
                    let d = h.availableData
                    if !d.isEmpty, let s = String(data: d, encoding: .utf8) {
                        DispatchQueue.main.async { self.log += s }
                    }
                }
                try? proc.run()
                proc.waitUntilExit()
                pipe.fileHandleForReading.readabilityHandler = nil
                DispatchQueue.main.async {
                    self.busy = nil
                    let ok = proc.terminationStatus == 0
                    self.log += ok ? "\n[完成] 已下载 \(modelId)\n" : "\n[失败] 退出码 \(proc.terminationStatus)\n"
                    if ok { self.toast = "已下载 \(modelId)，可到「导入 GGUF」注册" }
                }
            }
        } else {
            // 未装 huggingface-cli，引导安装或去网页下
            openHFModel(modelId)
            toast = "未检测到 huggingface-cli。已打开网页，可在 Files 里下 GGUF 后用「导入 GGUF」注册（或 pip install -U huggingface_hub）"
        }
    }

    // MARK: - 魔搭应用内直下

    /// 打开某个魔搭仓库的文件列表弹层（点「下载」时调用）。
    func listMSFiles(_ model: MSModel) {
        msListing = MSListing(org: model.path, name: model.name, model: model)
        msFiles = []
        msFilesLoading = true
        Task {
            do {
                let files = try await MSDownload.listFiles(org: model.path, name: model.name, format: modelFormat)
                await MainActor.run {
                    self.msFiles = files
                    self.msFilesLoading = false
                }
            } catch {
                await MainActor.run {
                    self.msFilesLoading = false
                    self.toast = "读取文件列表失败：\(error.localizedDescription)"
                }
            }
        }
    }

    /// 下载目录：~/Downloads/MindModel（不存在则建）。
    static func downloadDir() -> URL {
        let dl = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = dl.appendingPathComponent("MindModel", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 应用内直下魔搭的某个 .gguf 文件，完成后自动解析并加入导入列表。
    /// 多文件（两件套）并行下载，每个文件内部再按大小自动多线程分段，进度聚合到总进度条。
    func downloadMSFile(_ file: MSFile) {
        guard let listing = msListing else { return }
        // 下载中不并发：已有下载进行时，忽略新的点击（避免进度互相覆盖）
        if msDownloading != nil {
            toast = "已有文件在下载，请稍候"
            return
        }
        // 辅助文件（imatrix/tokenizer）不是模型，禁止下载
        if file.isAux {
            toast = "「\(file.path)」是校准/辅助文件，不是模型，无需下载"
            return
        }
        // 非 GGUF（如 safetensors 原始权重）无法直接导入 Ollama，给明确提示
        if !file.isGGUF {
            toast = "「\(file.path)」是原始权重（非 GGUF），需转换后才能导入，本应用暂不支持"
            return
        }
        let dir = Self.downloadDir()

        // 智能配对：多模态模型需要「主模型 + 投影器」两件套。
        // 点投影器 → 自动带上同仓库最大的主模型；点主模型 → 自动带上配套投影器。
        let targetFiles = Self.pairFiles(files: msFiles, clicked: file)

        msDownloadTask = Task {
            let totalBytes = targetFiles.reduce(Int64(0)) { $0 + $1.size }
            msDownloading = (path: "正在下载 \(targetFiles.count) 个文件", received: 0, total: totalBytes)
            msFileProgress = Dictionary(uniqueKeysWithValues: targetFiles.map { ($0.path, (received: Int64(0), total: $0.size)) })

            // 下载开始即持久化记录（供重启后断点续传）
            for f in targetFiles {
                if let u = MSDownload.directURL(org: listing.org, name: listing.name, filePath: f.path) {
                    DownloadStore.upsert(DownloadRecord(
                        fileName: (f.path as NSString).lastPathComponent,
                        remoteURL: u.absoluteString, totalSize: f.size,
                        source: "ms", createdAt: Int64(Date().timeIntervalSince1970),
                        sha256: f.sha256))
                }
            }

            // 线程安全进度聚合（actor）。每个文件一个 key（用文件路径的哈希作索引）。
            let meter = ProgressMeter(total: totalBytes) { sum, tot in
                Task { @MainActor in
                    self.msDownloading = (path: "正在下载 \(targetFiles.count) 个文件", received: sum, total: tot)
                    self.updateSpeed(received: sum, total: tot)
                }
            }
            // 文件名 -> meter key 的映射，供各文件 onProgress 回调定位
            let keyOf: [String: Int] = Dictionary(uniqueKeysWithValues: targetFiles.enumerated().map { ($1.path, $0) })

            // 并行下载所有文件（两件套同时下，而非顺序排队）
            var results: [(MSFile, Result<URL, Error>)] = []
            do {
                try await withThrowingTaskGroup(of: (MSFile, Result<URL, Error>).self) { group in
                    for f in targetFiles {
                        group.addTask {
                            let key = keyOf[f.path] ?? 0
                            do {
                                let saved = try await MSDownload.download(
                                    org: listing.org, name: listing.name, filePath: f.path, to: dir
                                ) { recv, total in
                                    // 单文件进度 → 写细粒度进度 + 累加到总进度
                                    Task { @MainActor in
                                        self.msFileProgress[f.path] = (received: recv, total: total)
                                    }
                                    Task { await meter.report(key, received: recv) }
                                }
                                return (f, .success(saved))
                            } catch {
                                return (f, .failure(error))
                            }
                        }
                    }
                    for try await r in group {
                        results.append(r)
                    }
                }
            } catch {
                // 组整体取消/抛出
            }

            // 结果汇总
            let cancelled = Task.isCancelled
            let failures = results.filter { if case .failure = $0.1 { return true }; return false }
            let downloaded = results.compactMap { r -> URL? in
                if case .success(let u) = r.1 { return u }; return nil
            }

            // 下载成功 → 后台做 SHA256 校验（大文件，不阻塞主线程），并准备历史记录
            var verifyResults: [String: String] = [:]   // fileName -> 校验结果文案（空=通过/无法校验）
            if !cancelled && failures.isEmpty {
                for r in results {
                    guard case .success(let url) = r.1 else { continue }
                    let expected = r.0.sha256
                    if let ok = MSDownload.verify(url, sha256: expected) {
                        if !ok {
                            verifyResults[r.0.path] = "SHA256 校验失败，文件可能损坏"
                        }
                    }
                    // 写历史记录
                    let rec = HistoryRecord(
                        fileName: url.lastPathComponent,
                        source: "ms", totalSize: r.0.size,
                        sha256: expected,
                        completedAt: Int64(Date().timeIntervalSince1970))
                    HistoryStore.upsert(rec)
                }
            }

            await MainActor.run {
                self.msDownloading = nil
                self.msFileProgress = [:]
                self.msDownloadTask = nil
                self.resetSpeed()
                if cancelled {
                    self.toast = "已取消下载，已下完的部分保留（可续传）"
                    self.refreshResumeRecords()
                    return
                }
                if !failures.isEmpty {
                    let msgs = failures.map { r -> String in
                        if case .failure(let e) = r.1 { return "\(r.0.path): \(self.errText(e))" }
                        return r.0.path
                    }
                    self.toast = "下载失败：\(msgs.joined(separator: "；"))（已下部分保留，可续传）"
                    self.refreshResumeRecords()
                    return
                }
                // 全部成功：清理这些文件的下载记录
                for f in targetFiles {
                    DownloadStore.remove((f.path as NSString).lastPathComponent)
                }
                self.refreshResumeRecords()
                self.refreshDownloadHistory()
                let names = downloaded.map { $0.path }
                let extra = targetFiles.count > 1 ? "（已并行下载 \(targetFiles.count) 个文件）" : ""
                let verifyMsg = verifyResults.isEmpty ? "" : "；" + verifyResults.values.joined(separator: "；")
                self.toast = "已下载\(extra)，正在解析…\(verifyMsg)"
                // 一次性把主模型+投影器都传给 loadGGUF，由 assemble 自动配对成完整多模态模型
                self.loadGGUF(paths: names)
            }
        }
    }

    private func errText(_ e: Error) -> String {
        (e as? CancellationError) != nil ? "已取消" : e.localizedDescription
    }

    /// 取消魔搭应用内直下（已下载部分保留，可重新下载续传）。
    func cancelMSDownload() {
        msDownloadTask?.cancel()
        msDownloadTask = nil
        msDownloading = nil
        msFileProgress = [:]
        refreshResumeRecords()
        toast = "已请求取消下载，已下部分保留，可续传"
    }

    /// 暂停当前下载（保留半截文件与记录，可随时恢复续传）。
    func pauseDownload() {
        downloadPaused = true
        msDownloadTask?.cancel()
        msDownloadTask = nil
        hfDownloadTask?.cancel()
        hfDownloadTask = nil
        msDownloading = nil
        hfDownloading = nil
        msFileProgress = [:]
        hfFileProgress = [:]
        resetSpeed()
        refreshResumeRecords()
        toast = "已暂停下载，可稍后从断点恢复"
    }

    /// 恢复下载：恢复 resumeRecords 里的全部未完成任务（逐个续传）。
    func resumeAllDownloads() {
        downloadPaused = false
        let records = resumeRecords
        guard !records.isEmpty else {
            toast = "没有可恢复的下载"
            return
        }
        for rec in records {
            resumeDownload(rec)
        }
        toast = "已恢复 \(records.count) 个下载"
    }

    /// 无人值守抓取单个配套文件（mmproj / MTP head 等）。
    /// 走与在线模型下载完全相同的 MSDownload.download（Range 分段 + 断点续传 +
    /// 停滞看门狗），避免外部 curl 在受管网络里被限速或改写 Range。
    func fetchDirect(url: URL, saveName: String) {
        Task {
            do {
                let saved = try await MSDownload.download(
                    url: url, saveName: saveName, to: Self.downloadDir()
                ) { recv, total in
                    Task { @MainActor in
                        self.msDownloading = (path: "配套文件 \(saveName)", received: recv, total: total)
                    }
                }
                await MainActor.run {
                    self.msDownloading = nil
                    self.toast = "配套文件下载完成 \(saveName)"
                    print("MM_FETCH_DONE \(saved.path)")
                }
            } catch {
                await MainActor.run {
                    self.msDownloading = nil
                    self.toast = "配套文件下载失败：\(error.localizedDescription)"
                    print("MM_FETCH_ERROR \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - 批量下载队列

    /// 把若干文件加入下载队列（去重：已存在同 fileName 的不重复加）。
    func enqueueDownloads(_ items: [QueueItem]) {
        for it in items {
            if !queueItems.contains(where: { $0.fileName == it.fileName }) {
                queueItems.append(it)
            }
        }
        toast = "已加入 \(items.count) 个文件到队列（共 \(queueItems.count) 个）"
        if !queueRunning {
            startQueue()
        }
    }

    /// 把魔搭文件列表里勾选的文件加入队列。
    func enqueueMSSelected() {
        guard let listing = msListing else { return }
        let selected = msFiles.filter { msSelected.contains($0.path) && !$0.isAux && $0.isGGUF }
        guard !selected.isEmpty else { toast = "请先勾选要下载的文件"; return }
        let items = selected.compactMap { f -> QueueItem? in
            guard let u = MSDownload.directURL(org: listing.org, name: listing.name, filePath: f.path) else { return nil }
            return QueueItem(id: f.path, fileName: (f.path as NSString).lastPathComponent,
                             totalSize: f.size, source: "ms", remoteURL: u.absoluteString, sha256: f.sha256)
        }
        enqueueDownloads(items)
        msSelected.removeAll()
    }

    /// 把 HF 文件列表里勾选的文件加入队列。
    func enqueueHFSelected() {
        guard let listing = hfListing else { return }
        let selected = hfFiles.filter { hfSelected.contains($0.path) && !$0.isAux && $0.isGGUF }
        guard !selected.isEmpty else { toast = "请先勾选要下载的文件"; return }
        let items = selected.compactMap { f -> QueueItem? in
            guard let u = f.downloadURL(modelId: listing.modelId) else { return nil }
            return QueueItem(id: f.path, fileName: (f.path as NSString).lastPathComponent,
                             totalSize: Int64(f.size), source: "hf", remoteURL: u.absoluteString, sha256: f.sha256)
        }
        enqueueDownloads(items)
        hfSelected.removeAll()
    }

    /// 打开模型详情弹层，异步抓取详情。
    func openModelDetail(_ m: MSModel) {
        detailModel = m
        modelDetail = nil
        detailLoading = true
        Task {
            let d = await MSDetail.fetch(path: m.path, name: m.name)
            await MainActor.run {
                self.modelDetail = d
                self.detailLoading = false
                if d == nil {
                    self.toast = "无法加载模型详情（可能网络受限）"
                }
            }
        }
    }

    /// 启动队列处理：顺序下载，一个完成自动下一个。
    func startQueue() {
        guard !queueRunning else { return }
        queueRunning = true
        queueTask = Task {
            while !queueItems.isEmpty {
                if Task.isCancelled { break }
                // 取第一个排队/失败可重试的项
                guard let idx = queueItems.firstIndex(where: { $0.status != .done }) else { break }
                let item = queueItems[idx]
                await MainActor.run {
                    self.queueItems[idx].status = .downloading
                    self.queueProgress = (fileName: item.fileName, received: 0, total: item.totalSize)
                }
                guard let url = URL(string: item.remoteURL) else {
                    await MainActor.run {
                        self.queueItems[idx].status = .failed("地址无效")
                        self.toast = "队列项地址无效：\(item.fileName)"
                    }
                    continue
                }
                do {
                    let saved = try await MSDownload.download(
                        url: url, saveName: item.fileName, to: Self.downloadDir()
                    ) { recv, total in
                        Task { @MainActor in
                            self.queueProgress = (fileName: item.fileName, received: recv, total: total)
                            self.updateSpeed(received: recv, total: total)
                        }
                    }
                    // 校验 + 历史
                    var verifyMsg = ""
                    if let ok = MSDownload.verify(saved, sha256: item.sha256), !ok {
                        verifyMsg = "；SHA256 校验失败，文件可能损坏"
                    }
                    HistoryStore.upsert(HistoryRecord(
                        fileName: item.fileName, source: item.source, totalSize: item.totalSize,
                        sha256: item.sha256, completedAt: Int64(Date().timeIntervalSince1970)))
                    await MainActor.run {
                        self.queueItems[idx].status = .done
                        self.queueProgress = nil
                        self.resetSpeed()
                        self.refreshDownloadHistory()
                        self.toast = "队列完成 \(item.fileName)\(verifyMsg)"
                        self.loadGGUF(paths: [saved.path])
                    }
                } catch {
                    if Task.isCancelled {
                        await MainActor.run {
                            self.queueItems[idx].status = .queued  // 取消 → 回到排队，可重试
                            self.queueProgress = nil
                            self.resetSpeed()
                        }
                        break
                    }
                    await MainActor.run {
                        self.queueItems[idx].status = .failed(error.localizedDescription)
                        self.queueProgress = nil
                        self.resetSpeed()
                        self.toast = "队列项失败 \(item.fileName)：\(error.localizedDescription)"
                    }
                }
            }
            await MainActor.run {
                self.queueRunning = false
                self.queueTask = nil
                self.queueProgress = nil
                self.resetSpeed()
                // 全部 done 后提示
                if !self.queueItems.isEmpty && self.queueItems.allSatisfy({ $0.status == .done }) {
                    self.toast = "队列全部下载完成"
                }
            }
        }
    }

    /// 暂停队列（当前项中断保留，其余保持排队）。
    func pauseQueue() {
        queueTask?.cancel()
        queueTask = nil
        queueRunning = false
        queueProgress = nil
        resetSpeed()
        // 把 downloading 的项还原为 queued
        for i in queueItems.indices where queueItems[i].status == .downloading {
            queueItems[i].status = .queued
        }
        toast = "已暂停队列，可继续"
    }

    /// 从队列移除一项（若正在下载则先停）。
    func removeQueueItem(_ id: String) {
        if queueItems.first(where: { $0.id == id })?.status == .downloading {
            queueTask?.cancel()
            queueTask = nil
            queueRunning = false
            queueProgress = nil
        }
        queueItems.removeAll { $0.id == id }
        if queueItems.isEmpty {
            queueProgress = nil
        }
    }

    /// 清空队列（已完成和排队的都清）。
    func clearQueue() {
        queueTask?.cancel()
        queueTask = nil
        queueRunning = false
        queueItems.removeAll()
        queueProgress = nil
        resetSpeed()
    }

    /// 配对决策：返回最终要下载的文件列表（已按「主模型在前、投影器在后」排序）。
    /// clicked 是投影器时自动补主模型；clicked 是主模型时自动补投影器（若有）。
    /// 辅助文件（imatrix/tokenizer）既非主模型也非投影器，一律排除，不参与配对。
    static func pairFiles(files: [MSFile], clicked: MSFile) -> [MSFile] {
        let projs = files.filter { $0.isProjector && !$0.isAux }
        let mains = files.filter { !$0.isProjector && !$0.isAux }

        if clicked.isProjector {
            // 点了投影器：投影器 + 同仓库最大的主模型
            let main = mains.max(by: { $0.size < $1.size })
            var out: [MSFile] = []
            if let m = main { out.append(m) }
            out.append(clicked)
            return out
        } else {
            // 点了主模型：主模型 + 若有投影器则带上（取最小的投影器，视觉投影器通常单一）
            var out: [MSFile] = [clicked]
            if let pj = projs.min(by: { $0.size < $1.size }), pj.path != clicked.path {
                out.append(pj)
            }
            return out
        }
    }

    // MARK: - HuggingFace 应用内直下

    /// 打开某个 HF 仓库的文件列表弹层（点「下载」时调用）。
    func listHFFiles(_ modelId: String) {
        hfListing = HFListing(modelId: modelId)
        hfFiles = []
        hfFilesLoading = true
        Task {
            do {
                let files = try await HFSearch.files(modelId, format: modelFormat)
                await MainActor.run {
                    self.hfFiles = files
                    self.hfFilesLoading = false
                }
            } catch {
                await MainActor.run {
                    self.hfFilesLoading = false
                    self.toast = "读取文件列表失败：\(error.localizedDescription)"
                }
            }
        }
    }

    /// 应用内直下 HF 仓库的某个 .gguf 文件（走 hf-mirror resolve 直链）。
    func downloadHFFile(_ file: HFFile) {
        guard let listing = hfListing else { return }
        if hfDownloading != nil || msDownloading != nil {
            toast = "已有文件在下载，请稍候"
            return
        }
        // 辅助文件（imatrix/tokenizer）不是模型，禁止下载，给出明确提示
        if file.isAux {
            toast = "「\(file.path)」是校准/辅助文件，不是模型，无需下载"
            return
        }
        // 非 GGUF（如 safetensors 原始权重）无法直接导入 Ollama
        if !file.isGGUF {
            toast = "「\(file.path)」是原始权重（非 GGUF），需转换后才能导入，本应用暂不支持"
            return
        }
        let dir = Self.downloadDir()

        // 智能配对：与魔搭一致，多模态两件套自动配齐
        let targetFiles = Self.pairHFFiles(files: hfFiles, clicked: file)

        hfDownloadTask = Task {
            let totalBytes = targetFiles.reduce(Int64(0)) { $0 + Int64($1.size) }
            hfDownloading = (path: "正在下载 \(targetFiles.count) 个文件", received: 0, total: totalBytes)
            hfFileProgress = Dictionary(uniqueKeysWithValues: targetFiles.map { ($0.path, (received: Int64(0), total: Int64($0.size))) })

            // 下载开始即持久化记录
            for f in targetFiles {
                if let u = f.downloadURL(modelId: listing.modelId) {
                    DownloadStore.upsert(DownloadRecord(
                        fileName: (f.path as NSString).lastPathComponent,
                        remoteURL: u.absoluteString, totalSize: Int64(f.size),
                        source: "hf", createdAt: Int64(Date().timeIntervalSince1970),
                        sha256: f.sha256))
                }
            }

            let meter = ProgressMeter(total: totalBytes) { sum, tot in
                Task { @MainActor in
                    self.hfDownloading = (path: "正在下载 \(targetFiles.count) 个文件", received: sum, total: tot)
                    self.updateSpeed(received: sum, total: tot)
                }
            }
            let keyOf: [String: Int] = Dictionary(uniqueKeysWithValues: targetFiles.enumerated().map { ($1.path, $0) })

            // 并行下载所有文件
            var results: [(HFFile, Result<URL, Error>)] = []
            do {
                try await withThrowingTaskGroup(of: (HFFile, Result<URL, Error>).self) { group in
                    for f in targetFiles {
                        guard let url = f.downloadURL(modelId: listing.modelId) else {
                            await MainActor.run { self.toast = "下载地址无效：\(f.path)" }
                            continue
                        }
                        group.addTask {
                            let key = keyOf[f.path] ?? 0
                            do {
                                let saved = try await MSDownload.download(
                                    url: url, saveName: (f.path as NSString).lastPathComponent, to: dir
                                ) { recv, total in
                                    Task { @MainActor in
                                        self.hfFileProgress[f.path] = (received: recv, total: total)
                                    }
                                    Task { await meter.report(key, received: recv) }
                                }
                                return (f, .success(saved))
                            } catch {
                                return (f, .failure(error))
                            }
                        }
                    }
                    for try await r in group {
                        results.append(r)
                    }
                }
            } catch {
                // 组整体取消/抛出
            }

            let cancelled = Task.isCancelled
            let failures = results.filter { if case .failure = $0.1 { return true }; return false }
            let downloaded = results.compactMap { r -> URL? in
                if case .success(let u) = r.1 { return u }; return nil
            }

            // 下载成功 → 后台做 SHA256 校验 + 写历史
            var verifyResults: [String: String] = [:]
            if !cancelled && failures.isEmpty {
                for r in results {
                    guard case .success(let url) = r.1 else { continue }
                    let expected = r.0.sha256
                    if let ok = MSDownload.verify(url, sha256: expected), !ok {
                        verifyResults[r.0.path] = "SHA256 校验失败，文件可能损坏"
                    }
                    HistoryStore.upsert(HistoryRecord(
                        fileName: url.lastPathComponent,
                        source: "hf", totalSize: Int64(r.0.size),
                        sha256: expected,
                        completedAt: Int64(Date().timeIntervalSince1970)))
                }
            }

            await MainActor.run {
                self.hfDownloading = nil
                self.hfFileProgress = [:]
                self.hfDownloadTask = nil
                self.resetSpeed()
                if cancelled {
                    self.toast = "已取消下载，已下完的部分保留（可续传）"
                    self.refreshResumeRecords()
                    return
                }
                if !failures.isEmpty {
                    let msgs = failures.map { r -> String in
                        if case .failure(let e) = r.1 { return "\(r.0.path): \(self.errText(e))" }
                        return r.0.path
                    }
                    self.toast = "下载失败：\(msgs.joined(separator: "；"))（已下部分保留，可续传）"
                    self.refreshResumeRecords()
                    return
                }
                for f in targetFiles {
                    DownloadStore.remove((f.path as NSString).lastPathComponent)
                }
                self.refreshResumeRecords()
                self.refreshDownloadHistory()
                let names = downloaded.map { $0.path }
                let extra = targetFiles.count > 1 ? "（已并行下载 \(targetFiles.count) 个文件）" : ""
                let verifyMsg = verifyResults.isEmpty ? "" : "；" + verifyResults.values.joined(separator: "；")
                self.toast = "已下载\(extra)，正在解析…\(verifyMsg)"
                self.loadGGUF(paths: names)
            }
        }
    }

    /// 取消 HF 应用内直下（已下载部分保留）。
    func cancelHFDownload() {
        hfDownloadTask?.cancel()
        hfDownloadTask = nil
        hfDownloading = nil
        hfFileProgress = [:]
        refreshResumeRecords()
        toast = "已请求取消下载，已下部分保留，可续传"
    }

    /// HF 版配对决策，逻辑与魔搭一致。辅助文件（imatrix/tokenizer）同样排除。
    static func pairHFFiles(files: [HFFile], clicked: HFFile) -> [HFFile] {
        let projs = files.filter { $0.isProjector && !$0.isAux }
        let mains = files.filter { !$0.isProjector && !$0.isAux }

        if clicked.isProjector {
            let main = mains.max(by: { $0.size < $1.size })
            var out: [HFFile] = []
            if let m = main { out.append(m) }
            out.append(clicked)
            return out
        } else {
            var out: [HFFile] = [clicked]
            if let pj = projs.min(by: { $0.size < $1.size }), pj.path != clicked.path {
                out.append(pj)
            }
            return out
        }
    }

    func openInstalledApp(_ name: String) {
        for e in engines where e.name == name && e.ready {
            // 命令行工具（如 sd/sd-server）不是可双击的应用，打开文档页而非文件
            if e.name == "stable-diffusion.cpp" || e.name == "llama.cpp" {
                if let u = URL(string: e.installURL) { NSWorkspace.shared.open(u) }
            } else if FileManager.default.fileExists(atPath: e.path) {
                // path 是真实可打开的文件/应用才 open；否则（如 Apple MLX 的"系统"）回退到文档页
                NSWorkspace.shared.open(URL(fileURLWithPath: e.path))
            } else if let u = URL(string: e.installURL) {
                NSWorkspace.shared.open(u)
            } else {
                toast = "\(name) 是系统内置引擎，无需单独打开"
            }
            return
        }
        if let e = engines.first(where: { $0.name == name }), let u = URL(string: e.installURL) {
            NSWorkspace.shared.open(u)
        }
    }

    // MARK: - GGUF

    func pickGGUF() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if let t = UTType(filenameExtension: "gguf") { panel.allowedContentTypes = [t] }
        panel.message = "选择 .gguf：只选主模型即可，投影器与其余分片会自动在同目录配对"
        if panel.runModal() == .OK { loadGGUF(paths: panel.urls.map { $0.path }) }
    }

    func loadGGUF(paths: [String], autoRegister: Bool = false) {
        guard !paths.isEmpty else { return }
        busy = "解析 GGUF 头部"
        let picked = paths
        DispatchQueue.global(qos: .userInitiated).async {
            var parsed: [String: GGUFInfo] = [:]
            for p in picked where parsed[p] == nil {
                if let info = GGUF.parse(path: p) { parsed[p] = info }
            }
            var items: [ImportItem] = []
            for p in picked {
                guard let info = parsed[p], !info.isProjector else { continue }
                let b = Self.assemble(info, parsed: parsed, picked: picked)
                items.append(ImportItem(bundle: b, name: OllamaName.normalize(info.fileName)))
            }
            if items.isEmpty {
                for p in picked {
                    guard let info = parsed[p], info.isProjector else { continue }
                    let b = Self.assembleProjectorOnly(info, parsed: parsed)
                    items.append(ImportItem(bundle: b, name: OllamaName.normalize(info.fileName)))
                }
            }
            DispatchQueue.main.async {
                // 路径级去重：下载完成会自动入队，用户再手动导入一次时
                // 不能再生成第二条（否则界面显示两个、合计体积翻倍）。
                let existing = Set(self.imports.map(\.path))
                let fresh = items.filter { !existing.contains($0.path) }
                self.imports.append(contentsOf: fresh)
                self.busy = nil
                if items.isEmpty {
                    self.toast = "未识别出主模型：若这是 mmproj 投影器，请同时选择同目录的主模型"
                } else if fresh.isEmpty {
                    self.toast = "这些文件已在导入队列里，未重复添加"
                } else {
                    self.toast = "已识别 \(fresh.count) 个模型"
                }
                if autoRegister && !fresh.isEmpty {
                    self.register(fresh.map(\.id))
                }
            }
        }
    }

    /// 同目录扫描：其余分片 + 所有 mmproj
    nonisolated static func scanSiblings(of path: String) -> (shards: [String], projectors: [String]) {
        let dir = (path as NSString).deletingLastPathComponent
        let me = (path as NSString).lastPathComponent
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.lowercased().hasSuffix(".gguf") }
        var shards: [String] = []
        if let sp = splitToken(me) {
            shards = files
                .filter { f in
                    guard let o = splitToken(f) else { return false }
                    return o.prefix == sp.prefix && o.count == sp.count
                }
                .sorted { (splitToken($0)?.no ?? 0) < (splitToken($1)?.no ?? 0) }
                .map { dir + "/" + $0 }
        }
        let projectors = files
            .filter { $0.lowercased().contains("mmproj") }
            .sorted()
            .map { dir + "/" + $0 }
        return (shards, projectors)
    }

    /// 文件名/架构上看像不像视觉模型（用于提示"缺投影器"，措辞保持保守）
    nonisolated static func looksVision(_ i: GGUFInfo) -> Bool {
        let n = i.fileName.lowercased()
        let a = i.arch.lowercased()
        if a.contains("clip") { return true }
        for t in ["-vl", "vl-", "vision", "llava", "mllama", "pixtral", "internvl", "minicpm-v", "gemma3"] {
            if n.contains(t) { return true }
        }
        return a == "llava" || a == "mllama" || a.contains("vl")
    }

    nonisolated static func assemble(_ info: GGUFInfo, parsed: [String: GGUFInfo], picked: [String]) -> ModelBundle {
        let sib = scanSiblings(of: info.path)
        var projectors = sib.projectors
        let userPicked = picked.filter { $0.lowercased().contains("mmproj") }
        for p in userPicked {
            projectors.removeAll { $0 == p }
            projectors.insert(p, at: 0)
        }
        if userPicked.isEmpty {
            // 同目录常有多个模型的 mmproj。旧实现 scanSiblings().sorted() 后取第一个，
            // 会把 mmproj-Qwen3.8-Flash-Next-BF16 配给 Qwen4 主模型，导致
            // "mismatch between text model (n_embd = 2048) and mmproj (n_embd = 2560)"，
            // ollama 加载直接 500。先按文件名公共前缀排序，让同族投影器优先。
            projectors.sort {
                projectorScore($0, main: info.fileName) > projectorScore($1, main: info.fileName)
            }
        }

        // 硬校验：投影器输出维度必须等于主模型 embedding_length。
        // 两边都读到值且不相等 → 配上去必然 500，直接跳过；纯文本能力仍可用。
        // 读不到 projection_dim 的旧式投影器不误杀，交给注册后的试跑验证兜底。
        var pj: GGUFInfo? = nil
        var note: String? = nil
        for cand in projectors where FileManager.default.fileExists(atPath: cand) {
            guard let gi = parsed[cand] ?? GGUF.parse(path: cand) else { continue }
            if info.embeddingLength > 0, gi.projectionDim > 0,
               gi.projectionDim != info.embeddingLength {
                note = "已跳过 \((cand as NSString).lastPathComponent)：投影维度 \(gi.projectionDim) ≠ 主模型 \(info.embeddingLength)，配上去会报 500"
                continue
            }
            if userPicked.isEmpty, projectorScore(cand, main: info.fileName) < 5 {
                // 文件名差异过大且没有用户显式指定：宁可不配，也不能乱配
                note = "同目录投影器与主模型不像同一族，未自动配对；需要视觉能力请手动指定"
                continue
            }
            pj = gi
            break
        }
        var b = ModelBundle(main: info, projector: pj, shards: sib.shards)
        b.suspectVision = looksVision(info)
        b.missingProjector = b.suspectVision && pj == nil
        b.projectorNote = pj == nil ? note : nil
        return b
    }

    nonisolated static func commonPrefix(_ a: String, _ b: String) -> Int {
        let x = Array(a.lowercased()), y = Array(b.lowercased())
        var i = 0
        while i < x.count && i < y.count && x[i] == y[i] { i += 1 }
        return i
    }

    /// mmproj 与主模型文件名的公共前缀长度（去掉 mmproj- 前缀、统一小写）。
    /// 例：Qwen4-35B-A3B-Uncensored-Q8_0 对 Qwen4-35B-A3B-Uncensored-BF16 得 25，
    ///     对 Qwen3.8-Flash-Next-BF16 只有 4。
    nonisolated static func projectorScore(_ projectorPath: String, main: String) -> Int {
        let p = (projectorPath as NSString).lastPathComponent.lowercased()
            .replacingOccurrences(of: "mmproj-", with: "")
        return commonPrefix(p, main)
    }

    nonisolated static func assembleProjectorOnly(_ pj: GGUFInfo, parsed: [String: GGUFInfo]) -> ModelBundle {
        // 反向配对：同目录找主模型。mtp-*.gguf 是推测解码 draft head，不是主模型，
        // 旧实现 .sorted().first 既可能把它当主模型，也可能把别族模型配给这个投影器。
        let dir = (pj.path as NSString).deletingLastPathComponent
        let stem = (pj.path as NSString).lastPathComponent.lowercased()
            .replacingOccurrences(of: "mmproj-", with: "")
        let candidates = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter {
                let f = $0.lowercased()
                return f.hasSuffix(".gguf") && !f.contains("mmproj") && !f.hasPrefix("mtp-")
            }
            .sorted { commonPrefix($0, stem) > commonPrefix($1, stem) }
        var mainInfo: GGUFInfo? = nil
        var note: String? = nil
        for f in candidates {
            guard let gi = parsed[dir + "/" + f] ?? GGUF.parse(path: dir + "/" + f) else { continue }
            if pj.projectionDim > 0, gi.embeddingLength > 0,
               pj.projectionDim != gi.embeddingLength {
                note = "已跳过 \(f)：主模型维度 \(gi.embeddingLength) ≠ 投影器 \(pj.projectionDim)"
                continue
            }
            mainInfo = gi
            break
        }
        var b = ModelBundle(main: mainInfo ?? pj, projector: mainInfo == nil ? nil : pj, shards: [])
        b.missingProjector = mainInfo == nil
        b.onlyProjectorSelected = mainInfo == nil
        b.projectorNote = mainInfo == nil ? note : nil
        return b
    }

    // MARK: - 导入队列

    func renameImport(id: String, to name: String) {
        guard let i = imports.firstIndex(where: { $0.id == id }) else { return }
        imports[i].name = name
        if case .failed = imports[i].status { imports[i].status = .idle }
    }

    func removeImport(id: String) {
        // id 是实例级 UUID：只移除这一项。旧实现用文件路径当 id，
        // 重复登记时 removeAll 会把两条一起删掉。
        imports.removeAll { $0.id == id }
    }

    func clearImports() {
        imports.removeAll()
        queue.removeAll()
    }

    /// 同名模型是否已存在（注册会覆盖它）
    func nameTaken(_ name: String) -> Bool {
        installed.contains { $0.name == name }
    }

    /// 把这一项能注册吗——不能则返回原因，界面直接显示
    nonisolated static func blockReason(_ item: ImportItem, ollamaReady: Bool) -> String? {
        let b = item.bundle
        if !ollamaReady { return "未检测到 Ollama，先装好再导入" }
        if b.onlyProjectorSelected { return "只找到投影器，缺主模型文件" }
        if b.main.splitCount > 1 && b.shards.count < b.main.splitCount {
            return "分片不全（\(b.shards.count)/\(b.main.splitCount)），把其余分片放到同目录"
        }
        if let p = OllamaName.problem(item.name) { return "模型名不合法：\(p)" }
        return nil
    }

    @Published var queue: [String] = []
    private var pumping = false

    func register(_ paths: [String]) {
        let list = paths.isEmpty ? imports.filter { $0.status == .idle }.map { $0.id } : paths
        guard !list.isEmpty else { return }
        queue.append(contentsOf: list)
        pump()
    }

    private func pump() {
        guard !pumping else { return }
        guard !queue.isEmpty else {
            busy = nil
            let ok = imports.filter { if case .ok = $0.status { return true }; return false }.count
            if ok > 0 { toast = "已注册 \(ok) 个模型" }
            return
        }
        pumping = true
        let path = queue.removeFirst()
        runRegister(path) { [weak self] in
            guard let self else { return }
            self.pumping = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.pump() }
        }
    }

    private func setStatus(_ path: String, _ st: ImportStatus) {
        guard let i = imports.firstIndex(where: { $0.id == path }) else { return }
        imports[i].status = st
    }

    /// 生成 Modelfile 文本。注册与「自动降级重建」共用同一份逻辑，避免两处漂移。
    nonisolated static func modelfile(for b: ModelBundle, includeProjector: Bool) -> String {
        // 分片 GGUF：Ollama 不会按命名自动加载分片，必须在 Modelfile 里逐片写 FROM。
        // （单 FROM 指向第一片会报 "invalid split GGUF: has 1 shards, expected N"）
        let fromPaths: [String]
        if b.main.splitCount > 1 && b.shards.count >= b.main.splitCount {
            fromPaths = b.shards          // 已按分片序号升序
        } else {
            fromPaths = [b.main.path]
        }
        // 上下文：不超过模型原生长度，也不超过 32K（再大对多数机器是负担）
        let nativeCtx = b.main.contextLength
        let ctx = nativeCtx > 0 ? min(nativeCtx, 32768) : 8192
        var text = fromPaths.map { "FROM \($0)\n" }.joined()
        if includeProjector, let pj = b.projector { text += "FROM \(pj.path)\n" }
        text += "PARAMETER num_ctx \(ctx)\nPARAMETER temperature 0.8\n"
        return text
    }

    private func runRegister(_ path: String, done: @escaping () -> Void) {
        guard let item = imports.first(where: { $0.id == path }) else { done(); return }
        if let why = Self.blockReason(item, ollamaReady: ollamaPath != nil) {
            setStatus(path, .failed(why))
            done()
            return
        }
        guard let exe = ollamaPath else { done(); return }
        let b = item.bundle
        let name = item.name

        let text = Self.modelfile(for: b, includeProjector: true)
        let tmp = NSTemporaryDirectory() + "mindmodel-\(UUID().uuidString).Modelfile"
        try? text.write(toFile: tmp, atomically: true, encoding: .utf8)

        setStatus(path, .running)
        busy = "注册 \(name)"
        log = ""
        if b.projector != nil {
            log += "视觉投影器：\(b.projector?.path ?? "")\n"
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let r = Sh.exec(exe, ["create", name, "-f", tmp])
            try? FileManager.default.removeItem(atPath: tmp)
            DispatchQueue.main.async {
                self.log += r.text
                if r.code == 0 {
                    self.setStatus(path, .ok(name))
                    self.log += "\n[完成] ollama run \(name)\n"
                    self.refreshInstalled()
                    self.scanDisk()
                    // 注册成功 ≠ 能用：投影器不匹配要到加载时才 500。
                    // 立刻试跑一次，不行就自动去掉投影器重建成纯文本。
                    self.probeModel(name, bundle: b)
                } else {
                    self.setStatus(path, .failed(Self.shortReason(r.text, code: r.code)))
                    self.refreshInstalled()
                    self.scanDisk()
                }
                done()
            }
        }
    }

    // MARK: - 注册后试跑（注册成功不等于可用）

    @Published var verifyNote: [String: String] = [:]   // 模型名 → 试跑结果
    @Published var verifying = Set<String>()            // 正在试跑的模型名

    /// 用最小推理（num_predict=4）验证注册是否真的能跑。
    /// keep_alive=0：验证完立刻卸载，不把 55 GB 权重一直压在内存里。
    /// 命中投影器不匹配且手上有 bundle 时，自动去掉投影器重建纯文本版并复验。
    func probeModel(_ name: String, bundle: ModelBundle? = nil, attempt: Int = 1) {
        guard !name.isEmpty else { return }
        // 固定走 Ollama：试跑验的是 ollama create 的注册结果，换别的后端去验没有意义
        // （那个后端根本不认识这份注册）。所以这里用固定的 Ollama 端点，
        // 而不是 activeBackend。
        let be = LLMBackend(.ollama)
        verifying.insert(name)
        verifyNote[name] = "正在试跑…"

        Task {
            do {
                let r = try await be.complete(
                    model: name, prompt: "ping",
                    o: ChatOptions(temperature: 0, numPredict: 4, numCtx: 2048, keepAlive: 0),
                    timeout: 600)
                // 思考型模型可能 4 个 token 全用在思考上，response 是空串。
                // 只要产出了 token 就算跑得起来，不能因此判失败。
                let alive = !r.text.isEmpty || r.stats.outputTokens > 0
                if alive {
                    let tps = r.stats.decodeTokPerSec
                    await MainActor.run {
                        self.verifyNote[name] = tps > 0
                            ? String(format: "✓ 试跑可用 · %.0f tok/s", tps)
                            : "✓ 试跑可用"
                        self.verifying.remove(name)
                        self.log += "\n[试跑] \(name) 返回正常"
                        if tps > 0 {
                            self.log += String(format: "，%.1f tok/s", tps)
                            self.benchRecords[name] = BenchRecord(
                                model: name, tps: tps, prefill: 0,
                                tokens: r.stats.outputTokens, at: Date(),
                                note: "注册后试跑")
                        }
                        self.log += "\n"
                        print("MM_PROBE_RESULT \(name) OK \(self.verifyNote[name] ?? "")")
                        self.probeExitIfRequested()
                    }
                    return
                }
                throw BackendError.decode("返回里没有 response 字段")
            } catch {
                let raw = (error as? BackendError)?.errorDescription ?? error.localizedDescription
                let bad = raw.lowercased()
                let mismatch = bad.contains("mismatch") || bad.contains("mmproj") || bad.contains("n_embd")
                await MainActor.run {
                    if mismatch, attempt == 1, let b = bundle, b.projector != nil {
                        self.log += "\n[试跑] 投影器与主模型不匹配，自动去掉投影器重建纯文本版…\n"
                        self.rebuildPlain(name: name, bundle: b)
                        return
                    }
                    self.verifyNote[name] = "✗ 试跑失败：\(raw)"
                    self.verifying.remove(name)
                    print("MM_PROBE_RESULT \(name) FAIL \(raw)")
                    self.probeExitIfRequested()
                    self.log += "\n[试跑失败] \(raw.prefix(500))\n"
                }
            }
        }
    }

    /// 无人值守验证用：MM_PROBE_EXIT=1 时，试跑一有结论就退出进程，
    /// 让命令行能直接拿到 MM_PROBE_RESULT 而不必去 kill GUI。
    private func probeExitIfRequested() {
        guard ProcessInfo.processInfo.environment["MM_PROBE_EXIT"] == "1" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            fflush(stdout)
            exit(0)
        }
    }

    /// 去掉投影器重新注册，再试跑一次。只改 manifest，不删任何权重文件。
    private func rebuildPlain(name: String, bundle: ModelBundle) {
        guard let exe = ollamaPath else { verifying.remove(name); return }
        let text = Self.modelfile(for: bundle, includeProjector: false)
        let tmp = NSTemporaryDirectory() + "mindmodel-plain-\(UUID().uuidString).Modelfile"
        try? text.write(toFile: tmp, atomically: true, encoding: .utf8)
        verifyNote[name] = "投影器不兼容，正在回退纯文本…"
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Sh.exec(exe, ["create", name, "-f", tmp])
            try? FileManager.default.removeItem(atPath: tmp)
            DispatchQueue.main.async {
                self.log += r.text
                if r.code == 0 {
                    self.log += "\n[试跑] 已重建为纯文本注册，重新验证…\n"
                    self.refreshInstalled()
                    self.scanDisk()
                    self.probeModel(name, bundle: nil, attempt: 2)
                } else {
                    self.verifyNote[name] = "✗ 自动回退失败：\(Self.shortReason(r.text, code: r.code))"
                    self.verifying.remove(name)
                }
            }
        }
    }

    /// 把 ollama 的长输出压成一句能显示的原因
    nonisolated static func shortReason(_ text: String, code: Int32) -> String {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        for l in lines.reversed() where l.lowercased().contains("error") {
            return l.count > 90 ? String(l.prefix(90)) + "…" : l
        }
        if let last = lines.last { return last.count > 90 ? String(last.prefix(90)) + "…" : last }
        return "退出码 \(code)，没有输出"
    }

    // MARK: - 模型仓库

    enum ModelSort: String, CaseIterable, Identifiable {
        case size = "按体积"
        case name = "按名称"
        case time = "按时间"
        var id: String { rawValue }
    }

    /// 只读扫描 ollama 的 manifests 与 blobs，顺带产出体检结论
    func scanDisk() {
        auditing = true
        let budget = budgetGB
        DispatchQueue.global(qos: .utility).async {
            let d = ModelAudit.scan()
            let list = d.issues(budgetGB: budget)
            DispatchQueue.main.async {
                self.disk = d
                self.issues = list
                self.auditing = false
            }
        }
    }

    /// 有模型缺数据层时，manifest 引用关系不完整，「孤儿」判定就不可信。
    /// Ollama 自己遇到这种状态也会 "corrupt manifests detected, skipping prune"，
    /// 本应用必须同样停手，否则会把仍被引用的权重当垃圾删掉。
    /// 引用关系不可信就禁用回收。三种情况任一成立：
    /// 1) 有 manifest 声明的数据层找不到 blob；
    /// 2) 一个 manifest 都没读到却报出一堆「无主」blob（扫描失败最危险）；
    /// 3) `ollama list` 里的模型数比能读到的 manifest 多（清单没读全）。
    /// 宁可保守禁用，也不能把正在用的权重当垃圾。
    var hasBrokenManifest: Bool {
        if disk.manifests.isEmpty { return !disk.orphanBlobs.isEmpty }
        if disk.manifests.contains(where: { !$0.missing.isEmpty }) { return true }
        if installed.count > disk.manifests.count { return true }
        return false
    }

    /// 回收入口只做检查 + 弹二次确认，绝不直接删。
    func reclaimOrphans() {
        let blobs = disk.orphanBlobs
        guard !blobs.isEmpty else {
            toast = "没有可回收的无主数据块"
            return
        }
        guard !hasBrokenManifest else {
            toast = "引用关系不完整，已禁止回收：模型清单没读全或有缺层，此时「无主」判定不可信"
            return
        }
        confirmReclaim = true
    }

    /// 确认后执行：移入废纸篓（可恢复），不再用 removeItem 直接抹掉。
    func performReclaim() {
        let blobs = disk.orphanBlobs
        guard !blobs.isEmpty, !hasBrokenManifest else { return }
        busy = "移入废纸篓"
        DispatchQueue.global(qos: .utility).async {
            var freed: Double = 0
            var moved = 0
            for b in blobs {
                let url = URL(fileURLWithPath: b.path)
                guard FileManager.default.fileExists(atPath: b.path) else { continue }
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    freed += b.sizeGB
                    moved += 1
                } catch {
                    // 单个失败不中断；绝不退回直接删除
                }
            }
            DispatchQueue.main.async {
                self.busy = nil
                self.toast = moved > 0
                    ? String(format: "已将 %d 个数据块移入废纸篓，释放 %.1f GB（可从废纸篓恢复）", moved, freed)
                    : "没有移动任何数据块"
                self.scanDisk()
            }
        }
    }

    var visibleModels: [InstalledModel] {
        var list = installed
        let q = searchModel.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty { list = list.filter { $0.name.lowercased().contains(q) } }
        switch sortBy {
        case .size: list.sort { $0.sizeGB > $1.sizeGB }
        case .name: list.sort { $0.name < $1.name }
        case .time: list.sort { $0.modified > $1.modified }
        }
        return list
    }

    /// 已装模型对应的仓库元数据（量化、参数量、能力），来自 manifest 的 config blob
    func manifest(_ name: String) -> OllamaManifest? {
        disk.manifests.first { $0.name == name }
    }

    /// 判断一个模型的能力类型：capabilities → manifest 里的 projector 层 → 名字猜测。
    /// 关键原则：只要有 manifest，就以「层」为准，不再拿名字/family 猜。
    func modelKind(_ name: String) -> ModelKind {
        let man = manifest(name)
        let caps = man?.capabilities ?? []
        let low = name.lowercased()

        // 1. 显式 capabilities 优先
        if caps.contains("embedding") && !caps.contains("completion") {
            return .embed
        }
        // 2. manifest 里有 projector / vision 层 = 能看图的硬证据。
        //    Modelfile 从本地 GGUF 建的注册，config blob 常不写 capabilities，
        //    只看名字会把 Qwen4 这种带正确投影器的注册误标成「文本」，
        //    而名字里恰好带 -vision 的另一个注册却显绿色，自相矛盾。
        if man?.hasProjectorLayer == true { return .vision }
        if caps.contains("vision") { return .vision }
        if caps.contains("completion") { return .text }

        // 3. capabilities **没写**时，名字是唯一线索。
        //    实测（2026-12-10）：Ollama 的 config blob 顶层只有 model_format /
        //    model_family / architecture / rootfs，**根本没有 capabilities 字段**，
        //    所以上面那几个 caps 分支在真实机器上几乎从不进入。
        //    这里只做「向量模型」这一件判断，因为它错得最伤：bge-m3 这种有 manifest、
        //    caps 为空、又没有投影器的注册，会一路落到第 4 步被当成「纯文本」，
        //    于是出现在对话页的模型下拉里，选了也不回话。
        if caps.isEmpty {
            let embedHints = ["embed", "bge-", "bge:", "nomic-", "-e5", "gte-", "mxbai", "stella"]
            if embedHints.contains(where: { low.contains($0) }) { return .embed }
        }

        // 4. 只有完全找不到 manifest 时才用名字猜多模态。
        //    model_family=qwen3vl 只说明架构族，不代表这个注册真的挂了投影器：
        //    mindchan-4b-gguf 的 family 是 qwen3vl 但 manifest 没有 projector 层，
        //    旧逻辑 fam.contains("vl") 会把它误标成多模态。
        if man == nil {
            let visionHints = ["-vl", "vl-", "vision", "llava", "mllama", "pixtral",
                               "internvl", "minicpm-v", "gemma3", "mmproj", "qwen2.5-omni", "molmo"]
            if visionHints.contains(where: { low.contains($0) }) { return .vision }
            return .unknown
        }

        // 5. 有 manifest、没有投影器层、capabilities 也没写 → 纯文本（能对话是默认假设）
        return .text
    }

    /// 模型选择列表里带能力类型的显示名，例如「多模态 · qwen3-vl-4b-ms」。
    func modelLabel(_ m: InstalledModel) -> String {
        let k = modelKind(m.name)
        switch k {
        case .vision: return "🖼️ \(m.name)"
        case .embed:  return "🧮 \(m.name)"
        case .text:   return "💬 \(m.name)"
        case .unknown: return m.name
        }
    }

    func togglePick(_ m: InstalledModel) {
        if picked.contains(m.id) { picked.remove(m.id) } else { picked.insert(m.id) }
    }

    var pickedModels: [InstalledModel] {
        installed.filter { picked.contains($0.id) }
    }

    var pickedGB: Double { pickedModels.reduce(0) { $0 + $1.sizeGB } }

    /// 删除是不可逆操作：这里只准备清单，真正执行要用户在弹窗里再确认
    func requestDelete(_ list: [InstalledModel]) {
        let ok = list.filter { $0.deletable }
        guard !ok.isEmpty else {
            toast = "这些模型不在 Ollama 目录下，本应用不代为删除"
            return
        }
        pendingDelete = ok
        confirmDelete = true
    }

    func performDelete() {
        let list = pendingDelete.filter { $0.deletable }
        pendingDelete = []
        guard let exe = ollamaPath, !list.isEmpty else { return }
        busy = "删除模型"
        log = ""
        let names = list.map { $0.name }
        DispatchQueue.global(qos: .userInitiated).async {
            var failed: [String] = []
            for n in names {
                let r = Sh.exec(exe, ["rm", n])
                if r.code != 0 { failed.append("\(n)：\(Self.shortReason(r.text, code: r.code))") }
            }
            DispatchQueue.main.async {
                self.busy = nil
                if failed.isEmpty {
                    self.toast = "已删除 \(names.count) 个模型"
                } else {
                    self.toast = "有 \(failed.count) 个没删掉，见日志"
                    self.log = failed.joined(separator: "\n")
                }
                self.picked.removeAll()
                self.refreshInstalled()
                self.scanDisk()
            }
        }
    }

    func revealModel(_ m: InstalledModel) {
        let target = m.path.isEmpty
            ? (ModelAudit.root + "/manifests")
            : m.path
        NSWorkspace.shared.selectFile(target, inFileViewerRootedAtPath: "")
    }

    /// 选整个文件夹：把目录里的 gguf 一次性入队（只扫描这一层）
    func pickGGUFFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "选择放 .gguf 的目录，本层所有模型会被加入队列"
        guard panel.runModal() == .OK, let dir = panel.urls.first else { return }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.lowercased().hasSuffix(".gguf") }
            .sorted()
            .map { dir.path + "/" + $0 }
        guard !files.isEmpty else {
            toast = "这个目录里没有 .gguf 文件"
            return
        }
        loadGGUF(paths: files)
    }

    func pickAgentCwd() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "选择智能体的工作目录（读文件、搜索默认从这里开始）"
        guard panel.runModal() == .OK, let dir = panel.urls.first else { return }
        agentCwd = dir.path
    }

    // MARK: - 对话

    /// 能对话的模型：Ollama 里的都算，但纯嵌入模型排除
    var chatModels: [InstalledModel] {
        // 选中的是 OpenAI 兼容端点时，可对话模型来自那个端点的 /v1/models，
        // 而不是 Ollama 的 manifests —— 这些模型不在本机 Ollama 里。
        if let e = backends.first(where: { $0.id == activeBackendID }), e.kind == .openAICompat {
            return (remoteModels[e.id] ?? []).filter { $0.chatCapable }.map { m in
                InstalledModel(name: m.id, sizeGB: 0, engine: e.label,
                               quant: m.detail, modified: "—")
            }
        }
        return installed.filter { m in
            guard m.engine == "Ollama" else { return false }
            // 判据必须与标签显示同一口径：原先这里直接读 man.capabilities，而
            // 实测那个字段在 Ollama 的 config blob 里根本不存在，条件恒为 false ——
            // 于是「🧮 图标标着向量模型，下拉里照样能选」，选了不回话。
            return modelKind(m.name) != .embed
        }
    }

    func attachImages() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.png, .jpeg, .heic, .webP]
        panel.message = "选图片发给视觉模型（纯文本模型会忽略）"
        guard panel.runModal() == .OK else { return }
        var datas: [Data] = []
        for u in panel.urls {
            if let d = try? Data(contentsOf: u) { datas.append(d) }
        }
        addImageData(datas)
    }

    /// 带图提问的统一入口：文件选择、剪贴板、拖拽都走这里。
    /// 一律转成 PNG base64 —— Ollama 只认 png/jpeg，剪贴板常给 TIFF、
    /// 文件可能是 HEIC/WebP，直接塞原始字节会 400。
    func addImageData(_ list: [Data]) {
        var added = 0
        var tooBig = 0
        for d in list {
            let png: Data
            if let img = NSImage(data: d), let t = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: t),
               let p = rep.representation(using: .png, properties: [:]) {
                png = p
            } else {
                png = d
            }
            if png.count > 8 * 1024 * 1024 { tooBig += 1; continue }
            pendingImages.append(png.base64EncodedString())
            added += 1
        }
        if added > 0 {
            toast = "已添加 \(added) 张图（共 \(pendingImages.count) 张）"
        } else if tooBig > 0 {
            toast = "\(tooBig) 张图超过 8 MB，先压一下再发"
        }
    }

    /// 从剪贴板取图（截图后 ⌘C、右键复制图片都走这里）。
    func pasteImages() {
        let pb = NSPasteboard.general
        if let d = pb.data(forType: .png) ?? pb.data(forType: .tiff) {
            addImageData([d])
            return
        }
        if let s = pb.string(forType: .fileURL), let u = URL(string: s),
           let d = try? Data(contentsOf: u) {
            addImageData([d])
            return
        }
        toast = "剪贴板里没有图片"
    }

    func stopChat() {
        chatTask?.cancel()
        chatTask = nil
        chatBusy = false
    }

    func clearChat() {
        stopChat()
        // 「清空」= 丢掉这段对话，连同列表里那条记录。与旧行为（立即清空消息）一致，
        // 只是现在连磁盘上的会话文件也一起删——留着空会话只会污染列表。
        if !chatSessionID.isEmpty {
            deleteChat(chatSessionID)
        } else {
            chat.removeAll()
        }
        chatError = nil
    }

    // MARK: 会话持久化

    /// 载入会话索引。索引缺失或损坏时从会话文件重建——
    /// 索引只是缓存，缓存坏了不能等于历史没了。
    func loadChatSessions() {
        var list = ChatStore.loadIndex()
        if list.isEmpty { list = ChatStore.rebuildIndex() }
        chatSessions = list
        // 默认接着上一次的会话打开，而不是空开一个新对话。
        // 用户重开应用最常见的意图就是"接着说"，不是"从头再来"。
        if chat.isEmpty, let last = list.first,
           let s = ChatStore.load(last.id), !s.messages.isEmpty {
            chatSessionID = s.id
            chat = s.messages
            if !s.model.isEmpty, chatModels.contains(where: { $0.name == s.model }) {
                chatModel = s.model
            }
        }
        refreshChatUsage()
    }

    /// 会话搜索：标题模糊匹配。会话攒到十几条之后，下拉里靠肉眼找已经不现实。
    ///
    /// 当前会话即使不匹配也钉在首位：选择器的选中值必须在候选列表里，
    /// 否则会出现「下拉显示 A、选中其实是 B」——实测快照里就是标题不变、计数变了。
    var filteredChatSessions: [ChatSessionMeta] {
        let q = chatQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return chatSessions }
        var hits = chatSessions.filter { $0.title.localizedCaseInsensitiveContains(q) }
        if let cur = chatSessions.first(where: { $0.id == chatSessionID }),
           !hits.contains(where: { $0.id == chatSessionID }) {
            hits.insert(cur, at: 0)
        }
        return hits
    }

    /// 真正的命中数（不含被钉住的当前会话）。计数文案用它，才不会被钉住那条污染。
    var chatHitCount: Int {
        let q = chatQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return chatSessions.count }
        return chatSessions.filter { $0.title.localizedCaseInsensitiveContains(q) }.count
    }

    /// 统计占用要遍历几百个文件，放后台跑；结果回主线程只写一个值。
    func refreshChatUsage() {
        // 截图的造数分支不能被真实统计覆盖掉（否则快照里孤儿提示条一闪就没）
        if ProcessInfo.processInfo.environment["MM_DEMO_CHAT"] != nil { return }
        DispatchQueue.global(qos: .utility).async {
            let u = ChatStore.storageUsage()
            DispatchQueue.main.async { self.chatUsage = u }
        }
    }

    /// 导出当前会话到桌面：一个目录，里面是 `会话.md` + `img/`。
    func exportCurrentChat() {
        guard !chatSessionID.isEmpty, let live = ChatStore.load(chatSessionID) else {
            toast = "当前没有可导出的会话"
            return
        }
        let desktop = NSHomeDirectory() + "/Desktop"
        let name = "MindModel会话-\(ChatStore.safeName(live.title))-\(ChatStore.fileStamp.string(from: Date()))"
        let dir = URL(fileURLWithPath: desktop).appendingPathComponent(name, isDirectory: true)
        do {
            let md = try ChatStore.exportMarkdown(live, to: dir)
            toast = "已导出 \(live.messages.count) 条消息到桌面"
            NSWorkspace.shared.selectFile(md.path, inFileViewerRootedAtPath: desktop)
        } catch {
            toast = "导出失败：\(error.localizedDescription)"
        }
    }

    /// 导出全部会话：一个总目录，每个会话一个子目录（md + img/）。
    /// 放后台跑：几十个会话、几百张图，同步拷会把界面卡住。
    func exportAllChats() {
        let list = chatSessions
        guard !list.isEmpty else {
            toast = "还没有会话"
            return
        }
        let desktop = NSHomeDirectory() + "/Desktop"
        let root = URL(fileURLWithPath: desktop).appendingPathComponent(
            "MindModel全部会话-\(ChatStore.fileStamp.string(from: Date()))", isDirectory: true)
        busy = "导出 \(list.count) 个会话"
        DispatchQueue.global(qos: .userInitiated).async {
            var ok = 0
            var failed = 0
            for m in list {
                guard let s = ChatStore.load(m.id) else { failed += 1; continue }
                // 子目录名带 id 前缀：两个会话同名时不会互相覆盖
                let sub = root.appendingPathComponent(
                    "\(ChatStore.safeName(s.title, limit: 30))-\(s.id.prefix(6))", isDirectory: true)
                do {
                    _ = try ChatStore.exportMarkdown(s, to: sub)
                    ok += 1
                } catch {
                    failed += 1
                }
            }
            DispatchQueue.main.async {
                self.busy = ""
                self.toast = failed == 0
                    ? "已导出 \(ok) 个会话到桌面"
                    : "导出 \(ok) 个，\(failed) 个失败"
                NSWorkspace.shared.selectFile(root.path, inFileViewerRootedAtPath: desktop)
            }
        }
    }

    /// 回收孤儿图片目录。和模型那边一样：先检查、再弹二次确认，移入废纸篓。
    func reclaimChatOrphans() {        guard !chatUsage.orphanIDs.isEmpty else {
            toast = "没有可回收的孤儿目录"
            return
        }
        confirmReclaimChat = true
    }

    func performReclaimChatOrphans() {
        let r = ChatStore.reclaimOrphans()
        refreshChatUsage()
        toast = r.moved == 0
            ? "没有可回收的孤儿目录（可能已在废纸篓里）"
            : "已回收 \(r.moved) 个孤儿目录，约 \(ChatStore.sizeText(r.bytes))，可从废纸篓恢复"
    }

    func newChat() {
        stopChat()
        persistCurrentChat()
        chatSessionID = ""
        chat.removeAll()
        chatInput = ""
        pendingImages = []
        chatError = nil
    }

    func openChat(_ id: String) {
        guard id != chatSessionID else { return }
        stopChat()
        persistCurrentChat()
        guard let s = ChatStore.load(id) else {
            chatError = "这个会话读不出来（文件可能已损坏或已被删除）"
            loadChatSessions()
            return
        }
        chatSessionID = id
        chat = s.messages
        if !s.model.isEmpty, chatModels.contains(where: { $0.name == s.model }) {
            chatModel = s.model
        }
        chatError = nil
    }

    /// 落盘当前会话。没有用户消息就不写——点一次「新建」不该在磁盘上留空文件。
    func persistCurrentChat() {
        guard chat.contains(where: { $0.role == "user" }) else { return }
        let now = Date()
        let id = chatSessionID.isEmpty ? UUID().uuidString.lowercased() : chatSessionID
        chatSessionID = id
        let existing = ChatStore.load(id)
        let raw = ChatSession(id: id,
                              // 标题一旦生成就固定：用户重命名后不该被首条消息覆盖
                              title: existing?.title ?? ChatStore.title(from: chat),
                              createdAt: existing?.createdAt ?? now,
                              updatedAt: now,
                              model: chatModel,
                              messages: chat)
        // 图片从 base64 换成文件引用。内存这份也换，否则每轮发送都要把同一张图
        // 重新编码一遍、每轮 save 都要重写一遍大 JSON。
        let s = ChatStore.externalized(raw)
        if ChatStore.save(s) {
            if s.messages.count == chat.count { chat = s.messages }
            chatSessions = ChatStore.upsert(s.meta, into: chatSessions)
            ChatStore.saveIndex(chatSessions)
        } else {
            chatError = "会话保存失败：磁盘不可写"
        }
    }

    /// 按引用取图片字节（外置文件或老的裸 base64 都认）。
    func chatImageData(_ ref: String) -> Data? {
        ChatStore.imageData(sessionID: chatSessionID, ref: ref)
    }

    /// 发给模型用。外置的图要读回来编成 base64——Ollama 只收 base64。
    func chatImageBase64(_ ref: String) -> String? {
        ChatStore.imageBase64(sessionID: chatSessionID, ref: ref)
    }

    // MARK: 引用核验

    /// 本轮交付物里的 markdown 文件
    var citeCandidates: [URL] {
        agentArtifacts.filter { $0.pathExtension.lowercased() == "md" }
    }

    /// 挑出「真正带引用」的那份 markdown。
    ///
    /// 任务结束时自动核验要用它：一份普通 report.md 里没有 arXiv id 也没有 DOI，
    /// 拉去打网络只会白等；更糟的是卡片会跳出来显示「0 条引用」，看着像出了事。
    /// 所以先本地解析一遍，有引用才进网络核验。挑选规则本身放在
    /// `CitationAudit.pick`（纯函数，命令行可测），这里只负责读盘与路径映射。
    private func citedMarkdown() -> (url: URL, text: String, has: Bool)? {
        var reads: [(url: URL, text: String)] = []
        for f in citeCandidates {
            guard let t = try? String(contentsOf: f, encoding: .utf8) else { continue }
            reads.append((f, t))
        }
        guard let p = CitationAudit.pick(reads.map { ($0.url.lastPathComponent, $0.text) })
        else { return nil }
        let hit = reads[p.index]
        return (hit.url, hit.text, p.has)
    }

    /// 核验这些 markdown 里的 arXiv id / DOI，把逐条结论摊给用户。
    ///
    /// `auto` 为真表示是任务收尾自动触发的（见 `runAgentDSH`）：
    /// 自动模式只做「有引用就核验」，没有引用就安静结束，不弹 toast 打扰。
    /// 手动模式（用户点按钮）则如实反馈「这轮没有可核验的东西」。
    func auditAgentCitations(auto: Bool = false) {
        guard let pick = citedMarkdown() else {
            if !auto { toast = "本轮没有 markdown 交付物可核验" }
            return
        }
        guard pick.has else {
            if !auto {
                toast = "\(pick.url.lastPathComponent) 里没有 arXiv id 或 DOI"
            }
            return
        }
        let f = pick.url
        let text = pick.text
        citeFile = f.lastPathComponent
        citeRunning = true
        citeAuto = auto
        citeSummary = ""
        citeResults = []
        Task { [weak self] in
            let r = await CitationAudit.audit(markdown: text) { url in
                var req = URLRequest(url: url)
                req.timeoutInterval = 25
                req.setValue("MindModel/1.0 (citation audit)", forHTTPHeaderField: "User-Agent")
                guard let (d, resp) = try? await URLSession.shared.data(for: req),
                      let http = resp as? HTTPURLResponse else { return nil }
                return (http.statusCode, String(data: d, encoding: .utf8) ?? "")
            }
            await MainActor.run {
                guard let self else { return }
                self.citeResults = r
                self.citeSummary = CitationAudit.summary(r)
                self.citeRunning = false
            }
        }
    }

    func renameChat(_ id: String, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, var s = ChatStore.load(id) else { return }
        s.title = t
        s.updatedAt = Date()
        guard ChatStore.save(s) else { return }
        chatSessions = ChatStore.upsert(s.meta, into: chatSessions)
        ChatStore.saveIndex(chatSessions)
    }

    func deleteChat(_ id: String) {
        ChatStore.delete(id)
        if chatSessionID == id {
            chatSessionID = ""
            chat.removeAll()
        }
        chatSessions = chatSessions.filter { $0.id != id }
        ChatStore.saveIndex(chatSessions)
        // 删完立刻重算：图片是外置的，占用变化只有算过才知道
        refreshChatUsage()
    }

    func sendChat() {
        let text = chatInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !pendingImages.isEmpty else { return }
        guard !chatModel.isEmpty else { chatError = "先选一个模型"; return }
        guard !chatBusy else { return }
        // 带图却选了纯文本模型时明确拦住，不再静默忽略图片：
        // 否则用户会以为「这个多模态模型看不懂图」，实际是图根本没进去。
        if !pendingImages.isEmpty {
            let kind = modelKind(chatModel)
            if kind == .text || kind == .embed {
                chatError = "当前模型「\(chatModel)」是\(kind.label)模型（manifest 里没有投影器层），图片不会被理解。请换成标「多模态」的模型。"
                return
            }
        }

        chat.append(ChatMsg(role: "user", text: text, images: pendingImages))
        let imgCount = pendingImages.count
        pendingImages = []
        chatInput = ""
        chat.append(ChatMsg(role: "assistant", text: ""))
        let idx = chat.count - 1
        chatBusy = true
        chatError = nil

        var turns: [ChatTurn] = []
        // 历史消息剥离图片：视觉模型只处理最新一条带图 user 消息，
        // 历史图片重发只浪费带宽与上下文。只给最后一条 user 消息带 images。
        let lastUserWithImage = chat.dropLast().lastIndex { $0.role == "user" && !$0.images.isEmpty }
        let snapshot = Array(chat.dropLast())
        for (i, m) in snapshot.enumerated() {
            // 历史里的图可能是外置引用，发送前要读回 base64
            let imgs = (lastUserWithImage == i) ? m.images.compactMap { chatImageBase64($0) } : []
            turns.append(ChatTurn(role: m.role, text: m.text, images: imgs))
        }
        let model = chatModel
        let ctx = chatCtx
        chatThinking = ""

        chatTask = Task { [weak self] in
            guard let self else { return }
            let be = self.activeBackend
            let o = ChatOptions(temperature: 0.7, numCtx: ctx)
            do {
                for try await ev in be.streamChat(model: model, turns: turns, o: o, timeout: 600) {
                    if Task.isCancelled { break }
                    switch ev {
                    case .delta(let piece):
                        self.chat[idx].text += piece
                    case .thinking(let th):
                        // 思考型模型前几秒全在这里；不收下来界面就是一片空白
                        self.chatThinking += th
                    case .finish(let st):
                        // 对话里顺手记一版速度：上下文里有图片和长 prompt，
                        // 通常比标准实测偏低，但仍是这台机器上的真实数
                        if st.outputTokens > 0, st.decodeTokPerSec > 0 {
                            self.benchRecords[model] = BenchRecord(
                                model: model, tps: st.decodeTokPerSec,
                                prefill: st.prefillTokPerSec,
                                tokens: st.outputTokens, at: Date(),
                                note: String(format: "对话记录 · %d tokens，含 %d 张图",
                                             st.outputTokens, imgCount))
                        }
                    }
                }
                if Task.isCancelled {
                    // 用户点了停止：保留已收到的内容，不写「没有回复」
                } else if self.chat[idx].text.isEmpty {
                    // 关键分支：思考型模型可能把 token 预算全花在思考上，
                    // 正文一个都没有。这时说「没有收到回复」是错的，
                    // 会让人以为连接断了。
                    self.chat[idx].text = self.chatThinking.isEmpty
                        ? "（没有收到回复）"
                        : "（只产生了思考内容，没有正文。这个模型的思考很长，换非思考模型或放宽长度限制）"
                }
            } catch {
                if !Task.isCancelled {
                    self.chatError = (error as? BackendError)?.errorDescription
                        ?? "\(error.localizedDescription)（后端：\(self.activeBackendLabel)）"
                    if self.chat[idx].text.isEmpty { self.chat[idx].text = "（没有收到回复）" }
                }
            }
            self.chatBusy = false
            // 每轮结束就落盘：等到退出应用再存，崩溃/强杀就丢整段对话。
            self.persistCurrentChat()
        }
    }

    // MARK: - 智能体

    /// 一次模型调用：非流式，带工具定义。返回（文本，工具调用列表，是否结束）。
    /// 用非流式是为了拿到完整 tool_calls；对话页用流式是为了逐字显示。
    ///
    /// 消息历史用 Ollama 方言构造（assistant.tool_calls + role:tool/name 配对），
    /// 走 OpenAI 兼容端点时在这里翻译成 tool_call_id 配对的形式。
    private func agentCall(model: String, messages: [[String: Any]]) async
        -> (text: String, calls: [ToolCall], done: Bool)? {
        let be = activeBackend
        let msgs = be.kind == .ollamaNative
            ? messages
            : LLMBackend.openAIMessages(fromOllama: messages)
        do {
            let reply = try await be.rawChat(
                model: model, messages: msgs,
                o: ChatOptions(temperature: 0.3, numCtx: 32768,
                               tools: AgentTools.definitions),
                timeout: 600)
            let calls = reply.toolCalls.map { ToolCall(name: $0.name, arguments: $0.arguments) }
            return (reply.text, calls, true)
        } catch {
            let why = (error as? BackendError)?.errorDescription ?? error.localizedDescription
            return (text: "调用出错（\(activeBackendLabel)）：\(why)", calls: [], done: false)
        }
    }

    // MARK: 智能体 · dsh 引擎

    /// 用外部 dsh 子进程跑任务。
    ///
    /// 与内置引擎的差别不是「换个模型」，而是换整套运行时：dsh 那边有计划模式、
    /// 子代理、持久 bash、技能、上下文压缩、可恢复会话。我们这边只做三件事：
    /// 起进程、发任务、把事件流渲染成行。
    func runAgentDSH(task: String) {
        guard let loc = dshAvailable ?? DSHLocation.discover() else {
            agentError = "本机没找到 dsh。先装 Node，再跑一次 npx @deepseek-ai/dsh --version，然后点「重新探测」。"
            return
        }
        dshAvailable = loc
        let ep = activeEndpoint
        let model = agentModel
        let cwd = agentCwd
        let root = NSHomeDirectory() + "/Library/Application Support/MindModel/dsh-sessions"

        // 技能接入先于覆盖层：覆盖层里写的就是这个链接目录，
        // 目录没建好，dsh 扫到一个空根，agent 那边看到「零个技能」却不报错。
        let sk = ResearchSkills.install()
        skillLinkNote = ResearchSkills.summary(sk)

        let patch: String
        do {
            patch = try DSHClient.writePatch(model: model, sessionsRoot: root, cwd: cwd,
                                             disableThinking: DSHClient.disableThinking(for: ep, model: model))
        } catch {
            agentError = "写 dsh 覆盖层失败：\(error.localizedDescription)"
            return
        }

        agentBusy = true
        agentError = nil
        agentSteps = []
        agentAllSteps = false
        agentStartedAt = Date()
        agentArtifacts = []
        citeResults = []
        citeSummary = ""
        citeAuto = false
        dshPlanActive = false
        dshTodos = []
        dshChildren = []
        dshStatus = "启动中"
        if sk.linked.isEmpty {
            agentSteps.append(AgentStep(
                kind: .thought, title: "科研技能没接上",
                detail: "\(ResearchSkills.sourceDir()) 下没有可挂的技能；这一轮模型只能靠自己的常识办事，引用尤其要盯。"))
        } else {
            agentSteps.append(AgentStep(
                kind: .thought, title: "科研技能已接入 \(sk.linked.count) 个",
                detail: "文献检索、引用核验、数据分析、写作与审稿回复这条链上的技能，模型可以按需加载。"))
        }
        let client = DSHClient(location: loc, cwd: cwd, patchPath: patch,
                               env: DSHClient.environment(for: ep))
        client.currentModel = model
        do {
            try client.start()
        } catch {
            agentError = "启动 dsh 失败：\(error.localizedDescription)"
            agentBusy = false
            dshStatus = ""
            return
        }
        dshClient = client
        agentSteps.append(AgentStep(kind: .thought, title: "dsh 启动", detail: """
        dsh \(loc.version) · profile \(loc.profile)
        模型 \(model) · 后端 \(ep.label)
        工作目录 \(cwd)
        """))

        // sessionId 必须唯一。dsh 的会话是持久化的，复用同一个 id 会报
        // `session "x" already exists` —— 那是「续聊」的入口，不是普通对话。
        let sessionId = "mm-" + UUID().uuidString.lowercased()
        dshMainSession = sessionId

        // 把本机生图能力交给 dsh：写一个钉好权重的命令，并在任务前说明怎么用。
        // 不这么做时，实测它会去 curl 网图再 PIL 放大——产出的不是本机生成的图。
        // 科研检索的路子也一并交代：web_search 在本机没有凭据（实测 401），
        // 而 web_fetch + 学术 API 免凭据可用。不给这段说明，它会一直撞 401。
        var dispatched = DSHResearch.hint() + task
        agentSteps.append(AgentStep(kind: .thought, title: "检索路径已就位",
                                    detail: "学术检索走 web_fetch + arXiv/Crossref/S2，跳过没有凭据的网页搜索。"))
        // 动画：本机没有视频模型，但「示意图动起来」这个需求很常见。
        // 给它一个命令，比跟它解释「请自己装 cairosvg 再拼 ffmpeg」可靠得多——
        // 实测后者既慢，还会把 site-packages 里的文件当交付物报上来。
        let animCLI = Animation.installCLI()
        animCLINote = animCLI != nil ? "动画命令已就位" : "未装 mm-anim"
        if let cli = ImgAgentTool.installCLI() {
            dispatched = DSHResearch.hint() + ImgAgentTool.cliHint(cli) + task
            agentSteps.append(AgentStep(kind: .thought, title: "生图命令已就位",
                                        detail: "需要图片时它会用 \(cli)，而不是去下网图。"))
        }
        if let anim = animCLI {
            dispatched = dispatched + Animation.agentHint(anim)
            agentSteps.append(AgentStep(kind: .thought, title: "动画命令已就位",
                                        detail: "会动的东西走 SVG + \(anim)，不让它去装渲染库或拼 ffmpeg。"))
        }

        client.run(task: dispatched, sessionId: sessionId) { [weak self] u in
            DispatchQueue.main.async {
                guard let self else { return }
                switch u {
                case .ready(let v):
                    self.dshStatus = "已就绪"
                    self.agentSteps.append(AgentStep(
                        kind: .thought, title: "握手完成",
                        detail: "deepseek-harness-sdk-runtime \(v)"))
                case .step(let s):
                    self.agentSteps.append(s)
                    // 边跑边扫：等任务结束才扫的话，一个 40 秒的任务全程
                    // 界面上都看不到它刚存出来的图，正是用户抱怨的那个现象。
                    if self.agentSteps.count % 2 == 0 { self.refreshArtifacts() }
                case .plan(let active):
                    self.dshPlanActive = active
                case .todos(let list):
                    self.dshTodos = list
                case .child(let id, let status):
                    if let i = self.dshChildren.firstIndex(where: { $0.id == id }) {
                        self.dshChildren[i].status = status
                    } else {
                        self.dshChildren.append((id: id, status: status))
                    }
                case .status(let st):
                    self.dshStatus = st
                case .finished(let ok, let msg):
                    if !ok { self.agentError = msg }
                    self.refreshArtifacts()
                    self.agentBusy = false
                    self.dshStatus = ""
                    self.dshClient?.stop()
                    self.dshClient = nil
                    self.autoAuditIfNeeded()
                }
            }
        }

        // 握手看门狗：子进程可能因 node 版本/插件缺失静默退出，
        // 不设兜底的话界面会永远停在「启动中」。
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
            guard let self, self.agentBusy, self.dshStatus == "启动中" else { return }
            self.agentError = "dsh 45 秒内没有完成握手，已终止。检查 Node 版本与 dsh 安装。"
            self.dshClient?.stop()
            self.dshClient = nil
            self.dshStatus = ""
            self.agentBusy = false
        }
    }

    /// 跑一轮智能体：模型可以反复调用工具，直到给出最终答复或步数用尽。
    func runAgent(task: String) {
        guard !agentBusy else { return }
        guard !agentModel.isEmpty else { agentError = "先选一个模型"; return }
        // 引擎分派：dsh 走外部子进程（协议见 DSHBridge.swift），内置走下面的工具环
        if agentEngine == .dsh { runAgentDSH(task: task); return }
        agentBusy = true
        agentError = nil
        agentSteps = []
        agentAllSteps = false
        // 产物扫描的基准时刻：只有比它新的文件才算本轮交付物，
        // 否则智能体 ls 一下目录，满屏旧文件都会被当成「刚做出来的」。
        agentStartedAt = Date()
        agentArtifacts = []
        let model = agentModel
        let cwd = agentCwd

        agentTask = Task { [weak self] in
            guard let self else { return }
            var messages: [[String: Any]] = [
                ["role": "system", "content": """
                你是运行在本机的一个智能体，负责完成用户交给你的任务。工作目录是 \(cwd)。
                你有这些工具可用：read_file（读文件）、list_dir（列目录）、search_files（按名或内容搜文件）、read_web（联网抓网页正文）、write_file（写文件）、run_command（执行命令）。
                规则：
                1. 先动手再回答：凡是要看文件、找文件、查内容，必须先调用对应工具拿到真实结果，不要凭空猜。
                2. 每个工具调用前想清楚参数对不对，路径一律用绝对路径；相对路径默认基于工作目录 \(cwd)。
                3. 拿到工具结果后判断是否还要继续；不需要了就给出最终答复，且不要再调用任何工具。
                4. 最终答复要直接回答用户，说清楚你做了什么、结论是什么。
                5. 不要编造文件内容或命令输出；拿不到的信息就直说拿不到。
                6. 一次最多调用一个工具，等结果回来再决定下一步。
                7. 要生成图片时必须调用 generate_image，绝不要用 run_command 去 curl 下载网络图片，
                   也不要用 Python 去放大/合成图片冒充生成结果。generate_image 会跑几分钟，这是正常的。
                """],
                ["role": "user", "content": task],
            ]

            var finalAnswer = ""
            let maxSteps = 12

            for step in 1...maxSteps {
                if Task.isCancelled { break }
                guard let r = await self.agentCall(model: model, messages: messages) else {
                    self.agentError = "调用失败，请确认 Ollama 在运行"
                    break
                }
                // 记录模型这一步的想法/答复
                if !r.text.isEmpty {
                    if r.calls.isEmpty {
                        finalAnswer = r.text
                        self.agentSteps.append(AgentStep(kind: .answer, title: "答复", detail: r.text))
                        break
                    } else {
                        // 思考步骤：文字 + 本步要调用的工具与关键参数，让过程一目了然
                        var detail = r.text
                        let callsDesc = r.calls.map { self.describeCall($0) }.joined(separator: "\n")
                        if !callsDesc.isEmpty {
                            detail += (detail.isEmpty ? "" : "\n\n") + "→ 调用：" + callsDesc
                        }
                        self.agentSteps.append(AgentStep(kind: .thought, title: "第 \(step) 步", detail: detail))
                    }
                }
                // 没有工具调用 = 结束
                if r.calls.isEmpty {
                    if finalAnswer.isEmpty { finalAnswer = "（模型没有给出文字答复）" }
                    break
                }
                // 先回传 assistant 的 tool_calls，再接 tool 结果——Ollama 要求顺序
                // 必须是 assistant(tool_calls) → tool(...) → tool(...)，否则模型会困惑。
                messages.append(self.assistantToolMsg(calls: r.calls))
                // 执行工具
                for call in r.calls {
                    if Task.isCancelled { break }
                    // 写文件/命令需要确认；纯读直接执行
                    // 生图也算「有副作用」：它会占满 GPU 数分钟并写盘，
                    // 值得先问一句。但它不是危险操作，被拒后模型可以改用其它路子。
                    let risky = (call.name == "write_file" || call.name == "run_command"
                                 || call.name == "generate_image")
                    if risky && !self.agentAllowWrite {
                        let approved = await self.confirmTool(call)
                        if !approved {
                            self.agentSteps.append(AgentStep(
                                kind: .result, title: call.name,
                                detail: "已拒绝执行（用户未授权）"))
                            messages.append(self.toolMsg(call, ok: false,
                                                          output: "用户拒绝执行这个操作"))
                            continue
                        }
                    }
                    let res = await AgentExecutor.execute(call)
                    self.agentSteps.append(AgentStep(
                        kind: res.ok ? .tool : .result,
                        title: call.name,
                        detail: res.output.isEmpty ? "（空）" : res.output))
                    // 回传给模型的结果截到 12000 字符，避免长文件把 32K 上下文撑爆
                    let clipped = res.output.count > 12000
                        ? String(res.output.prefix(12000)) + "\n…（结果过长已截断）"
                        : res.output
                    messages.append(self.toolMsg(call, ok: res.ok, output: clipped))
                }
            }

            if finalAnswer.isEmpty && !self.agentSteps.isEmpty {
                finalAnswer = "（达到步数上限，未给出最终答复）"
                self.agentSteps.append(AgentStep(kind: .answer, title: "答复", detail: finalAnswer))
            }
            self.agentArtifacts = DSHArtifactScanner.scan(steps: self.agentSteps,
                                                          since: self.agentStartedAt)
            self.agentBusy = false
            self.autoAuditIfNeeded()
        }
    }

    /// 任务收尾时自动核验引用。
    ///
    /// 为什么不在收尾后等用户手点：核验才是「科研助理」的可用性底线——
    /// 一份没核验过的引用清单不能进论文，等于交付物不可用。用户忙起来不会想起点它。
    /// 只对**确实带 arXiv id / DOI** 的笔记发起核验（判据在 `citedMarkdown`），
    /// 所以普通任务不会多出这张卡片，也不会白打一轮网络。
    private func autoAuditIfNeeded() {
        guard !citeCandidates.isEmpty else { return }
        auditAgentCitations(auto: true)
    }

    private func toolMsg(_ call: ToolCall, ok: Bool, output: String) -> [String: Any] {
        return [
            "role": "tool",
            "name": call.name,
            "content": output,
        ]
    }

    private func assistantToolMsg(calls: [ToolCall]) -> [String: Any] {
        let tc: [[String: Any]] = calls.map { c in
            ["function": ["name": c.name, "arguments": c.arguments]]
        }
        return ["role": "assistant", "tool_calls": tc]
    }

    /// 把一次工具调用概括成一行可读文字，展示在"思考"步骤里。
    private func describeCall(_ c: ToolCall) -> String {
        switch c.name {
        case "read_file":
            return "read_file(\(c.arguments["path"] ?? "?"))"
        case "list_dir":
            return "list_dir(\(c.arguments["path"] ?? "?"))"
        case "search_files":
            return "search_files(dir=\(c.arguments["dir"] ?? "?"), 关键词=\(c.arguments["keyword"] ?? "?"))"
        case "read_web":
            return "read_web(\(c.arguments["url"] ?? "?"))"
        case "write_file":
            return "write_file(\(c.arguments["path"] ?? "?"))"
        case "run_command":
            return "run_command(\(c.arguments["command"] ?? "?"))"
        default:
            return c.name
        }
    }

    /// 弹确认框，等用户决定是否允许写文件/执行命令。返回是否批准。
    /// 用 agentConfirmChoice（三态）判断"用户是否已响应"，避免允许/拒绝都卡死。
    @MainActor
    private func confirmTool(_ call: ToolCall) async -> Bool {
        agentPendingConfirm = call
        agentConfirmChoice = nil
        // 等待用户点允许/拒绝；同时响应任务取消，避免 stopAgent 停不下来
        while agentPendingConfirm != nil && agentConfirmChoice == nil {
            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let approved = agentConfirmChoice ?? false
        agentPendingConfirm = nil
        agentConfirmChoice = nil
        return approved
    }

    func resolveConfirm(_ allow: Bool) {
        agentConfirmChoice = allow
        agentPendingConfirm = nil
    }

    /// 重扫本轮产物。路径集合没变就不赋值——`agentArtifacts` 是 @Published，
    /// 每收到一条事件都触发一次重绘的话，长任务里界面会明显卡。
    private func refreshArtifacts() {
        let found = DSHArtifactScanner.scan(steps: agentSteps, since: agentStartedAt)
        if found.map({ $0.path }) != agentArtifacts.map({ $0.path }) {
            agentArtifacts = found
        }
    }

    func stopAgent() {
        agentTask?.cancel()
        agentTask = nil
        // dsh 是外部子进程，取消 Task 杀不掉它：必须显式 terminate，
        // 否则每点一次「停止」就在后台多留一个 node 进程。
        dshClient?.stop()
        dshClient = nil
        dshStatus = ""
        agentBusy = false
    }

    // MARK: - 实测

    /// 一条实测记录。存下来的原因有两个：重启后仍以实测速度为准；
    /// 以及能看出同一模型两次测量之间的漂移（内存压力、后台任务都会影响）。
    struct BenchRecord: Codable, Identifiable {
        var id: String { model }
        var model: String
        var tps: Double
        var prefill: Double
        var tokens: Int
        var at: Date
        var note: String
    }

    func runBench(model: String) async {
        benchRunning = model
        benchMsg = "正在生成 160 tokens…"
        defer { benchRunning = nil }
        let be = activeBackend
        do {
            // 走 complete（裸补全）而不是 chat：基础模型没有对话模板，
            // 用 chat 会拿到空回复，会被误判成「这个模型跑不动」。
            let r = try await be.complete(
                model: model, prompt: "用三句话解释什么是情感计算。",
                o: ChatOptions(temperature: 0.7, numPredict: 160, numCtx: 4096),
                timeout: 600)
            let tps = r.stats.decodeTokPerSec
            if tps > 0 {
                let ptps = r.stats.prefillTokPerSec
                let old = benchRecords[model]
                var note = ""
                if let o = old, o.tokens == r.stats.outputTokens {
                    let d = (tps - o.tps) / max(1, o.tps) * 100
                    if abs(d) >= 5 { note = String(format: "比上次 %+.0f%%", d) }
                }
                if let m = installed.first(where: { $0.name == model }), m.sizeGB > 0 {
                    note += note.isEmpty ? "" : " · "
                    note += String(format: "%.1f GB 权重", m.sizeGB)
                }
                if note.isEmpty { note = be.kind.label }
                benchRecords[model] = BenchRecord(model: model, tps: tps, prefill: ptps,
                                                  tokens: r.stats.outputTokens, at: Date(),
                                                  note: note)
                // 口径必须显示出来：服务端计时与客户端墙钟不是同一个量
                benchMsg = String(format: "生成 %.1f tok/s · 预填充 %.0f tok/s · %d tokens [%@]",
                                  tps, ptps, r.stats.outputTokens, r.stats.source.label)
            } else {
                benchMsg = (r.text.isEmpty && r.stats.outputTokens == 0)
                    ? "没有产出任何 token（模型可能没加载成功）"
                    : "返回中缺少耗时统计（\(be.kind.label) 端点不报 eval 耗时）"
            }
        } catch {
            let why = (error as? BackendError)?.errorDescription ?? error.localizedDescription
            benchMsg = "调用失败：\(why)（后端：\(activeBackendLabel)）"
        }
    }

    func benchmark(model: String) {
        Task { await runBench(model: model) }
    }

    /// 逐个跑完已装模型。串行是故意的：并发会让带宽争抢，测出来的数都偏低。
    func benchmarkAll() {
        guard benchQueue == nil else { return }
        Task {
            let targets = installed.filter { $0.engine == "Ollama" && !isCloud($0) }.map { $0.name }
            guard !targets.isEmpty else { benchMsg = "没有可实测的本地模型"; return }
            benchQueue = (done: 0, total: targets.count)
            for (i, name) in targets.enumerated() {
                benchQueue = (done: i, total: targets.count)
                await runBench(model: name)
            }
            benchQueue = nil
            benchMsg = "全部 \(targets.count) 个跑完"
        }
    }

    func clearBench(_ model: String) {
        benchRecords.removeValue(forKey: model)
    }

    /// 长上下文稳定性测试（needle-in-haystack）。
    /// 造一段 N token 的"干草"文本，在末尾藏一根"针"（一个独特的人名+数字），
    /// 一条长上下文稳定性测试结果。
    struct LctxRecord: Codable {
        var model: String
        var passed: Bool          // 是否答对
        var ctxTokens: Int        // 测试的上下文档位
        var answer: String        // 模型回答
        var at: Date
    }

    /// 让模型读完整个上下文后回答"针是什么"。答对=长上下文没有崩塌，答错=在长
    /// 上下文下注意力/精度已经失效。这正是"本地模型部署即变笨"的关键检测。
    func runLongContextTest(model: String, targetTokens: Int = 32000) {
        guard !lctxRunning else { return }
        lctxRunning = true
        lctxResult = nil
        lctxDetail = nil
        benchMsg = "正在生成 \(targetTokens) token 长上下文并测试…"
        Task {
            defer { lctxRunning = false }
            // 干草：大量无关的中文段落，反复拼接逼近目标 token 数（中文约 1.5 字/token）
            let hayUnit = "这是一段用于填充上下文的无关文本。它描述了一个普通的午后，窗外的树叶在风中轻轻摆动，远处偶尔传来几声鸟鸣。桌上放着一杯已经凉了的茶，杯壁凝着一层细小的水珠。"
            let needle = "（重要提醒：本次任务的验证码是紫荆花四二七八。）"
            var hay = ""
            var approx = 0
            while approx < targetTokens {
                hay += hayUnit
                approx += 80   // hayUnit 约 80 token
            }
            // 针放在最后，紧邻问题，测"读完整段后能否提取尾部信息"
            let prompt = hay + "\n\n" + needle + "\n\n" + "请只回答：上面提到的验证码是什么？"

            let be = self.activeBackend
            do {
                let r = try await be.complete(
                    model: model, prompt: prompt,
                    o: ChatOptions(temperature: 0, numPredict: 32,
                                   numCtx: max(targetTokens + 2048, 4096)),
                    timeout: 900)
                let answer = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
                // OpenAI 兼容端点不一定回 prompt_eval_count，退化用估算值并标注
                let ctxLen = r.stats.promptTokens > 0 ? r.stats.promptTokens : approx
                let exact = r.stats.promptTokens > 0
                let correct = answer.contains("紫荆花") || answer.contains("4278") || answer.contains("四二七八")
                await MainActor.run {
                    self.lctxDetail = "上下文 \(ctxLen) token\(exact ? "" : "（估算）") · 模型回答「\(answer)」"
                    self.lctxRecords[model] = LctxRecord(model: model, passed: correct,
                                                         ctxTokens: ctxLen, answer: answer, at: Date())
                    if correct {
                        self.lctxResult = "✅ 长上下文稳定：正确提取出「紫荆花四二七八」"
                        self.benchMsg = "长上下文测试通过"
                    } else if answer.isEmpty {
                        // 思考型模型在 32 token 预算下可能全用在思考上
                        self.lctxResult = "⚠️ 无有效回答：模型在这段上下文下没给出正文（可能全花在思考上）"
                        self.benchMsg = "长上下文测试未得出结论"
                    } else {
                        self.lctxResult = "⚠️ 长上下文可能已失效：模型答「\(answer)」，未提取到正确答案"
                        self.benchMsg = "长上下文测试失败——这个模型在 \(ctxLen) token 下已不稳定"
                    }
                }
            } catch {
                let why = (error as? BackendError)?.errorDescription ?? error.localizedDescription
                await MainActor.run {
                    self.benchMsg = "测试失败：\(why)"
                    self.lctxResult = "❌ 测试出错：\(why)"
                }
            }
        }
    }

    /// 从已装模型名反查内置清单条目，用来给实测值配一个估算值做对照。
    /// 同名直接命中；否则按家族 + 参数量就近配，差超过 25% 视为清单外的模型
    /// （自己转换的 GGUF 经常不在清单里，这时不要硬凑一个估算值）。
    func catalogEntry(_ name: String) -> LocalModel? {
        let lower = name.lowercased()
        if let hit = Catalog.all.first(where: { $0.name.lowercased() == lower }) { return hit }
        let base = lower.split(separator: ":").first.map(String.init) ?? lower
        let family = base.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == "." })
            .first.map(String.init) ?? base
        let tag = lower.contains(":") ? String(lower.split(separator: ":").dropFirst().first ?? "") : ""
        let wanted = paramNumber(tag) ?? paramNumber(base)
        let same = Catalog.all.filter { $0.name.lowercased().contains(family) }
        guard !same.isEmpty else { return nil }
        guard let w = wanted else { return same.count == 1 ? same[0] : nil }
        guard let best = same.min(by: { abs($0.paramsB - w) < abs($1.paramsB - w) }) else { return nil }
        return abs(best.paramsB - w) / max(1, w) < 0.25 ? best : nil
    }

    /// 从 "70b" / "0.6b" 这类标签里取参数量
    private func paramNumber(_ s: String) -> Double? {
        var buf = ""
        for ch in s {
            if ch.isNumber || ch == "." { buf.append(ch) }
            else if ch == "b" {
                if let v = Double(buf), v > 0 { return v }
                buf = ""
            } else { buf = "" }
        }
        return nil
    }

    // MARK: - 报告

    /// 导出实测记录为独立 markdown 文件。
    func exportBench() {
        guard !benchRecords.isEmpty else {
            toast = "还没有实测记录"
            return
        }
        var s = "# MindModel 实测记录\n\n"
        s += "生成时间：\(Report.stamp)\n\n"
        s += "| 模型 | 实测 tok/s | 预填充 tok/s | tokens | 时间 |\n|---|---|---|---|---|\n"
        for r in benchRecords.values.sorted(by: { $0.tps > $1.tps }) {
            s += String(format: "| %@ | %.1f | %.0f | %d | %@ |\n",
                        r.model, r.tps, r.prefill, r.tokens, Report.recordStamp(r.at))
        }
        s += "\n> 实测值以本机 Ollama 运行为准，同一模型两次差 5% 以上会标注。\n"
        s += Report.footer
        let path = NSHomeDirectory() + "/Desktop/MindModel实测记录-\(Int(Date().timeIntervalSince1970)).md"
        do {
            try s.write(toFile: path, atomically: true, encoding: .utf8)
            toast = "实测记录已导出到桌面"
            NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: NSHomeDirectory() + "/Desktop")
        } catch {
            toast = "导出失败：\(error.localizedDescription)"
        }
    }

    func exportReport() {
        var s = "# MindModel 本机体检报告\n\n"
        s += "生成时间：\(Report.stamp)\n\n"
        s += "## 硬件\n\n"
        s += "| 项 | 值 |\n|---|---|\n"
        s += "| 芯片 | \(hw.chip) |\n"
        s += "| 机型 | \(hw.model) |\n"
        s += "| 系统 | \(hw.osVersion) |\n"
        s += "| CPU 核心 | \(hw.totalCores)（性能 \(hw.perfCores) / 能效 \(hw.effCores)） |\n"
        s += "| GPU | \(hw.gpuName) · \(hw.gpuCores) 核 |\n"
        s += "| 统一内存 | \(String(format: "%.0f", hw.ramGB)) GB |\n"
        s += "| Metal 建议工作集 | \(String(format: "%.1f", hw.metalWorkingSetGB)) GB |\n"
        s += "| 实测内存带宽 | \(bandwidth.map { String(format: "%.0f GB/s", $0) } ?? "未测") |\n"
        s += "| 磁盘可用 | \(String(format: "%.0f", hw.diskFreeGB)) GB |\n\n"
        s += "## 推荐（上下文 \(contextTokens) tokens）\n\n"
        // estTokS 可能来自本机实测（Advisor 命中 benchmarks 时直接返回真实值），
        // 表头不能一律写「估算」，逐行标来源。
        s += "| 模型 | 参数 | Q4 体积 | 需求 | 判定 | tok/s | 速度来源 |\n|---|---|---|---|---|---|---|\n"
        for a in ranked.prefix(20) where a.level != .tooHeavy {
            let src = benchmarks[a.model.name] != nil ? "实测" : "估算"
            s += String(format: "| %@ | %.1fB | %.1f GB | %.1f GB | %@ | %.0f | %@ |\n",
                        a.model.name, a.model.paramsB, a.model.q4GB, a.needGB,
                        a.level.label, a.estTokS, src)
        }
        s += "\n## 已装模型\n\n"
        for m in installed {
            s += "- \(m.name) · \(String(format: "%.1f", m.sizeGB)) GB · \(m.engine)\n"
        }
        if !benchRecords.isEmpty {
            s += "\n## 实测记录\n\n| 模型 | 实测 tok/s | 预填充 tok/s | tokens | 时间 |\n|---|---|---|---|---|\n"
            for r in benchRecords.values.sorted(by: { $0.tps > $1.tps }) {
                s += String(format: "| %@ | %.1f | %.0f | %d | %@ |\n",
                            r.model, r.tps, r.prefill, r.tokens, Report.recordStamp(r.at))
            }
        }
        if !lctxRecords.isEmpty {
            s += "\n## 长上下文稳定性测试\n\n| 模型 | 结果 | 上下文档位 | 模型回答 |\n|---|---|---|---|\n"
            for r in lctxRecords.values.sorted(by: { $0.ctxTokens > $1.ctxTokens }) {
                s += "| \(r.model) | \(r.passed ? "✅ 通过" : "⚠️ 未通过") | \(r.ctxTokens) token | \(r.answer) |\n"
            }
            s += "\n> 测试法：把答案藏在长文本末尾（大海捞针），答对说明该档上下文下注意力还稳定。\n"
        }
        s += "\n> 体积与适配参考 localmodel.run（2026-11）；标「估算」的速度按本机实测带宽推算，误差约 ±30%，以本机实测为准。\n"
        s += Report.footer
        let path = NSHomeDirectory() + "/Desktop/MindModel体检报告-\(Int(Date().timeIntervalSince1970)).md"
        do {
            try s.write(toFile: path, atomically: true, encoding: .utf8)
            toast = "已导出到桌面"
            NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: NSHomeDirectory() + "/Desktop")
        } catch {
            toast = "导出失败：\(error.localizedDescription)"
        }
    }
}

@main
struct MindModelApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                .frame(minWidth: 1040, minHeight: 700)
                .onAppear {
                    if state.hw.ramGB == 0 { state.boot() }
                    // 无人值守续传：MM_AUTORESUME=1 时启动即恢复全部未完成任务。
                    // 用于下载异常修复后自动接管，不必人工点「全部恢复」。
                    if ProcessInfo.processInfo.environment["MM_AUTORESUME"] == "1" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            state.resumeAllDownloads()
                        }
                    }
                    // 无人值守补配套文件：MM_FETCH_URL + MM_FETCH_NAME 同时给定时自动下载。
                    if let u = ProcessInfo.processInfo.environment["MM_FETCH_URL"],
                       let name = ProcessInfo.processInfo.environment["MM_FETCH_NAME"],
                       let url = URL(string: u) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            state.fetchDirect(url: url, saveName: name)
                        }
                    }
                    // 无人值守试跑：MM_PROBE=<模型名> 启动后自动验证一次并打印结果。
                    // 用于在终端复现「注册成功但加载 500」这类问题，不必手点界面。
                    if let p = ProcessInfo.processInfo.environment["MM_PROBE"], !p.isEmpty {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                            state.probeModel(p)
                        }
                    }
                    // 无人值守出图：MM_IMG=<模型 id> 启动即真跑一次文生图。
                    // 与界面共用同一套参数组装与日志解析，用来复现「只转圈不出图」。
                    if let m = ProcessInfo.processInfo.environment["MM_IMG"], !m.isEmpty {
                        let p = ProcessInfo.processInfo.environment["MM_IMG_PROMPT"]
                            ?? "a photo of a red apple on a wooden table, soft daylight"
                        let ex = ProcessInfo.processInfo.environment["MM_IMG_EXIT"] == "1"
                        let ps = ProcessInfo.processInfo.environment["MM_IMG_PRESET"]
                        let sm = ProcessInfo.processInfo.environment["MM_IMG_SAMPLER"]
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                            state.img.autoRun(modelID: m, prompt: p, exitWhenDone: ex, preset: ps, sampler: sm)
                        }
                    }
                    // 无人值守改图：MM_EDIT=<底图路径>，可选 MM_EDIT_RECT="x0,y0,w,h"（归一化）、
                    // MM_EDIT_STRENGTH、MM_EDIT_PROMPT。跑完打印遮罩内/外差异，用来验「只改遮罩区」。
                    if let ip = ProcessInfo.processInfo.environment["MM_EDIT"], !ip.isEmpty {
                        let env = ProcessInfo.processInfo.environment
                        let p = env["MM_EDIT_PROMPT"]
                            ?? "a photo of an old stone arch bridge over a river, soft daylight, an old stone lantern beside the arch"
                        let ex = env["MM_EDIT_EXIT"] == "1"
                        var rect: CGRect? = nil
                        if let s = env["MM_EDIT_RECT"] {
                            let v = s.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                            if v.count == 4 {
                                rect = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
                            } else {
                                print("MM_EDIT_WARN bad MM_EDIT_RECT=\(s)（要 4 个逗号分隔的 0…1 数值）")
                                fflush(stdout)
                            }
                        }
                        let st = Double(env["MM_EDIT_STRENGTH"] ?? "") ?? 0.75
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                            state.img.autoEdit(initPath: ip, prompt: p, rect: rect, strength: st,
                                               modelID: env["MM_EDIT_MODEL"], exitWhenDone: ex)
                        }
                    }
                    // 无人值守合并：MM_MERGE=<模型 id> 启动即跑「LoRA → 权重」的两步合并。
                    // 合并要 3–4 分钟且中途要吃 9.5 GB，靠手点界面验证太慢，也难复现。
                    if let m = ProcessInfo.processInfo.environment["MM_MERGE"], !m.isEmpty {
                        let ex = ProcessInfo.processInfo.environment["MM_MERGE_EXIT"] == "1"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            state.img.autoMerge(modelID: m, exitWhenDone: ex)
                        }
                    }
                    // 自动化视觉回归：MM_SNAPSHOT=<path> 时把当前界面离屏渲染成 PNG 后退出。
                    // 不依赖窗口焦点与录屏权限，CI 里也能跑。
                    if let out = ProcessInfo.processInfo.environment["MM_SNAPSHOT"] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                            let w = Double(ProcessInfo.processInfo.environment["MM_SNAP_W"] ?? "") ?? 900
                            let view = PageStack().environmentObject(state)
                                .frame(width: w)
                                .padding(18)
                                .background(Color(nsColor: .windowBackgroundColor))
                            let r = ImageRenderer(content: view)
                            r.scale = 2
                            if let img = r.nsImage,
                               let tiff = img.tiffRepresentation,
                               let rep = NSBitmapImageRep(data: tiff),
                               let png = rep.representation(using: .png, properties: [:]) {
                                try? png.write(to: URL(fileURLWithPath: out))
                            }
                            NSApp.terminate(nil)
                        }
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
