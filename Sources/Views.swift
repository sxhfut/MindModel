import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 视觉组件

enum T {
    static let card = Color.primary.opacity(0.055)
    static let line = Color.primary.opacity(0.10)
    static let accent = Color(red: 0.42, green: 0.55, blue: 0.98)
    static let good = Color(red: 0.30, green: 0.78, blue: 0.62)
    static let warn = Color(red: 0.95, green: 0.68, blue: 0.32)
    static let bad = Color(red: 0.93, green: 0.42, blue: 0.42)
}

struct Card<C: View>: View {
    var pad: CGFloat = 14
    @ViewBuilder var content: C
    var body: some View {
        content
            .padding(pad)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(T.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(T.line, lineWidth: 0.7))
    }
}

struct Badge: View {
    let text: String
    var color: Color = T.accent
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.30), lineWidth: 0.6))
    }
}

func fitColor(_ l: FitLevel) -> Color {
    switch l {
    case .plenty: return T.good
    case .smooth: return Color(red: 0.42, green: 0.70, blue: 0.96)
    case .ok: return Color(red: 0.62, green: 0.62, blue: 0.70)
    case .tight: return T.warn
    case .tooHeavy: return T.bad
    }
}

struct MetricCard: View {
    let title: String
    let value: String
    var sub: String = ""
    var tint: Color = .primary
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                Text(value).font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundStyle(tint)
                if !sub.isEmpty {
                    Text(sub).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct KeyRow: View {
    let k: String
    let v: String
    var body: some View {
        HStack(alignment: .top) {
            Text(k).font(.system(size: 14)).foregroundStyle(.secondary)
                .frame(width: 150, alignment: .leading)
            Text(v).font(.system(size: 14, weight: .medium)).foregroundStyle(.primary)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
    }
}

/// 小标题加一句说明。说明文字比标题长是常态，所以给足两行以上，
/// 不要在窄栏里把话截断——截断的说明等于没写。
struct Bullet: View {
    let head: String
    let detail: String
    init(_ head: String, _ detail: String) {
        self.head = head
        self.detail = detail
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(head).font(.system(size: 13, weight: .semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 搜索框。离屏渲染画不了 AppKit 的文本输入控件，会整块涂成黄色占位，
/// 所以截图模式下换成长得一样的静态框，别的路径不改。
struct SearchBox: View {
    let placeholder: String
    @Binding var text: String
    var width: CGFloat = 150
    @EnvironmentObject var s: AppState

    var body: some View {
        Group {
            if s.snapshot {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11))
                    Text(text.isEmpty ? placeholder : text).font(.system(size: 12))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(height: 21)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(T.line, lineWidth: 0.7))
            } else {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.roundedBorder).controlSize(.small)
            }
        }
        .frame(width: width)
    }
}

/// 宽版搜索框：离屏渲染画不了 AppKit 输入控件，会整块涂成黄色 ⊗ 占位块，
/// 截图模式换成长得一样的静态框，正常路径仍是原生 TextField（可输入、可回车提交）。
struct WideSearchField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}
    @EnvironmentObject var s: AppState

    var body: some View {
        Group {
            if s.snapshot {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11))
                    Text(text.isEmpty ? placeholder : text)
                        .font(.system(size: 12)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(height: 21)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(T.line, lineWidth: 0.7))
            } else {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(onSubmit)
            }
        }
    }
}

/// 截图模式下的静态分段控件（替代 .segmented Picker）。
/// 保持与原生分段控件相近的高度与宽度，视觉回归图才不会失真。
struct StaticSegmented: View {
    let labels: [String]
    let selected: String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(labels, id: \.self) { l in
                Text(l)
                    .font(.system(size: 11))
                    .foregroundStyle(l == selected ? .primary : .secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(l == selected ? Color.primary.opacity(0.13) : Color.clear))
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.primary.opacity(0.06)))
    }
}

/// 截图模式下的静态步进器（替代 Stepper）。
struct StaticStepper: View {
    let value: Int

    var body: some View {
        HStack(spacing: 8) {
            Text("\(value)")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(T.accent)
            HStack(spacing: 6) {
                Image(systemName: "minus").font(.system(size: 9))
                Divider().frame(height: 11)
                Image(systemName: "plus").font(.system(size: 9))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.primary.opacity(0.07)))
        }
    }
}

struct SectionHead: View {
    let title: String
    var sub: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 15, weight: .semibold))
            if !sub.isEmpty {
                Text(sub).font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 页面容器

/// 页头 + 当前页签内容。抽出来是为了让离屏快照（MM_SNAPSHOT）能绕开 ScrollView
/// 直接渲染——ScrollView 在 ImageRenderer 里不出内容，会把整屏渲染成空白。
struct PageStack: View {
    @EnvironmentObject var s: AppState
    var scrolls = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Header()
            switch s.tab {
            case .overview: OverviewView()
            case .hardware: HardwareView()
            case .recommend: RecommendView()
            case .task: TaskView()
            case .installed: InstalledView()
            case .online: OnlineModelsView()
            case .importGGUF: GGUFView()
            case .bench: BenchView()
            case .chat: ChatView()
            case .imageGen: ImageGenView(st: s.img)
            case .agent: AgentView()
            case .about: AboutView()
            }
            Spacer(minLength: 20)
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 根视图

struct RootView: View {
    @EnvironmentObject var s: AppState

    var body: some View {
        HStack(spacing: 0) {
            Rail()
            Divider().opacity(0.5)
            ScrollView {
                PageStack()
            }
        }
        .background(LinearGradient(colors: [T.accent.opacity(0.05), Color.clear],
                                   startPoint: .topLeading, endPoint: .center))
        .overlay(alignment: .bottom) {
            if let t = s.toast {
                Text(t)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(T.line))
                    .padding(.bottom, 18)
                    .transition(.opacity)
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                            withAnimation { s.toast = nil }
                        }
                    }
            }
        }
    }
}

struct Rail: View {
    @EnvironmentObject var s: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            VStack(alignment: .leading, spacing: 1) {
                Text("MindModel").font(.system(size: 15, weight: .bold, design: .rounded))
                Text("本机模型顾问").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 22)
            .padding(.bottom, 14)

            ForEach(AppState.Tab.allCases) { t in
                Button {
                    withAnimation(.easeOut(duration: 0.12)) { s.tab = t }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: t.icon)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 15)
                        Text(t.rawValue).font(.system(size: 14, weight: s.tab == t ? .semibold : .regular))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(s.tab == t ? T.accent.opacity(0.16) : Color.clear))
                    .foregroundStyle(s.tab == t ? T.accent : Color.primary.opacity(0.78))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 7)
            }

            Spacer(minLength: 8)

            VStack(alignment: .leading, spacing: 4) {
                Text(s.hw.chip).font(.system(size: 12, weight: .semibold))
                Text("\(String(format: "%.0f", s.hw.ramGB)) GB 统一内存 · \(s.hw.gpuCores) GPU 核")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Text("可用预算 \(String(format: "%.0f", s.budgetGB)) GB")
                    .font(.system(size: 11)).foregroundStyle(T.accent)
                // 构建时间戳。build.sh 会先删掉 .app 再重建，而正在运行的进程仍持有旧代码，
                // 于是「新加的功能看不到」几乎总是因为看的是旧窗口。把构建时间摆在界面上，
                // 一眼就能判断窗口里的到底是不是最新的那一份。
                Text("构建 \(BuildStamp.text)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .help("应用包的最后修改时间。若比你刚编译的时间早，说明这个窗口是旧实例，退出重开即可。")
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 16)
        }
        .frame(width: 196)
        .background(Color.primary.opacity(0.025))
    }
}

struct Header: View {
    @EnvironmentObject var s: AppState

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(s.tab.rawValue).font(.system(size: 24, weight: .bold, design: .rounded))
                Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Spacer()
            if s.pullTag != nil {
                PullProgressBar()
            } else if let b = s.busy {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text(b).font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.bottom, 2)
    }

    var subtitle: String {
        switch s.tab {
        case .overview: return "按真实硬件给出可用模型清单，速度可实测"
        case .hardware: return "统一内存、Metal 工作集与实测带宽"
        case .recommend: return "上下文 \(s.contextTokens / 1024)K 下的适配判定与速度估算"
        case .task: return "按你的角色与具体任务，在跑得动的模型里挑最合用的"
        case .installed: return "检测本机推理引擎与已下载模型"
        case .online: return "魔搭 + HuggingFace 镜像双源搜索，清单外的模型也能找"
        case .importGGUF: return "任意 .gguf 均可导入，无模型白名单"
        case .bench: return "跳过估算，直接让 Ollama 跑一次"
        case .chat: return "用装好的模型直接对话，可带图片"
        case .imageGen: return "文生图走另一套权重与运行时；这里标明每套究竟改到了哪一层"
        case .agent: return "让模型动手：读文件、搜代码、写文件、跑命令、生成图片"
        case .about: return "出品单位、负责人、联系方式，以及哪些还没验证"
        }
    }
}

// MARK: - 拉取进度

/// 顶部常驻的模型下载进度条。放在 Header 的 busy 位置，任意页签都能看到。
/// 断点续传由 Ollama 原生保证：中断后已下载层保留，重新拉取只补缺失部分。
struct PullProgressBar: View {
    @EnvironmentObject var s: AppState

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if s.pullVerifying {
                        ProgressView().controlSize(.mini)
                        Text("校验已下载层…（断点续传）")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    } else if let layer = s.pullLayer {
                        Text(layer.hash.prefix(8))
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        if !layer.done.isEmpty {
                            Text("\(layer.done)/\(layer.total)")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        if !layer.speed.isEmpty {
                            Text(layer.speed).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        if !layer.eta.isEmpty {
                            Text("剩 \(layer.eta)").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(s.busy ?? "拉取中…").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.10))
                        Capsule()
                            .fill(T.accent)
                            .frame(width: max(4, geo.size.width * min(1.0, s.pullLayer?.pct ?? 0)))
                    }
                }
                .frame(width: 150, height: 5)
            }
            Button {
                s.cancelPull()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("取消拉取（已下载部分保留，可续传）")
        }
    }
}

// MARK: - 拉取按钮

/// 统一的「拉取」按钮。该 tag 正在拉取时显示「拉取中」并禁止重复点击；
/// 拉取是 Ollama 原生断点续传，中断后重新点即可续传，不会重下。
struct PullButton: View {
    @EnvironmentObject var s: AppState
    let tag: String
    var prominent = false

    var body: some View {
        if s.pullTag == tag {
            Button {
                s.cancelPull()
            } label: {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text("拉取中").font(.system(size: 13))
                }
            }
            .buttonStyle(.bordered).controlSize(.small)
            .help("正在拉取 \(tag)。点击取消（已下载层保留）")
        } else {
            if prominent {
                Button("拉取") { s.runPull(tag) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(s.pullTag != nil)
                    .help("ollama pull \(tag)")
            } else {
                Button("拉取") { s.runPull(tag) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(s.pullTag != nil)
                    .help("ollama pull \(tag)")
            }
        }
    }
}

// MARK: - 文生图后端按钮

/// 图像模型的后端引导按钮。Ollama 跑不了文生图，需要 ComfyUI 或 stable-diffusion.cpp。
/// 已装则引导去引擎页查看，未装则给安装入口，不虚标「点一下出图」。
struct ImageBackendButton: View {
    @EnvironmentObject var s: AppState

    var body: some View {
        if s.hasImageBackend {
            let names = s.imageBackends.map { $0.name }.joined(separator: " / ")
            Button("后端已就绪") {
                s.tab = .installed
            }
            .buttonStyle(.bordered).controlSize(.small)
            .help("已检测到 \(names)，去「已装与引擎」查看")
        } else {
            Menu {
                Button("安装 ComfyUI") {
                    if let u = URL(string: "https://www.comfy.org") { NSWorkspace.shared.open(u) }
                }
                Button("安装 stable-diffusion.cpp") {
                    if let u = URL(string: "https://github.com/leejet/stable-diffusion.cpp") { NSWorkspace.shared.open(u) }
                }
            } label: {
                Text("需图后端")
                    .font(.system(size: 13))
                    .foregroundStyle(T.warn)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Ollama 不跑文生图；需先装 ComfyUI 或 stable-diffusion.cpp 作为独立后端")
        }
    }
}

// MARK: - 概览

struct OverviewView: View {
    @EnvironmentObject var s: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                MetricCard(title: "权重预算", value: String(format: "%.0f GB", s.budgetGB),
                           sub: "Metal 建议工作集 \(String(format: "%.0f", s.hw.metalWorkingSetGB)) GB",
                           tint: T.accent)
                MetricCard(title: "实测内存带宽", value: s.bandwidth.map { String(format: "%.0f GB/s", $0) } ?? "待测",
                           sub: "决定 decode 速度上限", tint: s.bandwidth == nil ? .secondary : T.good)
                MetricCard(title: "建议档位", value: s.sweetSpot,
                           sub: s.fitCount == Catalog.all.count
                                ? "全部 \(Catalog.all.count) 个候选装得下"
                                : "\(s.fitCount)/\(Catalog.all.count) 个候选可承载",
                           tint: T.good)
                MetricCard(title: "磁盘可用", value: String(format: "%.0f GB", s.hw.diskFreeGB),
                           sub: "共 \(String(format: "%.0f", s.hw.diskTotalGB)) GB", tint: .primary)
            }

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHead(title: "首选三个", sub: "按参数规模 × 适配余量排序，非声望排序")
                    ForEach(s.ranked.prefix(3)) { a in
                        ModelRow(advice: a, compact: false)
                    }

                    SectionHead(title: "本机模型盘", sub: "已装多少、占多少、有没有该清的")
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline, spacing: 16) {
                                stat("已装", "\(s.installed.filter { !s.isCloud($0) }.count) 个")
                                stat("占用", String(format: "%.0f GB", localGB))
                                stat("可回收", String(format: "%.1f GB", s.disk.reclaimableGB))
                                stat("待处理", "\(s.issues.count) 条")
                                Spacer()
                            }
                            if let first = s.issues.first {
                                HStack(spacing: 6) {
                                    Circle().fill(sevColor(first.severity)).frame(width: 6, height: 6)
                                    Text(first.title).font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Spacer()
                                }
                            } else {
                                Text(s.installed.isEmpty
                                     ? "还没有装模型。到「模型推荐」点拉取，或到「导入 GGUF」加载本地文件。"
                                     : "每个模型的数据层都能对上，没有无主数据块。")
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            HStack(spacing: 8) {
                                Button("去模型管理") { s.tab = .installed }
                                    .buttonStyle(.bordered).controlSize(.small)
                                Button("重新体检") { s.scanDisk() }
                                    .buttonStyle(.bordered).controlSize(.small)
                                Spacer()
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    SectionHead(title: "判定依据", sub: "这份结论是怎么算出来的")
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            bullet("可用内存怎么算", "GPU 和 CPU 共用一块内存，所以没有独立显存。可用上限取 Metal 建议工作集与物理内存 80% 中的较小值，这台机器是 \(String(format: "%.1f", s.hw.metalWorkingSetGB)) GB 与 \(String(format: "%.1f", s.budgetGB)) GB。")
                            bullet("速度怎么估", "每生成一个 token 都要把用到的权重从内存读一遍，速度约等于带宽除以每 token 字节数。MoE 只读激活的专家，因此比同体积 dense 模型快很多。")
                            bullet("为什么有的模型不推荐", "容量够但估算速度低于 8 tok/s 的标「偏慢」；低于该用途速度下限的不进推荐。只按体积筛会推出一堆跑不动的模型。")
                            bullet("估算与实测", "速度先按带宽推算。跑过实测后以实测值为准，界面用不同颜色区分两者。")
                        }
                    }
                    Button {
                        s.exportReport()
                    } label: {
                        Label("导出体检报告（markdown）", systemImage: "square.and.arrow.up")
                            .font(.system(size: 13))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .onAppear {
            if s.bandwidth == nil { s.measureBandwidth() }
            if s.installed.isEmpty { s.refreshInstalled() }
            if s.disk.root.isEmpty { s.scanDisk() }
        }
    }

    var localGB: Double {
        s.installed.filter { !s.isCloud($0) }.reduce(0) { $0 + $1.sizeGB }
    }

    func stat(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.system(size: 12)).foregroundStyle(.secondary)
            Text(v).font(.system(size: 15, weight: .semibold, design: .rounded))
        }
    }

    func sevColor(_ s: HealthIssue.Severity) -> Color {
        switch s {
        case .critical: return T.bad
        case .warning: return T.warn
        case .info: return Color.secondary
        }
    }

    func bullet(_ h: String, _ d: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(h).font(.system(size: 13, weight: .semibold))
            Text(d).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 硬件

struct HardwareView: View {
    @EnvironmentObject var s: AppState

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Card {
                VStack(alignment: .leading, spacing: 0) {
                    KeyRow(k: "芯片", v: s.hw.chip)
                    Divider().opacity(0.4)
                    KeyRow(k: "机型标识", v: s.hw.model)
                    Divider().opacity(0.4)
                    KeyRow(k: "系统", v: s.hw.osVersion)
                    Divider().opacity(0.4)
                    KeyRow(k: "CPU 核心", v: "\(s.hw.totalCores) 核（性能 \(s.hw.perfCores) / 能效 \(s.hw.effCores)）")
                    Divider().opacity(0.4)
                    KeyRow(k: "GPU", v: "\(s.hw.gpuName) · \(s.hw.gpuCores) 核")
                    Divider().opacity(0.4)
                    KeyRow(k: "统一内存", v: String(format: "%.1f GB", s.hw.ramGB))
                    Divider().opacity(0.4)
                    KeyRow(k: "Metal 建议工作集", v: String(format: "%.1f GB", s.hw.metalWorkingSetGB))
                    Divider().opacity(0.4)
                    KeyRow(k: "统一内存架构", v: s.hw.unified ? "是（CPU/GPU 共享）" : "否")
                    Divider().opacity(0.4)
                    KeyRow(k: "磁盘", v: String(format: "可用 %.0f GB / 共 %.0f GB", s.hw.diskFreeGB, s.hw.diskTotalGB))
                }
            }
            .frame(maxWidth: 460)

            VStack(alignment: .leading, spacing: 12) {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHead(title: "内存带宽实测", sub: "多核 memcpy 三轮回环，读+写计双倍流量")
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(s.bandwidth.map { String(format: "%.0f", $0) } ?? "—")
                                .font(.system(size: 34, weight: .bold, design: .rounded))
                                .foregroundStyle(T.accent)
                            Text("GB/s").font(.system(size: 13)).foregroundStyle(.secondary)
                            Spacer()
                            Button(s.measuring ? "测量中…" : "重新测量") { s.measureBandwidth() }
                                .buttonStyle(.bordered).controlSize(.small)
                                .disabled(s.measuring)
                        }
                        Text("这是 CPU 侧可达带宽，通常低于厂商标称峰值；LLM decode 在 Metal 下约能吃掉其中的 60–75%。本工具用它乘 0.45 作为保守系数估算 tok/s。")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 6) {
                        SectionHead(title: "怎么读这些数", sub: "")
                        Text("• 能装多大：权重 + KV cache + 1.6 GB 运行时 ≦ 预算\n• 跑多快：dense 模型基本与体积成反比；MoE 只看激活参数\n• 上下文越长，KV 吃掉的预算越多：64K 会让 30B 多花 3–8 GB")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
            }
        }
    }
}

// MARK: - 推荐

struct RecommendView: View {
    @EnvironmentObject var s: AppState

    let levels: [FitLevel] = [.plenty, .smooth, .ok, .tight, .tooHeavy]

    var body: some View {
        let ranked = s.ranked
        return VStack(alignment: .leading, spacing: 12) {
            Card {
                VStack(alignment: .leading, spacing: 9) {
                    SectionHead(title: "按用途自动匹配", sub: "选场景直接给结论；候选池按用途收窄，再按「规模 × 速度达标」打分")
                    HStack(spacing: 7) {
                        ForEach(Purpose.allCases) { p in
                            filterChip(p.rawValue, s.purpose == p) { s.purpose = p }
                        }
                        Spacer()
                    }
                    if let pair = s.match(s.purpose) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(pair.0.model.name)
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .foregroundStyle(T.accent)
                            Badge(text: pair.0.level.label, color: fitColor(pair.0.level))
                            Spacer()
                            if let tag = pair.0.model.tag {
                                PullButton(tag: tag)
                            } else if pair.0.model.cat == .image {
                                ImageBackendButton()
                            } else {
                                Button("HF 搜索") { s.openHF(pair.0.model.name) }
                                    .buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                        Text(pair.1).font(.system(size: 13)).foregroundStyle(.secondary)
                        let alts = altLine(s.purpose)
                        if !alts.isEmpty {
                            Text(alts).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("该用途下没有能在 \(String(format: "%.0f", s.budgetGB)) GB 预算内跑起来的模型，建议放宽上下文或降低量化。")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 8) {
                filterChip("全部", s.category == nil) { s.category = nil }
                ForEach(ModelCategory.allCases) { c in
                    filterChip(c.rawValue, s.category == c) { s.category = c }
                }
                Spacer()
                filterChip("长上下文✓ \(s.lctxRecords.values.filter(\.passed).count)", s.lctxOnly) {
                    s.lctxOnly.toggle()
                }
                Text("上下文").font(.system(size: 13)).foregroundStyle(.secondary)
                Picker("", selection: $s.contextTokens) {
                    ForEach(s.ctxOptions, id: \.self) { v in
                        Text("\(v / 1024)K").tag(v)
                    }
                }
                .labelsHidden()
                .frame(width: 92)
                .controlSize(.small)
            }

            HStack(spacing: 6) {
                Text("需求 = 权重 + KV + 1.6 GB 运行时；判定阈值基于 \(String(format: "%.0f", s.budgetGB)) GB 预算")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Text("\(ranked.count) 个候选").font(.system(size: 12)).foregroundStyle(.secondary)
            }

            // 档位分布：一眼看出这台机器是在"随便挑"还是"只能挑几个"
            HStack(spacing: 14) {
                ForEach(levels, id: \.label) { l in
                    let n = ranked.filter { $0.level == l }.count
                    HStack(spacing: 5) {
                        Circle().fill(fitColor(l)).frame(width: 6, height: 6)
                        Text(l.label).font(.system(size: 12)).foregroundStyle(.secondary)
                        Text("\(n)").font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(n == 0 ? Color.secondary : .primary)
                    }
                }
                Spacer()
            }

            if s.lctxOnly && ranked.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(T.warn)
                    Text(s.lctxRecords.isEmpty
                         ? "还没有跑过长上下文测试，先去「实测」页对心仪模型跑一次「长上下文稳定性测试」，再回来筛选。"
                         : "已测模型里暂无在当前分类 + 预算下能跑起来、又通过长上下文测试的；可放宽上下文或换一类再看。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(T.warn.opacity(0.08)))
            }

            if s.category == nil {
                ForEach(ModelCategory.allCases) { c in
                    let rows = ranked.filter { $0.model.cat == c }
                    if !rows.isEmpty {
                        HStack(spacing: 8) {
                            Text(c.rawValue).font(.system(size: 13, weight: .semibold))
                            Text("\(rows.count)").font(.system(size: 12, design: .rounded))
                                .foregroundStyle(.secondary)
                            Rectangle().fill(T.line).frame(height: 0.7)
                        }
                        .padding(.top, 4)
                        ForEach(rows) { a in
                            ModelRow(advice: a, compact: true)
                        }
                    }
                }
            } else {
                ForEach(ranked) { a in
                    ModelRow(advice: a, compact: true)
                }
            }
        }
    }

    func altLine(_ p: Purpose) -> String {
        let alts = Array(s.topMatches(p, limit: 3).dropFirst())
        guard !alts.isEmpty else { return "" }
        return "备选：" + alts.map {
            "\($0.model.name)（\(String(format: "%.0f", $0.estTokS)) tok/s）"
        }.joined(separator: " · ")
    }

    func filterChip(_ t: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.system(size: 13, weight: on ? .semibold : .regular))
                .padding(.horizontal, 10).padding(.vertical, 4.5)
                .background(Capsule().fill(on ? T.accent.opacity(0.18) : Color.primary.opacity(0.05)))
                .foregroundStyle(on ? T.accent : Color.primary.opacity(0.75))
                .overlay(Capsule().strokeBorder(on ? T.accent.opacity(0.35) : T.line, lineWidth: 0.6))
        }
        .buttonStyle(.plain)
    }
}

struct ModelRow: View {
    @EnvironmentObject var s: AppState
    let advice: Advice
    var compact: Bool

    var body: some View {
        let a = advice
        Card(pad: 11) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(a.model.name).font(.system(size: 14, weight: .semibold))
                        if a.model.activeB < a.model.paramsB {
                            Text("MoE").font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(T.accent.opacity(0.15)).foregroundStyle(T.accent)
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                        Badge(text: a.level.label, color: fitColor(a.level))
                        if a.model.cat.chattable && a.level != .tooHeavy && a.estTokS < 8 {
                            Badge(text: "偏慢", color: T.warn)
                        }
                        if !a.model.cat.chattable {
                            Badge(text: a.model.cat.rawValue, color: T.accent)
                        }
                        if let r = s.lctxRecords[a.model.name], r.passed {
                            Badge(text: "长上下文 \(r.ctxTokens / 1024)K✓", color: T.good)
                        }
                    }
                    Text("\(String(format: "%.1f", a.model.paramsB))B\(a.model.activeB < a.model.paramsB ? " / 激活 \(String(format: "%.1f", a.model.activeB))B" : "") · Q4 \(String(format: "%.1f", a.model.q4GB)) GB · \(a.model.note)")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineLimit(compact ? 1 : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)

                if !compact {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(String(format: "%.1f GB", a.needGB))
                            .font(.system(size: 13, weight: .medium))
                        Text(String(format: "占预算 %.0f%%", a.ratio * 100))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .trailing, spacing: 3) {
                    if a.model.cat.chattable {
                        Text(String(format: "%.0f", a.estTokS))
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(a.estTokS > 25 ? T.good : (a.estTokS > 8 ? .primary : T.warn))
                        Text(s.benchmarks[a.model.name] != nil ? "实测 tok/s" : "估算 tok/s")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .help(s.benchmarks[a.model.name] != nil
                                  ? "本机跑过这个模型，是 eval_count / eval_duration 算出来的真实速度"
                                  : "未实测，按保守系数（0.45）估的——大 dense 模型会明显偏低。"
                                    + "「在线模型」页用的是按实测校准过的模型，同一模型两页数值可能差 1.5–2.5 倍；"
                                    + "想拿到准确值，去「实测」页跑一次。")
                    } else {
                        // 出图、转写、重排的"每秒 token"没有意义，不要编一个数出来
                        Text("—").font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                        Text("非对话模型").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 62, alignment: .trailing)

                if compact {
                    bar(a.ratio)
                        .frame(width: 74)
                }

                if let tag = a.model.tag {
                    PullButton(tag: tag)
                } else if a.model.cat == .image {
                    ImageBackendButton()
                } else {
                    Button("HF 搜索") { s.openHF(a.model.name) }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            }
        }
    }

    func bar(_ r: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.09))
                Capsule()
                    .fill(fitColor(advice.level).opacity(0.85))
                    .frame(width: max(3, geo.size.width * min(1.0, r)))
            }
        }
        .frame(height: 5)
    }
}


// MARK: - 任务匹配

struct CapBar: View {
    let label: String
    let value: Double
    var body: some View {
        HStack(spacing: 7) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(width: 26, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(T.accent.opacity(0.85))
                        .frame(width: max(3, geo.size.width * min(1.0, value / 5.0)))
                }
            }
            .frame(height: 4)
            Text(String(format: "%.1f", value)).font(.system(size: 11, design: .rounded))
                .foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
        }
    }
}

struct TaskView: View {
    @EnvironmentObject var s: AppState

    var body: some View {
        let b = s.blend
        let (list, rep) = s.taskMatchesWithReport(b, limit: 4)
        return VStack(alignment: .leading, spacing: 12) {
            Card {
                VStack(alignment: .leading, spacing: 9) {
                    SectionHead(title: "你是谁 · 你要做什么",
                                sub: "角色决定任务清单；任务可多选——门槛取最严，权重取均值")
                    HStack(spacing: 7) {
                        ForEach(WorkRole.allCases) { r in
                            chip(r.rawValue, s.role == r) { s.pickRole(r) }
                        }
                        Spacer()
                    }
                    HStack(spacing: 7) {
                        ForEach(s.role.tasks) { t in
                            chipMulti(t.rawValue, s.tasks.contains(t)) { s.toggleTask(t) }
                        }
                        Spacer()
                    }

                    // 合并后的门槛：多选时要说清"这个数是哪个任务定的"，否则用户不知道为什么变严了
                    HStack(spacing: 6) {
                        gatePill("上下文 ≥ \(b.minContext / 1024)K",
                                 tip: "来自「\(b.contextSource?.rawValue ?? "—")」：组合里要求最高的那个")
                        gatePill("速度 ≥ \(Int(b.minTokS)) tok/s",
                                 tip: "来自「\(b.speedSource?.rawValue ?? "—")」：组合里要求最高的那个")
                        if b.chineseHeavy {
                            gatePill("中文 ≥ 4.0",
                                     tip: "所选任务里有以中文产出为主的，中文语感低于 4.0 一律排除")
                        }
                        if b.needsVision {
                            gatePill("须支持看图", tip: "所选任务里有图表/截图理解，纯文本模型直接排除")
                        }
                        Spacer()
                        Text("已选 \(s.pickedTasks.count) 个")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        if s.pickedTasks.count > 1 {
                            Button("重置") { s.tasks = Set(s.role.tasks.prefix(1)) }
                                .buttonStyle(.bordered).controlSize(.small)
                                .help("回到该角色的第一个任务")
                        }
                    }

                    let dims = b.topDimensions(3)
                    Text("权重前 3：" + dims.map { d in
                        "\(d.0) \(String(format: "%.2f", d.1))"
                    }.joined(separator: " · "))
                        .font(.system(size: 12)).foregroundStyle(.secondary)

                    ForEach(Array(s.pickedTasks.prefix(3))) { t in
                        Text("· \(t.rawValue)：\(t.rationale)")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if s.pickedTasks.count > 3 {
                        Text("· 另 \(s.pickedTasks.count - 3) 个任务已计入权重与门槛")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }

            if let best = list.first {
                let cap = CapabilityModel.of(best.model)
                Card {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(best.model.name)
                                .font(.system(size: 17, weight: .bold, design: .rounded))
                                .foregroundStyle(T.accent)
                            Badge(text: best.level.label, color: fitColor(best.level))
                            Badge(text: "能力 \(String(format: "%.2f", s.capabilityScore(best.model, b)))/5")
                            Spacer()
                            if let tag = best.model.tag {
                                PullButton(tag: tag, prominent: true)
                                Button("复制命令") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString("ollama pull \(tag)", forType: .string)
                                    s.toast = "已复制：ollama pull \(tag)"
                                }
                                .buttonStyle(.bordered).controlSize(.small)
                            } else if best.model.cat == .image {
                                ImageBackendButton()
                            } else {
                                Button("HF 搜索") { s.openHF(best.model.name) }
                                    .buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                        VStack(spacing: 5) {
                            CapBar(label: "中文", value: cap.zh)
                            CapBar(label: "写作", value: cap.writing)
                            CapBar(label: "代码", value: cap.code)
                            CapBar(label: "数理", value: cap.math)
                            CapBar(label: "指令", value: cap.follow)
                            if cap.vision > 1.5 { CapBar(label: "视觉", value: cap.vision) }
                        }
                        Text(s.taskReason(b, best))
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Divider().opacity(0.4)
                        Text("筛选过程：" + rep.accounting)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                        ForEach(rep.warnings, id: \.self) { w in
                            Text("⚠ " + w)
                                .font(.system(size: 12)).foregroundStyle(T.warn)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                Card {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("这个组合在当前预算与上下文要求下没有合适模型。")
                            .font(.system(size: 13, weight: .medium))
                        Text("筛选过程：" + rep.accounting)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text("可减少同时选中的任务（门槛会随之放宽）、降低上下文要求，或换量化更小的版本。")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            let alts = Array(list.dropFirst())
            if !alts.isEmpty {
                SectionHead(title: "备选", sub: "同一套硬门槛之内，按综合分排；综合分 = 能力 × 家族修正 × 速度余量")
                ForEach(alts) { a in
                    Card(pad: 10) {
                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a.model.name).font(.system(size: 13, weight: .medium))
                                Text(a.model.note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text("综合 \(String(format: "%.2f", s.taskScore(a.model, b)))")
                                .font(.system(size: 12)).monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 80, alignment: .trailing)
                                .help("能力分乘上家族修正与速度余量，备选就是按这个数排的")
                            Text(String(format: "%.0f tok/s", a.estTokS))
                                .font(.system(size: 12, weight: .medium)).monospacedDigit()
                                .foregroundStyle(a.estTokS > 20 ? T.good : .primary)
                                .frame(width: 70, alignment: .trailing)
                            Text(String(format: "%.1f GB", a.needGB))
                                .font(.system(size: 12)).monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 60, alignment: .trailing)
                            Badge(text: a.level.label, color: fitColor(a.level))
                                .frame(width: 74, alignment: .trailing)
                                .padding(.leading, 6)
                        }
                    }
                }
            }

            Card {
                VStack(alignment: .leading, spacing: 5) {
                    Text("怎么读这个结论").font(.system(size: 13, weight: .medium))
                    Text("筛选顺序是容量、上下文、速度、中文语感。多选任务时，上下文取所有选中任务里要求最高的，速度取最高要求。通过筛选取后再按七维加权能力排序，权重由任务决定，所以同一个模型在「论文写作」和「代码实现」下排名不同。\n\n权重先按任务归一化到总和 1 再取平均。不归一化的话，原始权重和不同的任务会被动加码。门槛取最严而不是取平均，否则「写论文 + 看图表」这种组合会被一个两样都不行的模型拿下。\n\n能力分是按模型家族和规模推的先验值，不是公开榜单分数。排序用的是综合分：能力分乘上家族修正与速度余量，所以备选行的综合分可能比首选低一点、但速度更快。跑过实测后，速度以实测为准。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    func chip(_ t: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.system(size: 13, weight: on ? .semibold : .regular))
                .padding(.horizontal, 10).padding(.vertical, 4.5)
                .background(Capsule().fill(on ? T.accent.opacity(0.18) : Color.primary.opacity(0.05)))
                .foregroundStyle(on ? T.accent : Color.primary.opacity(0.75))
                .overlay(Capsule().strokeBorder(on ? T.accent.opacity(0.35) : T.line, lineWidth: 0.6))
        }
        .buttonStyle(.plain)
    }

    /// 多选芯片：选中态带一个对勾，让"能多选"这件事一眼可见
    func chipMulti(_ t: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 4) {
                if on {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                }
                Text(t).font(.system(size: 13, weight: on ? .semibold : .regular))
            }
            .padding(.horizontal, 10).padding(.vertical, 4.5)
            .background(Capsule().fill(on ? T.accent.opacity(0.18) : Color.primary.opacity(0.05)))
            .foregroundStyle(on ? T.accent : Color.primary.opacity(0.75))
            .overlay(Capsule().strokeBorder(on ? T.accent.opacity(0.35) : T.line, lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .help(on ? "再点一次取消（至少保留一个任务）" : "点一下加入组合")
    }

    func gatePill(_ text: String, tip: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.05)))
            .overlay(Capsule().strokeBorder(T.line, lineWidth: 0.6))
            .foregroundStyle(.secondary)
            .help(tip)
    }
}

// MARK: - 已装

struct InstalledView: View {
    @EnvironmentObject var s: AppState

    var cloudCount: Int { s.installed.filter { s.isCloud($0) }.count }
    /// 注册名累加值。Ollama 的 blob 是内容寻址的，多个注册名可以指向同一份权重，
    /// 直接相加会把共享权重算很多遍（本机 3 个 qwen4 名字共享同一份 55 GiB）。
    var localGB: Double { s.installed.filter { !s.isCloud($0) }.reduce(0) { $0 + $1.sizeGB } }
    /// 展示物理占用：blobs 目录实际文件大小，不按注册名重复计。
    var physicalGB: Double { s.disk.blobTotalGB > 0.05 ? s.disk.blobTotalGB : localGB }
    var referencedGB: Double {
        s.disk.blobTotalGB > 0.05 ? max(0, s.disk.blobTotalGB - s.disk.reclaimableGB) : 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                MetricCard(title: "已装模型", value: "\(s.installed.count) 个",
                           sub: "本地 \(s.installed.filter { !s.isCloud($0) }.count) 个注册名"
                                + (cloudCount > 0 ? " · 云端 \(cloudCount) 个" : ""),
                           tint: .primary)
                MetricCard(title: "占用磁盘", value: String(format: "%.0f GB", physicalGB),
                           sub: s.disk.blobTotalGB > 0.05
                               ? String(format: "其中 %.0f GB 被引用；按注册名累加会虚报成 %.0f GB", referencedGB, localGB)
                               : "还没体检，暂按注册名累加（含共享权重重复计）",
                           tint: .primary)
                MetricCard(title: "可回收", value: String(format: "%.1f GB", s.disk.reclaimableGB),
                           sub: "无主数据块，未被任何模型引用",
                           tint: s.disk.reclaimableGB > 0.05 ? T.warn : .secondary)
                MetricCard(title: "待处理", value: "\(s.issues.filter { $0.severity != .info }.count) 条",
                           sub: s.auditing ? "体检中…" : (s.disk.scannedAt == nil ? "还没体检" : "体检已完成"),
                           tint: s.issues.contains { $0.severity == .critical } ? T.bad
                               : (s.issues.contains { $0.severity == .warning } ? T.warn : T.good))
            }

            // 体检：读的是 ollama 的 manifests 与 blobs，不动任何文件
            Card {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        SectionHead(title: "体检", sub: "比对 manifest 声明的层与 blobs 实际存在的块")
                        Spacer()
                        Button(s.auditing ? "扫描中…" : "重新体检") { s.scanDisk() }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(s.auditing)
                    }
                    if s.disk.scannedAt == nil && s.issues.isEmpty {
                        Text("还没扫过。点「重新体检」检查模型是否完整、有没有白占空间的文件。")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    } else if s.issues.isEmpty {
                        Text("没有发现问题：\(s.disk.manifests.count) 个模型的每个数据层都能对上。")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    } else {
                        ForEach(s.issues) { i in
                            HStack(alignment: .top, spacing: 8) {
                                Circle().fill(sevColor(i.severity)).frame(width: 6, height: 6)
                                    .padding(.top, 5)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(i.title).font(.system(size: 13, weight: .medium))
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(i.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 8)
                                if let m = i.model, s.installed.contains(where: { $0.name == m }) {
                                    Button("删除") {
                                        s.requestDelete(s.installed.filter { $0.name == m })
                                    }
                                    .buttonStyle(.bordered).controlSize(.small)
                                    .tint(T.bad)
                                } else if i.model == nil && s.disk.reclaimableGB > 0.05 {
                                    // 孤儿数据块：必须先二次确认，且 manifest 损坏时一律禁用
                                    Button(s.hasBrokenManifest
                                           ? "回收已禁用（引用关系不可信）"
                                           : "回收 \(String(format: "%.1f GB", s.disk.reclaimableGB))") {
                                        s.reclaimOrphans()
                                    }
                                    .buttonStyle(.bordered).controlSize(.small)
                                    .tint(s.hasBrokenManifest ? .secondary : T.warn)
                                    .disabled(s.busy != nil || s.hasBrokenManifest)
                                }
                            }
                        }
                    }
                    if s.disk.rootExists {
                        Text("仓库路径：\(s.disk.root)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                }
                // 回收是破坏性操作：必须二次确认，且明确「移入废纸篓可恢复」。
                // 放在体检卡片这一层，避免和外层「确认删除？」的 alert 互相覆盖。
                .alert("确认回收无主数据块？", isPresented: $s.confirmReclaim) {
                    Button("取消", role: .cancel) { }
                    Button("移入废纸篓", role: .destructive) { s.performReclaim() }
                } message: {
                    Text("将把 \(s.disk.orphanBlobs.count) 个无主数据块（约 \(String(format: "%.1f", s.disk.reclaimableGB)) GB）移入废纸篓，可从废纸篓恢复。检测到的模型缺数据层状态下回收会被禁用。")
                }
            }

            // 模型清单
            HStack(spacing: 8) {
                SectionHead(title: "模型清单", sub: "占预算按权重体积 ÷ 本机预算估，不含 KV 与运行时")
                Spacer()
                SearchBox(placeholder: "搜索模型名", text: $s.searchModel)
                Picker("", selection: $s.sortBy) {
                    ForEach(AppState.ModelSort.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .labelsHidden().frame(width: 96).controlSize(.small)
                Button(s.picked.count == s.visibleModels.count && !s.visibleModels.isEmpty ? "取消全选" : "全选") {
                    if s.picked.count == s.visibleModels.count { s.picked.removeAll() }
                    else { s.picked = Set(s.visibleModels.map { $0.id }) }
                }
                .buttonStyle(.bordered).controlSize(.small)
                .disabled(s.visibleModels.isEmpty)
                Button("刷新") { s.refreshInstalled(); s.scanDisk() }
                    .buttonStyle(.bordered).controlSize(.small)
            }

            if !s.picked.isEmpty {
                HStack(spacing: 8) {
                    Button {
                        s.requestDelete(s.pickedModels)
                    } label: {
                        Text(String(format: "删除所选 %d 个（%.1f GB）", s.picked.count, s.pickedGB))
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered).controlSize(.small).tint(T.bad)
                    Text("已选 \(s.picked.count) 个").font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("取消选择") { s.picked.removeAll() }
                        .buttonStyle(.plain).controlSize(.small)
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }

            if s.visibleModels.isEmpty {
                Card {
                    Text(s.installed.isEmpty
                         ? "还没有下载模型。可以到「模型推荐」里点拉取，或到「导入 GGUF」加载本地文件。"
                         : "没有匹配的模型。")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
            } else {
                ForEach(s.visibleModels) { m in
                    modelRow(m)
                }
            }

            SectionHead(title: "推理引擎", sub: "检测到的客户端，按钮打开应用或安装页")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10)], spacing: 10) {
                ForEach(s.engines) { e in
                    Card(pad: 11) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(e.name).font(.system(size: 13, weight: .semibold))
                                Badge(text: e.ready ? e.version : "未安装", color: e.ready ? T.good : T.warn)
                                Spacer()
                                Button(e.ready ? "打开" : "去安装") { s.openInstalledApp(e.name) }
                                    .buttonStyle(.bordered).controlSize(.small)
                            }
                            Text(e.role).font(.system(size: 11)).foregroundStyle(.secondary)
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if !s.log.isEmpty {
                SectionHead(title: "操作日志", sub: "")
                ScrollView {
                    Text(s.log)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(height: 140)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
            }
        }
        .onAppear { if s.disk.scannedAt == nil { s.scanDisk() } }
        .alert("确认删除？", isPresented: $s.confirmDelete) {
            Button("取消", role: .cancel) { s.pendingDelete = [] }
            Button("删除", role: .destructive) { s.performDelete() }
        } message: {
            Text(deleteMessage)
        }
    }

    var deleteMessage: String {
        let list = s.pendingDelete
        let names = list.map { "· \($0.name)（\(String(format: "%.1f", $0.sizeGB)) GB）" }.joined(separator: "\n")
        let total = list.reduce(0.0) { $0 + $1.sizeGB }
        return """
        将从 Ollama 删除以下 \(list.count) 个模型，释放约 \(String(format: "%.1f", total)) GB：

        \(names)

        删除后需要重新下载才能恢复。GGUF 源文件不会被删除。
        """
    }

    func modelRow(_ m: InstalledModel) -> some View {
        let man = s.manifest(m.name)
        // manifest 里是 10^9 字节，预算按 GiB 算，先换成同一口径再求占比
        let gib = m.sizeGB * 1_000_000_000 / 1_073_741_824
        let ratio = s.budgetGB > 1 ? gib / s.budgetGB : 0
        return Card(pad: 10) {
            HStack(spacing: 10) {
                Button { s.togglePick(m) } label: {
                    Image(systemName: s.picked.contains(m.id) ? "checkmark.square.fill" : "square")
                        .font(.system(size: 13))
                        .foregroundStyle(s.picked.contains(m.id) ? T.accent : Color.secondary)
                }
                .buttonStyle(.plain)
                .help("勾选后可批量删除")

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(m.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        // 统一能力类型徽章：一眼看出是「多模态/文本/嵌入」
                        let kind = s.modelKind(m.name)
                        if kind != .unknown {
                            Badge(text: kind.label, color: kind == .vision ? T.good : (kind == .embed ? .secondary : T.accent))
                        }
                        if let man {
                            if man.remote { Badge(text: "云端", color: T.accent) }
                            if man.capabilities.contains("tools") { Badge(text: "工具", color: .secondary) }
                            if man.capabilities.contains("thinking") { Badge(text: "思考", color: .secondary) }
                        }
                    }
                    Text(subtitle(m, man))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    // 注册后自动试跑的结果：注册成功不等于加载得起来
                    if let note = s.verifyNote[m.name] {
                        Text(note).font(.system(size: 11)).lineLimit(1)
                            .foregroundStyle(note.hasPrefix("✓") ? T.good
                                             : (note.hasPrefix("✗") ? T.bad : .secondary))
                    }
                }
                Spacer(minLength: 8)

                Text(man?.remote == true ? "云端" : String(format: "%.1f GB", m.sizeGB))
                    .font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .frame(width: 62, alignment: .trailing)
                Text(ratio > 0 ? String(format: "%.0f%%", ratio * 100) : "—")
                    .font(.system(size: 12)).monospacedDigit()
                    .foregroundStyle(ratio > 0.92 ? T.bad : (ratio > 0.72 ? T.warn : .secondary))
                    .frame(width: 46, alignment: .trailing)
                    .help("占本机预算的比例")

                Button(s.benchRunning == m.name ? "运行中…" : "实测") {
                    s.tab = .bench
                    s.benchmark(model: m.name)
                }
                .buttonStyle(.bordered).controlSize(.small)
                .disabled(s.benchRunning != nil || m.engine != "Ollama")

                Button("定位") { s.revealModel(m) }
                    .buttonStyle(.bordered).controlSize(.small)

                Button("删除") { s.requestDelete([m]) }
                    .buttonStyle(.bordered).controlSize(.small).tint(T.bad)
                    .disabled(!m.deletable)
                    .help(m.deletable ? "从 Ollama 删除这个模型" : "LM Studio 目录不归本应用管，请用它的界面删")
            }
        }
    }

    func subtitle(_ m: InstalledModel, _ man: OllamaManifest?) -> String {
        var parts = [m.engine]
        if let q = man?.quant, q != "—" { parts.append(q) }
        else if m.quant != "—" { parts.append(m.quant) }
        if let p = man?.params, p != "—" { parts.append(p) }
        if let c = man?.contextLen, c > 0 { parts.append("\(c / 1024)K 上下文") }
        if m.modified != "—" { parts.append(m.modified) }
        return parts.joined(separator: " · ")
    }

    func sevColor(_ s: HealthIssue.Severity) -> Color {
        switch s {
        case .critical: return T.bad
        case .warning: return T.warn
        case .info: return Color.secondary
        }
    }
}

// MARK: - 在线模型

/// 在应用内搜索 HuggingFace 的 GGUF 模型。与内置目录互补：
/// 内置 79 条是精心挑选的快照，这里提供清单之外、社区持续更新的模型入口。
struct OnlineModelsView: View {
    @EnvironmentObject var s: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    SectionHead(title: "搜索在线模型",
                                sub: "清单外的模型也能找。魔搭（国内直连）+ HuggingFace 双源，按下载量排序。")
                    HStack(spacing: 8) {
                        WideSearchField(placeholder: "搜模型名，如 qwen / llama / mistral…",
                                        text: $s.hfQuery) { s.searchHF() }
                        Button("搜索") { s.searchHF() }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                            .disabled(s.hfSearching)
                        Button("热门") { s.hfQuery = ""; s.searchHF() }
                            .buttonStyle(.bordered).controlSize(.small)
                        Spacer()
                    }
                    // 格式 + 参数量筛选 + 排序
                    HStack(spacing: 10) {
                        // 格式过滤：仅 GGUF / 全部格式
                        if s.snapshot {
                            StaticSegmented(labels: ModelFormat.allCases.map(\.label),
                                            selected: s.modelFormat.label)
                                .frame(maxWidth: 200)
                        } else {
                            Picker("", selection: $s.modelFormat) {
                                ForEach(ModelFormat.allCases) { f in
                                    Text(f.label).tag(f)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 200)
                            .onChange(of: s.modelFormat) {
                                s.searchHF()
                            }
                        }
                        Spacer()
                        // 参数量筛选
                        Text("参数").font(.system(size: 12)).foregroundStyle(.secondary)
                        Picker("", selection: $s.paramFilter) {
                            ForEach(ParamFilter.allCases) { f in
                                Text(f.label).tag(f)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: 90)
                        // 排序
                        Text("排序").font(.system(size: 12)).foregroundStyle(.secondary)
                        Picker("", selection: $s.sortOrder) {
                            ForEach(SortOrder.allCases) { o in
                                Text(o.label).tag(o)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: 100)
                        // 只看跑得动的
                        Toggle(isOn: $s.fitOnly) {
                            Text("只看跑得动的").font(.system(size: 12))
                        }
                        .toggleStyle(.checkbox)
                        .help("隐藏需超过本机可用内存的模型")
                    }
                    // 双源切换
                    HStack(spacing: 8) {
                        sourceChip("魔搭 ModelScope", 1, s.msResults.count)
                        sourceChip("HuggingFace", 0, s.hfResults.count)
                        Spacer()
                        // 多线程并发段数设置
                        HStack(spacing: 6) {
                            Text("并发分段").font(.system(size: 12)).foregroundStyle(.secondary)
                            Group {
                                if s.snapshot {
                                    StaticStepper(value: s.downloadSegments)
                                } else {
                                    Stepper(value: $s.downloadSegments, in: 1...32) {
                                        Text("\(s.downloadSegments)").font(.system(size: 12, weight: .semibold, design: .rounded))
                                            .foregroundStyle(T.accent)
                                    }
                                }
                            }
                            .frame(maxWidth: 150)
                        }
                    }
                    if s.hfSearching {
                        HStack(spacing: 7) {
                            ProgressView().controlSize(.small)
                            Text("正在搜索魔搭与 HuggingFace…").font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                    }
                    if let err = s.hfError {
                        Text(err).font(.system(size: 13)).foregroundStyle(T.bad)
                    }
                    // 本机基准：适配与速度估算都以此为准
                    HStack(spacing: 10) {
                        Label("\(s.hw.chip)", systemImage: "cpu")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Label(String(format: "可用 %.0f GB", s.budgetGB), systemImage: "memorychip")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        if let bw = s.bandwidth {
                            Label(String(format: "带宽 %.0f GB/s", bw), systemImage: "speedometer")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        } else {
                            Label("带宽待测", systemImage: "speedometer")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Label("评估上下文 \(s.contextTokens / 1024)K", systemImage: "text.alignleft")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        let cal = s.fitCalibration
                        if cal.active {
                            Label(String(format: "估算已按 %d 条实测校准 ×%.2f",
                                         cal.used, cal.factor),
                                  systemImage: "slider.horizontal.3")
                                .font(.system(size: 11))
                                .foregroundStyle(cal.factor < 0.9 ? T.warn : .secondary)
                                .help("公式系数按公开实测反推；这里用本机实测与公式的中位比值整体缩放。显示的条数是真正参与计算的实测数（名字里要有参数量、且能匹配到内置清单），不是记录总数")
                        } else if !s.benchmarks.isEmpty {
                            Label(String(format: "有 %d 条实测，校准未启用", s.benchmarks.count),
                                  systemImage: "slider.horizontal.3")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .help("至少需要 2 条能算出「实测/公式」比值的记录：实测的模型名里要有参数量，且能匹配到内置清单。同款模型仍会直接显示实测值，不受影响")
                        }
                        Spacer()
                    }
                    .help("每个模型下方的「适配/性能」都按这台机器的可用内存、实测带宽和当前上下文估算")
                    Text("「仅 GGUF」是本应用能直接导入 Ollama 用的格式；「全部格式」还会列出 safetensors 等原始权重（仅供了解，需转换后才能用）。两个源独立容错：魔搭直连即可；HuggingFace 源默认走 hf-mirror.com 镜像（可用 HF_ENDPOINT 覆盖），国内网络一般无需额外配置。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Text("每个模型下方那行「适配 / tok/s」是按本机可用内存、实测带宽和当前上下文算的：内存档位看「需多少 GB 占预算多少」，速度档位看 tok/s（≥25 跟手，12–25 可用，6–12 偏慢，<6 很慢）。名字里没写参数量的模型无法估算。误差约 ±30%，下载后实测最准。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }

            if !s.resumeRecords.isEmpty {
                resumeSection
            }

            if !s.downloadHistory.isEmpty {
                historySection
            }

            if !s.queueItems.isEmpty {
                queueSection
            }

            if s.searchSource == 1 {
                if !s.msResultsFiltered.isEmpty {
                    SectionHead(title: "魔搭（\(s.msResultsFiltered.count) 个）",
                                sub: "按\(s.sortOrder.label)排序 · 点「下载」直接下到本地，无需跳转")
                    ForEach(s.msResultsFiltered) { m in MSRow(model: m) }
                } else if s.hfSearched && !s.hfSearching {
                    emptyCard()
                }
            } else {
                if !s.hfResultsFiltered.isEmpty {
                    SectionHead(title: "HuggingFace（\(s.hfResultsFiltered.count) 个）",
                                sub: "按\(s.sortOrder.label)排序 · 点「下载」走 huggingface-cli，或「详情」手动下")
                    ForEach(s.hfResultsFiltered) { m in HFRow(model: m) }
                } else if s.hfSearched && !s.hfSearching {
                    emptyCard()
                }
            }
        }
        .sheet(item: $s.msListing) { listing in
            MSFilesSheet(org: listing.org, name: listing.name, model: listing.model)
        }
        .sheet(item: $s.hfListing) { listing in
            HFFilesSheet(modelId: listing.modelId)
        }
        .sheet(item: $s.detailModel) { m in
            ModelDetailSheet(model: m)
        }
        .sheet(isPresented: $s.showTermDict) {
            TermDictionarySheet()
        }
    }

    /// 断点续传区：列出磁盘上未下完的文件，一键继续或删除。
    var resumeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHead(title: "续传下载（\(s.resumeRecords.count) 个未完成）",
                        sub: "上次中断/取消的下载，已保留部分。点「继续」从断点接着下。")
            if s.resumeRecords.count > 1 {
                HStack {
                    Button("全部恢复") { s.resumeAllDownloads() }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    Spacer()
                }
            }
            ForEach(s.resumeRecords) { rec in
                Card(pad: 11) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(rec.fileName).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            HStack(spacing: 6) {
                                Badge(text: rec.source == "ms" ? "魔搭" : "HF", color: .secondary)
                                Text("已下 \(fmtBytes(rec.downloadedBytes)) / \(fmtBytes(rec.totalSize))")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(rec.percentText).font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(T.accent)
                            ProgressView(value: rec.progress)
                                .frame(width: 120)
                        }
                        Button("继续") { s.resumeDownload(rec) }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                        Button("删除") { s.discardDownload(rec) }
                            .buttonStyle(.bordered).controlSize(.small).tint(T.bad)
                    }
                }
            }
        }
    }

    /// 下载历史区：已完成下载的清单，可复用（重新导入）或删除。
    var historySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHead(title: "下载历史（\(s.downloadHistory.count) 个已完成）",
                        sub: "已完成下载的模型文件。可重新导入，或删除释放空间。")
            ForEach(s.downloadHistory) { rec in
                Card(pad: 11) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(rec.fileName).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            HStack(spacing: 6) {
                                Badge(text: rec.source == "ms" ? "魔搭" : "HF", color: .secondary)
                                Text(rec.sizeText).font(.system(size: 11)).foregroundStyle(.secondary)
                                if rec.exists {
                                    if rec.sha256 != nil {
                                        Label("已校验", systemImage: "checkmark.seal.fill")
                                            .font(.system(size: 11)).foregroundStyle(T.good)
                                    }
                                } else {
                                    Label("文件已不在", systemImage: "exclamationmark.triangle")
                                        .font(.system(size: 11)).foregroundStyle(T.warn)
                                }
                            }
                        }
                        Spacer()
                        if rec.exists {
                            Button("重新导入") {
                                if FileManager.default.fileExists(atPath: rec.localPath.path) {
                                    s.loadGGUF(paths: [rec.localPath.path])
                                }
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                        }
                        Button("删除") { s.discardHistory(rec) }
                            .buttonStyle(.bordered).controlSize(.small).tint(T.bad)
                    }
                }
            }
        }
    }

    /// 下载队列区：排队/下载中/完成/失败的文件，顺序下载，可暂停/移除/清空。
    var queueSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionHead(title: "下载队列（\(s.queueItems.count) 个）",
                            sub: "顺序下载，一个完成自动下一个。")
                Spacer()
                if s.queueRunning {
                    Button("暂停") { s.pauseQueue() }
                        .buttonStyle(.bordered).controlSize(.small).tint(T.warn)
                } else {
                    Button("继续") { s.startQueue() }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                }
                Button("清空") { s.clearQueue() }
                    .buttonStyle(.bordered).controlSize(.small).tint(T.bad)
            }
            ForEach(s.queueItems) { item in
                Card(pad: 10) {
                    HStack(spacing: 10) {
                        // 状态图标
                        Image(systemName: statusIcon(item.status))
                            .font(.system(size: 14))
                            .foregroundStyle(statusColor(item.status))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.fileName).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            HStack(spacing: 6) {
                                Badge(text: item.source == "ms" ? "魔搭" : "HF", color: .secondary)
                                Text(item.sizeText).font(.system(size: 11)).foregroundStyle(.secondary)
                                Text(statusText(item.status))
                                    .font(.system(size: 11)).foregroundStyle(statusColor(item.status))
                            }
                        }
                        Spacer()
                        // 当前项显示进度
                        if item.status == .downloading, let p = s.queueProgress, p.fileName == item.fileName {
                            VStack(alignment: .trailing, spacing: 2) {
                                ProgressView(value: p.total > 0 ? Double(p.received) / Double(p.total) : 0)
                                    .frame(width: 100)
                                Text(p.total > 0 ? "\(Int(Double(p.received)/Double(p.total)*100))%" : "")
                                    .font(.system(size: 10, design: .rounded)).foregroundStyle(.secondary)
                            }
                        }
                        if item.status != .downloading {
                            Button("移除") { s.removeQueueItem(item.id) }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    func statusIcon(_ st: QueueItem.Status) -> String {
        switch st {
        case .queued: return "clock"
        case .downloading: return "arrow.down.circle.fill"
        case .done: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }

    func statusColor(_ st: QueueItem.Status) -> Color {
        switch st {
        case .queued: return .secondary
        case .downloading: return T.accent
        case .done: return T.good
        case .failed: return T.bad
        }
    }

    func statusText(_ st: QueueItem.Status) -> String {
        switch st {
        case .queued: return "排队中"
        case .downloading: return "下载中"
        case .done: return "已完成"
        case .failed(let msg): return "失败：\(msg)"
        }
    }

    func fmtBytes(_ b: Int64) -> String {
        if b >= 1_073_741_824 { return String(format: "%.2f GB", Double(b) / 1_073_741_824.0) }
        if b >= 1_048_576 { return String(format: "%.1f MB", Double(b) / 1_048_576.0) }
        return "\(b) B"
    }

    func sourceChip(_ label: String, _ idx: Int, _ count: Int) -> some View {
        Button { s.searchSource = idx } label: {
            HStack(spacing: 5) {
                Text(label).font(.system(size: 13, weight: s.searchSource == idx ? .semibold : .regular))
                Text("\(count)").font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 4.5)
            .background(Capsule().fill(s.searchSource == idx ? T.accent.opacity(0.18) : Color.primary.opacity(0.05)))
            .foregroundStyle(s.searchSource == idx ? T.accent : Color.primary.opacity(0.75))
            .overlay(Capsule().strokeBorder(s.searchSource == idx ? T.accent.opacity(0.35) : T.line, lineWidth: 0.6))
        }
        .buttonStyle(.plain)
    }

    func emptyCard() -> some View {
        Card {
            VStack(alignment: .leading, spacing: 5) {
                Text(s.fitOnly
                     ? "没有结果。可能是「只看跑得动的」把结果都过滤掉了——取消那个勾选再看。"
                     : "没有结果。换个关键词，或点「热门」看当前社区最火的模型。")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                if s.paramFilter != .all {
                    Text("当前参数量筛选：\(s.paramFilter.label)，也会一起过滤结果。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct HFRow: View {
    @EnvironmentObject var s: AppState
    let model: HFModel

    /// 从 modelId 关键词粗判能力类型（HF 搜索 API 不直接给 tasks）
    var isVision: Bool {
        let low = model.modelId.lowercased()
        return low.contains("-vl") || low.contains("vl-") || low.contains("vision")
            || low.contains("llava") || low.contains("mllama") || low.contains("internvl")
            || low.contains("minicpm-v") || low.contains("pixtral")
    }

    /// 本地推断的一句话简介。
    var oneLineIntro: String {
        let low = model.modelId.lowercased()
        var parts: [String] = []
        if isVision { parts.append("视觉多模态理解") }
        if low.contains("instruct") || low.contains("chat") { parts.append("指令微调对话") }
        if low.contains("reasoning") || low.contains("r1") || low.contains("deepseek") { parts.append("推理增强") }
        if low.contains("coder") || low.contains("code") { parts.append("代码生成") }
        if low.contains("embed") || low.contains("bge") { parts.append("文本嵌入") }
        if parts.isEmpty {
            return model.isGGUF ? "GGUF 量化模型（点「详情」看网页介绍）" : ""
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Card(pad: 11) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(model.modelId)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        if isVision {
                            Badge(text: "多模态", color: T.good)
                        } else if model.isGGUF {
                            Badge(text: "文本", color: T.accent)
                        }
                        Badge(text: model.license, color: .secondary)
                        if model.gated {
                            Badge(text: "需授权", color: T.warn)
                        }
                    }
                    HStack(spacing: 12) {
                        Label("\(model.downloads) 下载", systemImage: "arrow.down.circle")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        Label("\(model.likes) 赞", systemImage: "heart")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    // 名字术语解读（参数量/量化/能力，hover 看解释）
                    NameDecodeLine(name: model.modelId)
                    // 本机适配 + 性能表现（没有依据时也明说，不要留空白）
                    if let fit = s.onlineFit(model.modelId) {
                        FitLine(fit: fit, budgetGB: s.budgetGB)
                        if fit.shouldWarn { FitWarnBar(fit: fit) }
                    } else {
                        FitUnknownLine(repoSizeGB: model.repoSizeGB)
                    }
                    // 一句话简介（本地从 modelId/tags 推断）
                    if !oneLineIntro.isEmpty {
                        Text(oneLineIntro)
                            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                Button("下载") { s.listHFFiles(model.modelId) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .help("应用内列出 .gguf 文件后直接下载，无需 huggingface-cli")
                Button("详情") { s.openHFModel(model.modelId) }
                    .buttonStyle(.bordered).controlSize(.small)
            }
        }
    }
}

struct MSRow: View {
    @EnvironmentObject var s: AppState
    let model: MSModel

    var body: some View {
        Card(pad: 11) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(model.chineseName.isEmpty ? "\(model.path)/\(model.name)" : model.chineseName)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    // 能力类型徽章
                    if model.isVision {
                        Badge(text: "多模态", color: T.good)
                    } else if model.isGGUF {
                        Badge(text: "文本", color: T.accent)
                    }
                    Badge(text: model.license, color: .secondary)
                }
                // 完整仓库名（作者/模型）
                Text("\(model.path)/\(model.name)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                // 名字术语解读（参数量/量化/能力，hover 看解释）
                NameDecodeLine(name: model.name)
                // 本机适配 + 性能表现（没有依据时也明说，不要留空白）
                if let fit = s.onlineFit(model.name) {
                    FitLine(fit: fit, budgetGB: s.budgetGB)
                    if fit.shouldWarn { FitWarnBar(fit: fit) }
                } else {
                    FitUnknownLine(repoSizeGB: model.repoSizeGB)
                }
                // 一句话简介（本地推断）
                if !model.oneLineIntro.isEmpty {
                    Text(model.oneLineIntro)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                // 评价 + 体积 + 下载量
                HStack(spacing: 12) {
                    if model.stars > 0 {
                        Label("\(model.stars)", systemImage: "star.fill")
                            .font(.system(size: 12)).foregroundStyle(T.warn)
                    }
                    if !model.sizeText.isEmpty {
                        Label(model.sizeText, systemImage: "internaldrive")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Label("\(model.downloads) 下载", systemImage: "arrow.down.circle")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("下载") { s.listMSFiles(model) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                Button("详情") { s.openModelDetail(model) }
                    .buttonStyle(.bordered).controlSize(.small)
            }
        }
    }
}

/// 模型详情弹层：展示「这模型是什么、有什么特点、怎么来的」。
/// 点「详情」时异步抓取魔搭详情 API（README 摘要 / 架构 / 相关论文 / 组织）。
struct ModelDetailSheet: View {
    @EnvironmentObject var s: AppState
    @Environment(\.dismiss) var dismiss
    let model: MSModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 标题栏
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.chineseName.isEmpty ? model.name : model.chineseName)
                        .font(.system(size: 16, weight: .semibold))
                    Text("\(model.path)/\(model.name)")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }.buttonStyle(.bordered).controlSize(.small)
            }

            // 本机适配：纯本地计算，进详情就能看到，不用等网络
            if let fit = s.onlineFit(model.name) {
                detailBlock("本机能不能跑 · 跑起来什么样") {
                    VStack(alignment: .leading, spacing: 6) {
                        FitLine(fit: fit, budgetGB: s.budgetGB)
                        Text(fit.verdict)
                            .font(.system(size: 12))
                            .foregroundStyle(fit.shouldWarn ? T.bad : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(fitBasis(fit))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Divider()
            } else {
                detailBlock("本机能不能跑 · 跑起来什么样") {
                    VStack(alignment: .leading, spacing: 6) {
                        FitUnknownLine(repoSizeGB: model.repoSizeGB)
                        Text("名字里没有参数量；仓库给的总字节数是所有量化版本之和，不能当成单个模型的体积。点「下载」列出文件后，有了真实体积就能判断内存装不装得下。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Divider()
            }

            if s.detailLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在加载模型详情…").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else if let d = s.modelDetail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // 一句话简介
                        if !d.oneLineSummary.isEmpty {
                            detailBlock("这是什么") {
                                Text(d.oneLineSummary).font(.system(size: 13))
                            }
                        }
                        // 组织 / 作者（怎么来的）
                        if !d.organization.isEmpty {
                            detailBlock("发布组织") {
                                Text(d.organization).font(.system(size: 13))
                            }
                        }
                        // 架构
                        if !d.architectures.isEmpty {
                            detailBlock("模型架构") {
                                Text(d.architectures.joined(separator: " · ")).font(.system(size: 13))
                            }
                        }
                        // 能力任务
                        if !d.tasks.isEmpty {
                            detailBlock("能力任务") {
                                HStack(spacing: 6) {
                                    ForEach(d.tasks, id: \.self) { t in
                                        Badge(text: t, color: T.accent)
                                    }
                                }
                            }
                        }
                        // 相关论文
                        if !d.arxivIds.isEmpty {
                            detailBlock("相关论文") {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(d.arxivIds, id: \.self) { aid in
                                        if let u = URL(string: "https://arxiv.org/abs/\(aid)") {
                                            Button {
                                                NSWorkspace.shared.open(u)
                                            } label: {
                                                Label("arXiv:\(aid)", systemImage: "doc.text")
                                                    .font(.system(size: 12))
                                            }
                                            .buttonStyle(.plain)
                                            .foregroundStyle(T.accent)
                                        }
                                    }
                                }
                            }
                        }
                        // README 摘要
                        if !d.readmeSummary.isEmpty {
                            detailBlock("模型介绍（README 摘要）") {
                                Text(d.readmeSummary)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.primary.opacity(0.9))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        // 数据
                        HStack(spacing: 14) {
                            Label("\(d.downloads) 下载", systemImage: "arrow.down.circle")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                            if d.stars > 0 {
                                Label("\(d.stars)", systemImage: "star.fill")
                                    .font(.system(size: 12)).foregroundStyle(T.warn)
                            }
                            Badge(text: d.license, color: .secondary)
                        }
                    }
                    .padding(.bottom, 8)
                }
            } else {
                Text("加载失败，点「在网页查看」打开模型主页。")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 200)
            }

            // 底部操作
            HStack {
                Button("下载此模型") { s.listMSFiles(model); dismiss() }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                Spacer()
                if let u = model.pageURL {
                    Button("在网页查看") { NSWorkspace.shared.open(u) }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            }
        }
        .padding(18)
        .frame(width: 560, height: 520)
    }

    func detailBlock(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    /// 适配结论的依据，写清「数字是怎么来的」，方便核对。
    func fitBasis(_ f: OnlineFit) -> String {
        if f.specUnknown {
            let shard = f.shards > 1 ? "，\(f.shards) 个分片合计" : ""
            return "依据：只有真实文件体积 \(String(format: "%.1f", f.weightGB)) GB\(shard)，"
                + "加运行时开销约 1.6 GB；名字里没有参数量，所以既没算 KV cache，也没估速度。"
                + "本机可用 \(String(format: "%.0f", s.budgetGB)) GB。"
        }
        let moe = f.activeB < f.paramsB * 0.95
            ? "（MoE，每 token 只激活约 \(fmtParams(f.activeB))）"
            : ""
        let src = f.fromCatalog ? "对齐内置清单体积" : "按 0.55×参数量推算 Q4 体积"
        let shard = f.shards > 1 ? "，\(f.shards) 个分片合计" : ""
        return "依据：\(fmtParams(f.paramsB)) 参数\(moe)，权重约 \(String(format: "%.1f", f.weightGB)) GB（\(src)\(shard)）；"
            + "加 KV cache 与运行时共 \(String(format: "%.1f", f.needGB)) GB，本机可用 \(String(format: "%.0f", s.budgetGB)) GB。"
            + "速度按实测带宽 \(s.bandwidth.map { String(format: "%.0f GB/s", $0) } ?? "未知") 推算，实际以下载后实测为准。"
    }

    /// 参数量文案：小于 10B 保留一位小数，避免 0.5B 显示成 0B。
    func fmtParams(_ b: Double) -> String {
        b >= 10 ? String(format: "%.0fB", b) : String(format: "%.1fB", b)
    }
}

/// 魔搭仓库文件列表弹层：列出 .gguf 文件，点选后应用内直下。
struct MSFilesSheet: View {
    @EnvironmentObject var s: AppState
    @Environment(\.dismiss) var dismiss
    let org: String
    let name: String
    let model: MSModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.modelFormat == .ggufOnly ? "选择要下载的 .gguf" : "选择要下载的文件")
                        .font(.system(size: 15, weight: .semibold))
                    Text("\(org)/\(name)").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }.buttonStyle(.bordered).controlSize(.small)
            }

            if s.msFilesLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取文件列表…").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else if s.msFiles.isEmpty {
                Text(s.modelFormat == .ggufOnly
                     ? "该仓库没有 .gguf 文件（可能是 safetensors 原始权重，可切「全部格式」查看）。"
                     : "该仓库没有可用的文件。")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    pairingHeader
                    // 批量加入队列
                    HStack {
                        Text("勾选多个文件可批量排队下载")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        Button("加入队列(\(s.msSelected.count))") { s.enqueueMSSelected() }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(s.msSelected.isEmpty)
                    }
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(s.msFiles) { f in
                                fileRow(f)
                            }
                        }
                    }
                }
            }

            // 下载进度（总进度：跨文件、跨分段聚合）
            if let d = s.msDownloading {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(d.path).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Spacer()
                        Button("暂停") { s.pauseDownload() }
                            .buttonStyle(.bordered).controlSize(.small).tint(T.warn)
                        Button("取消") { s.cancelMSDownload() }
                            .buttonStyle(.bordered).controlSize(.small).tint(T.bad)
                    }
                    ProgressView(value: d.total > 0 ? Double(d.received) / Double(d.total) : 0)
                    HStack {
                        Text(d.total > 0
                             ? "\(fmt(d.received)) / \(fmt(d.total))"
                             : "已下载 \(fmt(d.received))")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        if let sp = s.downloadSpeed, sp.bytesPerSec > 0 {
                            Text("· \(fmtSpeed(sp.bytesPerSec)) · 剩余 \(fmtEta(sp.etaSeconds))")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("多线程 \(s.downloadSegments) 段 · 并行下载")
                            .font(.system(size: 11)).foregroundStyle(T.accent)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(18)
        .frame(width: 560, height: 460)
    }

    func fmtSpeed(_ b: Double) -> String {
        if b >= 1_048_576 { return String(format: "%.1f MB/s", b / 1_048_576) }
        return String(format: "%.0f KB/s", b / 1024)
    }

    func fmtEta(_ s: Double) -> String {
        if s >= 3600 { return String(format: "%.1f 小时", s / 3600) }
        if s >= 60 { return String(format: "%.0f 分钟", s / 60) }
        return String(format: "%.0f 秒", s)
    }

    /// 配对关系说明：明确告诉用户「哪个投影器配哪个主模型」，一眼看清多模态两件套。
    var pairingHeader: some View {
        let projs = s.msFiles.filter { $0.isProjector && !$0.isAux }
        let mains = s.msFiles.filter { !$0.isProjector && !$0.isAux }
        var lines: [String] = []
        if !mains.isEmpty && !projs.isEmpty {
            let main = mains.max(by: { $0.size < $1.size })
            let pj = projs.min(by: { $0.size < $1.size })
            if let m = main, let p = pj {
                lines.append("配对关系：投影器「\(lastComp(p.path))」↔ 主模型「\(lastComp(m.path))」")
            }
        }
        if projs.isEmpty {
            lines.append("本仓库只有主模型（纯文本 / 视觉模型缺投影器）")
        } else if mains.isEmpty {
            lines.append("本仓库只有投影器，缺主模型，无法单独使用")
        }
        if lines.isEmpty {
            lines.append("多模态模型需要「主模型 + 投影器」两件套，点任一个会自动配对下载。")
        }
        // 量化版本推荐：同基座多版本时，提示最均衡的那一个
        let mainPaths = s.msFiles.filter { !$0.isAux && $0.isGGUF && !$0.isProjector }.map { $0.path }
        if mainPaths.count > 1, let rec = ModelNameDecoder.recommendedFileName(mainPaths) {
            lines.append("推荐版本：\(rec)（质量与体积最均衡）")
        }
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(lines, id: \.self) { t in
                HStack(spacing: 6) {
                    Image(systemName: "link").font(.system(size: 11)).foregroundStyle(T.accent)
                    Text(t).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(T.accent.opacity(0.08)))
    }

    func lastComp(_ p: String) -> String {
        (p as NSString).lastPathComponent
    }

    func fileRow(_ f: MSFile) -> some View {
        HStack(spacing: 10) {
            // 多选勾选框（辅助文件不可选）
            if !f.isAux && f.isGGUF {
                Button {
                    if s.msSelected.contains(f.path) { s.msSelected.remove(f.path) }
                    else { s.msSelected.insert(f.path) }
                } label: {
                    Image(systemName: s.msSelected.contains(f.path) ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(s.msSelected.contains(f.path) ? T.accent : Color.secondary)
                }
                .buttonStyle(.plain)
                .help("勾选加入批量下载队列")
            } else {
                Image(systemName: "circle.dashed").font(.system(size: 16)).foregroundStyle(.secondary.opacity(0.5))
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(f.path).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if f.isAux {
                        Badge(text: "辅助文件", color: .secondary)
                    } else if !f.isGGUF {
                        Badge(text: "原始权重", color: .secondary)
                    } else if f.isProjector {
                        Badge(text: "投影器", color: T.warn)
                    } else {
                        Badge(text: "主模型", color: T.good)
                    }
                    if f.isGGUF && !f.isAux && !f.isProjector && isRecommendedMS(f) {
                        Badge(text: "推荐", color: T.warn)
                    }
                }
                Text(f.sizeGB).font(.system(size: 12)).foregroundStyle(.secondary)
                // 文件名术语解读（量化/精度/能力，hover 看解释）
                NameDecodeLine(name: f.path)
                // 本机适配 + 性能（体积取真实文件大小；分片自动合并各片）
                if f.isGGUF && !f.isAux,
                   let fit = s.onlineFit(f.path,
                                         siblings: s.msFiles.map {
                                             ($0.path, Double($0.size) / 1_073_741_824.0)
                                         }) {
                    FitLine(fit: fit, budgetGB: s.budgetGB)
                    if fit.shouldWarn { FitWarnBar(fit: fit) }
                } else if f.isGGUF && !f.isAux {
                    FitUnknownLine(reason: "拿不到这个文件的体积")
                }
                // 配对提示：点这个文件会带上谁（辅助文件无配对，直接提示不可下载）
                if f.isAux {
                    Text("校准/分词辅助文件，无需下载").font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if !f.isGGUF {
                    Text("原始权重（safetensors 等），需转换后才能导入").font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let hint = pairHint(f) {
                    Text(hint).font(.system(size: 11)).foregroundStyle(T.accent.opacity(0.8))
                        .lineLimit(1)
                }
            }
            Spacer()
            let isThis = s.msFileProgress[f.path] != nil
            if f.isAux || !f.isGGUF {
                // 辅助文件/原始权重不提供下载
            } else if isThis {
                // 该文件正在下载：显示其细分进度（含多线程分段的累计）
                VStack(alignment: .trailing, spacing: 2) {
                    ProgressView().controlSize(.small)
                    if let p = s.msFileProgress[f.path], p.total > 0 {
                        Text("\(pct(p.received, p.total))%")
                            .font(.system(size: 10, design: .rounded)).foregroundStyle(.secondary)
                    }
                }
            } else {
                Button("下载") { s.downloadMSFile(f) }
                    .buttonStyle(.bordered).controlSize(.small)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }

    /// 该文件是否是「推荐版本」（同基座多量化版本里质量与体积最均衡的那个）。
    func isRecommendedMS(_ f: MSFile) -> Bool {
        let mains = s.msFiles.filter { !$0.isAux && $0.isGGUF && !$0.isProjector }
        guard mains.count > 1,
              let rec = ModelNameDecoder.recommendedFileName(mains.map { $0.path }) else { return false }
        return (f.path as NSString).lastPathComponent == rec
    }

    func pct(_ r: Int64, _ t: Int64) -> String {
        guard t > 0 else { return "0" }
        return String(format: "%.0f", Double(r) / Double(t) * 100)
    }

    /// 点这个文件会配对的另一半是谁，直接标在文件行里。
    func pairHint(_ f: MSFile) -> String? {
        let projs = s.msFiles.filter { $0.isProjector && !$0.isAux }
        let mains = s.msFiles.filter { !$0.isProjector && !$0.isAux }
        if f.isProjector {
            guard let m = mains.max(by: { $0.size < $1.size }) else { return "缺主模型，无法单独使用" }
            return "下载时将配主模型：\(lastComp(m.path))"
        } else {
            guard let p = projs.min(by: { $0.size < $1.size }) else { return nil }
            return "下载时将配投影器：\(lastComp(p.path))"
        }
    }

    func fmt(_ b: Int64) -> String {
        if b >= 1_073_741_824 { return String(format: "%.2f GB", Double(b) / 1_073_741_824.0) }
        if b >= 1_048_576 { return String(format: "%.1f MB", Double(b) / 1_048_576.0) }
        return "\(b) B"
    }
}

/// HuggingFace 仓库文件列表弹层：列出 .gguf 文件，点选后应用内直下（走 hf-mirror）。
struct HFFilesSheet: View {
    @EnvironmentObject var s: AppState
    @Environment(\.dismiss) var dismiss
    let modelId: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.modelFormat == .ggufOnly ? "选择要下载的 .gguf" : "选择要下载的文件")
                        .font(.system(size: 15, weight: .semibold))
                    Text(modelId).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }.buttonStyle(.bordered).controlSize(.small)
            }

            if s.hfFilesLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取文件列表…").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else if s.hfFiles.isEmpty {
                Text(s.modelFormat == .ggufOnly
                     ? "该仓库没有 .gguf 文件（可能是 safetensors 原始权重，可切「全部格式」查看）。"
                     : "该仓库没有可用的文件。")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    pairingHeader
                    HStack {
                        Text("勾选多个文件可批量排队下载")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        Button("加入队列(\(s.hfSelected.count))") { s.enqueueHFSelected() }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(s.hfSelected.isEmpty)
                    }
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(s.hfFiles) { f in
                                fileRow(f)
                            }
                        }
                    }
                }
            }

            if let d = s.hfDownloading {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(d.path).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Spacer()
                        Button("暂停") { s.pauseDownload() }
                            .buttonStyle(.bordered).controlSize(.small).tint(T.warn)
                        Button("取消") { s.cancelHFDownload() }
                            .buttonStyle(.bordered).controlSize(.small).tint(T.bad)
                    }
                    ProgressView(value: d.total > 0 ? Double(d.received) / Double(d.total) : 0)
                    HStack {
                        Text(d.total > 0
                             ? "\(fmt(d.received)) / \(fmt(d.total))"
                             : "已下载 \(fmt(d.received))")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        if let sp = s.downloadSpeed, sp.bytesPerSec > 0 {
                            Text("· \(fmtSpeed(sp.bytesPerSec)) · 剩余 \(fmtEta(sp.etaSeconds))")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("多线程 \(s.downloadSegments) 段 · 并行下载")
                            .font(.system(size: 11)).foregroundStyle(T.accent)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(18)
        .frame(width: 520, height: 420)
    }

    func fmtSpeed(_ b: Double) -> String {
        if b >= 1_048_576 { return String(format: "%.1f MB/s", b / 1_048_576) }
        return String(format: "%.0f KB/s", b / 1024)
    }

    func fmtEta(_ s: Double) -> String {
        if s >= 3600 { return String(format: "%.1f 小时", s / 3600) }
        if s >= 60 { return String(format: "%.0f 分钟", s / 60) }
        return String(format: "%.0f 秒", s)
    }

    /// 配对关系说明：与魔搭版一致，明确「投影器 ↔ 主模型」的配对关系。
    var pairingHeader: some View {
        let projs = s.hfFiles.filter { $0.isProjector && !$0.isAux }
        let mains = s.hfFiles.filter { !$0.isProjector && !$0.isAux }
        var lines: [String] = []
        if !mains.isEmpty && !projs.isEmpty {
            let main = mains.max(by: { $0.size < $1.size })
            let pj = projs.min(by: { $0.size < $1.size })
            if let m = main, let p = pj {
                lines.append("配对关系：投影器「\(lastComp(p.path))」↔ 主模型「\(lastComp(m.path))」")
            }
        }
        if projs.isEmpty {
            lines.append("本仓库只有主模型（纯文本 / 视觉模型缺投影器）")
        } else if mains.isEmpty {
            lines.append("本仓库只有投影器，缺主模型，无法单独使用")
        }
        if lines.isEmpty {
            lines.append("多模态模型需要「主模型 + 投影器」两件套，点任一个会自动配对下载。")
        }
        // 量化版本推荐：同基座多版本时，提示最均衡的那一个
        let mainPaths = s.hfFiles.filter { !$0.isAux && $0.isGGUF && !$0.isProjector }.map { $0.path }
        if mainPaths.count > 1, let rec = ModelNameDecoder.recommendedFileName(mainPaths) {
            lines.append("推荐版本：\(rec)（质量与体积最均衡）")
        }
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(lines, id: \.self) { t in
                HStack(spacing: 6) {
                    Image(systemName: "link").font(.system(size: 11)).foregroundStyle(T.accent)
                    Text(t).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(T.accent.opacity(0.08)))
    }

    func lastComp(_ p: String) -> String {
        (p as NSString).lastPathComponent
    }

    func fileRow(_ f: HFFile) -> some View {
        HStack(spacing: 10) {
            if !f.isAux && f.isGGUF {
                Button {
                    if s.hfSelected.contains(f.path) { s.hfSelected.remove(f.path) }
                    else { s.hfSelected.insert(f.path) }
                } label: {
                    Image(systemName: s.hfSelected.contains(f.path) ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(s.hfSelected.contains(f.path) ? T.accent : Color.secondary)
                }
                .buttonStyle(.plain)
                .help("勾选加入批量下载队列")
            } else {
                Image(systemName: "circle.dashed").font(.system(size: 16)).foregroundStyle(.secondary.opacity(0.5))
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(f.path).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if f.isAux {
                        Badge(text: "辅助文件", color: .secondary)
                    } else if !f.isGGUF {
                        Badge(text: "原始权重", color: .secondary)
                    } else if f.isProjector {
                        Badge(text: "投影器", color: T.warn)
                    } else {
                        Badge(text: "主模型", color: T.good)
                    }
                    if f.isGGUF && !f.isAux && !f.isProjector && isRecommendedHF(f) {
                        Badge(text: "推荐", color: T.warn)
                    }
                }
                Text(f.sizeGB).font(.system(size: 12)).foregroundStyle(.secondary)
                // 文件名术语解读（量化/精度/能力，hover 看解释）
                NameDecodeLine(name: f.path)
                // 本机适配 + 性能（体积取真实文件大小；分片自动合并各片）
                if f.isGGUF && !f.isAux,
                   let fit = s.onlineFit(f.path,
                                         siblings: s.hfFiles.map {
                                             ($0.path, Double($0.size) / 1_073_741_824.0)
                                         }) {
                    FitLine(fit: fit, budgetGB: s.budgetGB)
                    if fit.shouldWarn { FitWarnBar(fit: fit) }
                } else if f.isGGUF && !f.isAux {
                    FitUnknownLine(reason: "拿不到这个文件的体积")
                }
                if f.isAux {
                    Text("校准/分词辅助文件，无需下载").font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if !f.isGGUF {
                    Text("原始权重（safetensors 等），需转换后才能导入").font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let hint = pairHint(f) {
                    Text(hint).font(.system(size: 11)).foregroundStyle(T.accent.opacity(0.8))
                        .lineLimit(1)
                }
            }
            Spacer()
            let isThis = s.hfFileProgress[f.path] != nil
            if f.isAux || !f.isGGUF {
                // 辅助文件/原始权重不提供下载
            } else if isThis {
                VStack(alignment: .trailing, spacing: 2) {
                    ProgressView().controlSize(.small)
                    if let p = s.hfFileProgress[f.path], p.total > 0 {
                        Text("\(pct(p.received, p.total))%")
                            .font(.system(size: 10, design: .rounded)).foregroundStyle(.secondary)
                    }
                }
            } else {
                Button("下载") { s.downloadHFFile(f) }
                    .buttonStyle(.bordered).controlSize(.small)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }

    /// 该文件是否是「推荐版本」（同基座多量化版本里质量与体积最均衡的那个）。
    func isRecommendedHF(_ f: HFFile) -> Bool {
        let mains = s.hfFiles.filter { !$0.isAux && $0.isGGUF && !$0.isProjector }
        guard mains.count > 1,
              let rec = ModelNameDecoder.recommendedFileName(mains.map { $0.path }) else { return false }
        return (f.path as NSString).lastPathComponent == rec
    }

    func pct(_ r: Int64, _ t: Int64) -> String {
        guard t > 0 else { return "0" }
        return String(format: "%.0f", Double(r) / Double(t) * 100)
    }

    /// 点这个文件会配对的另一半是谁。
    func pairHint(_ f: HFFile) -> String? {
        let projs = s.hfFiles.filter { $0.isProjector && !$0.isAux }
        let mains = s.hfFiles.filter { !$0.isProjector && !$0.isAux }
        if f.isProjector {
            guard let m = mains.max(by: { $0.size < $1.size }) else { return "缺主模型，无法单独使用" }
            return "下载时将配主模型：\(lastComp(m.path))"
        } else {
            guard let p = projs.min(by: { $0.size < $1.size }) else { return nil }
            return "下载时将配投影器：\(lastComp(p.path))"
        }
    }

    func fmt(_ b: Int64) -> String {
        if b >= 1_073_741_824 { return String(format: "%.2f GB", Double(b) / 1_073_741_824.0) }
        if b >= 1_048_576 { return String(format: "%.1f MB", Double(b) / 1_048_576.0) }
        return "\(b) B"
    }
}

// MARK: - 导入 GGUF

/// 拖放接收。离屏渲染时 SwiftUI 的拖放目标整块被画成黄色占位，
/// 截图里像是页面坏了，所以截图模式直接不挂这个 modifier。
struct DropGGUF: ViewModifier {
    let enabled: Bool
    @Binding var targeted: Bool
    let onPaths: ([String]) -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                var paths: [String] = []
                let g = DispatchGroup()
                for p in providers {
                    g.enter()
                    _ = p.loadObject(ofClass: URL.self) { url, _ in
                        if let u = url { paths.append(u.path) }
                        g.leave()
                    }
                }
                g.notify(queue: .main) { onPaths(paths) }
                return true
            }
        } else {
            content
        }
    }
}

/// 把图片拖到对话输入框上即可加图。文件走 URL 读取，浏览器/截图直接拖的
/// 走 image 数据；统一交给 AppState 转 PNG。截图模式不挂，避免离屏渲染出黄块。
struct DropImages: ViewModifier {
    let enabled: Bool
    let onData: ([Data]) -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
                let g = DispatchGroup()
                let lock = NSLock()
                var out: [Data] = []
                for p in providers {
                    if p.canLoadObject(ofClass: URL.self) {
                        g.enter()
                        _ = p.loadObject(ofClass: URL.self) { url, _ in
                            if let u = url, let d = try? Data(contentsOf: u) {
                                lock.lock(); out.append(d); lock.unlock()
                            }
                            g.leave()
                        }
                    } else if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                        g.enter()
                        p.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { d, _ in
                            if let d {
                                lock.lock(); out.append(d); lock.unlock()
                            }
                            g.leave()
                        }
                    }
                }
                g.notify(queue: .main) { if !out.isEmpty { onData(out) } }
                return true
            }
        } else {
            content
        }
    }
}

struct GGUFView: View {
    @EnvironmentObject var s: AppState

    var body: some View {
        let total = s.imports.reduce(0.0) { $0 + $1.bundle.main.fileGB }
        return VStack(alignment: .leading, spacing: 12) {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(s.dragged ? T.accent : Color.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("把 .gguf 拖到这里")
                            .font(.system(size: 13, weight: .semibold))
                        Text("只选主模型即可。同目录的分片和 mmproj 投影器会自动配对。")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        s.pickGGUF()
                    } label: {
                        Label("选择文件", systemImage: "plus").font(.system(size: 13))
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    Button("选择目录") { s.pickGGUFFolder() }
                        .buttonStyle(.bordered).controlSize(.small)
                }
                .padding(.vertical, 12).padding(.horizontal, 4)
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                        .foregroundStyle(s.dragged ? T.accent : T.line)
                        .padding(-6)
                )
                .modifier(DropGGUF(enabled: !s.snapshot, targeted: $s.dragged) { paths in
                    s.loadGGUF(paths: paths)
                })
            }

            if !s.imports.isEmpty {
                HStack(spacing: 8) {
                    Text("队列 \(s.imports.count) 个模型 · 合计 \(String(format: "%.1f", total)) GB")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    if s.busy == nil {
                        Button("全部注册") { s.register([]) }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                            .disabled(!s.imports.contains { $0.status == .idle })
                    } else {
                        Text(s.busy ?? "").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Button("清空") { s.clearImports() }
                        .buttonStyle(.bordered).controlSize(.small)
                }

                ForEach(s.imports) { item in
                    BundleCard(item: item)
                }
            } else {
                Card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("什么情况下需要多个文件").font(.system(size: 13, weight: .medium))
                        Text("纯文本模型一个 GGUF 就够，分词器、词表、对话模板都写在文件里。")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        Text("视觉模型还需要同目录的 mmproj-*.gguf，否则只能当纯文本用。")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        Text("被切成多片的模型，所有分片放在同一目录即可，注册时指向第一片。")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        Text("向量模型（bge-m3 等）是独立模型，供知识库检索，不能当对话模型。")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }

            if !s.log.isEmpty {
                SectionHead(title: "注册输出", sub: "")
                ScrollView {
                    Text(s.log)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled).padding(10)
                }
                .frame(height: 120)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
            }
        }
    }
}

struct BundleCard: View {
    @EnvironmentObject var s: AppState
    let item: ImportItem

    var body: some View {
        let b = item.bundle
        let m = b.main
        let isEmbed = m.arch.lowercased().contains("bert") || m.arch.lowercased().contains("embed")
        let blocked = AppState.blockReason(item, ollamaReady: s.ollamaPath != nil)
        let taken = s.nameTaken(item.name)

        return Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TextField("模型名", text: Binding(
                        get: { item.name },
                        set: { s.renameImport(id: item.id, to: $0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, design: .monospaced))
                    .frame(width: 240)
                    .disabled(item.status == .running)

                    if taken {
                        Badge(text: "同名已存在，注册会覆盖", color: T.warn)
                    }
                    if let p = OllamaName.problem(item.name) {
                        Text(p).font(.system(size: 11)).foregroundStyle(T.bad)
                    } else if !taken {
                        Text("ollama run \(item.name)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    statusBadge
                }

                HStack(spacing: 6) {
                    check(shardOK, "分片 \(b.shards.count)/\(max(1, m.splitCount))")
                    check(b.projector != nil, b.suspectVision ? "投影器" : "投影器")
                    check(m.hasChatTemplate, "对话模板")
                    check(m.quant != "未知" && !m.quant.isEmpty, m.quant)
                    check(!m.paramsEstimated, m.paramsEstimated ? "参数量(估)" : "参数量")
                    check(!isEmbed, isEmbed ? "向量模型" : "对话模型")
                    Spacer()
                }

                HStack(spacing: 20) {
                    metaKV("参数", m.paramsEstimated ? String(format: "≈%.1f B", m.paramsB) : String(format: "%.1f B", m.paramsB))
                    metaKV("体积", String(format: "%.1f GB", m.fileGB))
                    metaKV("原生上下文", m.contextLength > 0 ? "\(m.contextLength)" : "未知")
                    metaKV("层数", m.blockCount > 0 ? "\(m.blockCount)" : "—")
                    metaKV("每 1K KV", String(format: "%.3f GB", m.kv1k))
                    metaKV("架构", m.arch)
                }

                // 注册后自动试跑的结果（注册成功 ≠ 加载得起来）
                if let note = s.verifyNote[item.name] {
                    Text(note).font(.system(size: 12))
                        .foregroundStyle(note.hasPrefix("✓") ? T.good
                                         : (note.hasPrefix("✗") ? T.bad : .secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let why = blocked {
                    Text(why).font(.system(size: 12)).foregroundStyle(T.bad)
                        .fixedSize(horizontal: false, vertical: true)
                } else if b.missingProjector {
                    // 有具体原因（例如投影维度不匹配被主动挡掉）时说清楚，不要只说「没找到」
                    Text(b.projectorNote ?? "看着像视觉模型，但同目录没有 mmproj。注册后只能处理文本。")
                        .font(.system(size: 12)).foregroundStyle(T.warn)
                } else if isEmbed {
                    Text("向量模型：注册后用 /api/embed 调用，不参与对话。")
                        .font(.system(size: 12)).foregroundStyle(T.accent)
                }

                HStack(spacing: 8) {
                    Button(item.status == .running ? "注册中…" : "注册进 Ollama") {
                        s.register([item.id])
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(blocked != nil || item.status == .running || s.busy != nil)

                    Button("在 Finder 中显示") {
                        NSWorkspace.shared.selectFile(m.path, inFileViewerRootedAtPath: "")
                    }
                    .buttonStyle(.bordered).controlSize(.small)

                    Button("移出队列") { s.removeImport(id: item.id) }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(item.status == .running)

                    Spacer()
                    Text(m.path).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
        }
    }

    var shardOK: Bool { bundle.main.splitCount <= 1 || bundle.shards.count >= bundle.main.splitCount }
    var bundle: ModelBundle { item.bundle }

    @ViewBuilder var statusBadge: some View {
        switch item.status {
        case .idle:
            Badge(text: "待注册", color: .secondary)
        case .running:
            Badge(text: "注册中", color: T.accent)
        case .ok(let n):
            Badge(text: "已注册 · \(n)", color: T.good)
        case .failed(let why):
            Badge(text: why, color: T.bad)
        }
    }

    func check(_ ok: Bool, _ label: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 10))
                .foregroundStyle(ok ? T.good : T.warn)
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 7).padding(.vertical, 2.5)
        .background(Capsule().fill(Color.primary.opacity(0.04)))
        .overlay(Capsule().strokeBorder(T.line, lineWidth: 0.5))
    }

    func metaKV(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(v).font(.system(size: 13, weight: .medium, design: .rounded))
        }
    }
}

// MARK: - 对话

struct ChatView: View {
    @EnvironmentObject var s: AppState
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Card(pad: 10) {
                HStack(spacing: 8) {
                    // 后端：Ollama 原生 或 任意 OpenAI 兼容服务（oMLX / vLLM / LM Studio）
                    Picker("", selection: $s.activeBackendID) {
                        ForEach(s.backends) { e in
                            Text(e.label).tag(e.id)
                        }
                    }
                    .labelsHidden().frame(width: 120).controlSize(.small)
                    .help("推理后端。Ollama 走 /api/*，oMLX 等走 /v1/*")

                    Picker("", selection: $s.chatModel) {
                        Text("选择模型").tag("")
                        ForEach(s.chatModels) { m in
                            Text(s.modelLabel(m)).tag(m.name)
                        }
                    }
                    .labelsHidden().frame(width: 260).controlSize(.small)

                    // 选模型时就能看到它能不能看图，不必等发了图才发现
                    if !s.chatModel.isEmpty {
                        let k = s.modelKind(s.chatModel)
                        if k != .unknown {
                            Badge(text: k.label, color: k == .vision ? T.good : (k == .embed ? .secondary : T.accent))
                        }
                    }

                    Picker("", selection: $s.chatCtx) {
                        ForEach([4096, 8192, 16384, 32768], id: \.self) { v in
                            Text("\(v / 1024)K 上下文").tag(v)
                        }
                    }
                    .labelsHidden().frame(width: 120).controlSize(.small)

                    if let b = s.benchmarks[s.chatModel], b > 0 {
                        Text(String(format: "上次实测 %.1f tok/s", b))
                            .font(.system(size: 12)).foregroundStyle(T.good)
                    }
                    Spacer()
                    if s.chatBusy {
                        Button("停止") { s.stopChat() }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                    Button("清空") { s.clearChat() }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(s.chat.isEmpty)
                        .help("丢弃当前会话（消息与列表里的这条记录一起删）")
                }

                // 会话行。放在第二行而不是塞进上面那排：上面已经是后端/模型/上下文三条
                // 选择器，再加一条会挤到折行；而会话是"翻旧的"低频动作，独立一行更清楚。
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    if !s.chatSessions.isEmpty {
                        SearchBox(placeholder: "搜会话", text: $s.chatQuery, width: 132)
                            .help("按标题过滤。会话攒到十几条之后，下拉里靠肉眼翻不现实")
                    }
                    if s.snapshot {
                        Text(currentChatTitle).font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: 200, alignment: .leading)
                    } else {
                        Picker("", selection: chatPickBinding) {
                            Text("新会话").tag("")
                            ForEach(s.filteredChatSessions) { m in
                                Text(m.title).tag(m.id)
                            }
                        }
                        .labelsHidden().frame(width: 200).controlSize(.small)
                        .help("切换会话。历史存在 ~/Library/Application Support/MindModel/chat")
                    }
                    Button("新建") { s.newChat() }
                        .buttonStyle(.bordered).controlSize(.small)
                    Button("重命名") {
                        s.chatRenameTarget = s.chatSessionID
                        s.chatRenameDraft = currentChatTitle
                        s.renamingChat = true
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(s.chatSessionID.isEmpty)
                    Button("删除") {
                        s.deletingChat = s.chatSessionID
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .tint(T.bad)
                    .disabled(s.chatSessionID.isEmpty)
                    Button("导出") { s.exportCurrentChat() }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(s.chatSessionID.isEmpty)
                        .help("导出为 Markdown + img/ 目录，落在桌面")
                    Button("全部") { s.exportAllChats() }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(s.chatSessions.isEmpty)
                        .help("把全部会话各导成一个子目录（Markdown + img/），落在桌面")
                    Spacer()
                    if s.chatSessions.count > 0 {
                        // 有搜索词时给出「命中/总数」，否则只给总数
                        Text(s.chatQuery.trimmingCharacters(in: .whitespaces).isEmpty
                             ? "\(s.chatSessions.count) 个会话"
                             : "命中 \(s.chatHitCount)/\(s.chatSessions.count) 个会话")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }

                // 孤儿目录提示条：只在真的存在时出现。
                // 图片是外置文件，会话记录被删掉后没人指着它们，会一直占着盘。
                if !s.chatUsage.orphanIDs.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 11)).foregroundStyle(T.warn)
                        Text("\(s.chatUsage.orphanIDs.count) 个图片目录已找不到对应会话，占 \(s.chatUsage.orphanText)")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Button("清理") { s.reclaimChatOrphans() }
                            .buttonStyle(.bordered).controlSize(.small)
                            .help("移入废纸篓，可从废纸篓恢复")
                        Spacer()
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(T.warn.opacity(0.10)))
                }
            }

            if s.chatModels.isEmpty {
                Card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("还没有可对话的模型").font(.system(size: 13, weight: .medium))
                        Text("到「模型推荐」拉一个，或到「导入 GGUF」把本地的 .gguf 注册进来。导入的模型同样出现在这里，不受内置清单限制。")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else if s.chat.isEmpty {
                Card { hint }
            } else if s.snapshot {
                // ScrollView 在 ImageRenderer 里不出内容，截图核对时消息区会整块空白。
                // 快照走这个分支：直接铺最近几条，行为确定。
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(s.chat.suffix(4))) { m in bubble(m) }
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(s.chat) { m in
                                bubble(m).id(m.id)
                            }
                            if s.chatBusy && s.chat.last?.text.isEmpty == true {
                                // 思考型模型前几秒正文是空的，此时显示「正在生成…」
                                // 会让人以为卡住了。把思考通道的内容露出来。
                                if s.chatThinking.isEmpty {
                                    Text("正在生成…").font(.system(size: 12)).foregroundStyle(.secondary)
                                } else {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("正在思考")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(T.accent)
                                        Text(s.chatThinking)
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(6)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.secondary.opacity(0.07))
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                    }
                    .frame(height: 400)
                    .onChange(of: s.chat.count) { _, _ in
                        if let last = s.chat.last { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last.id, anchor: .bottom) } }
                    }
                    .onChange(of: s.chat.last?.text) { _, _ in
                        if let last = s.chat.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }

            if let e = s.chatError {
                Text(e).font(.system(size: 12)).foregroundStyle(T.bad)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Card(pad: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    if !s.pendingImages.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array(s.pendingImages.enumerated()), id: \.offset) { _, b64 in
                                if let img = thumb(b64) {
                                    Image(nsImage: img).resizable().frame(width: 40, height: 40)
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                }
                            }
                            Text("\(s.pendingImages.count) 张待发送")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                            Button("清掉") { s.pendingImages.removeAll() }
                                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(T.accent)
                        }
                    }
                    if s.snapshot {
                        // 离屏渲染画不了输入控件，换成等高的静态提示
                        HStack {
                            Text(s.chatInput.isEmpty ? "输入内容，⌘↩ 发送；可拖入图片或用「粘贴」" : s.chatInput)
                                .font(.system(size: 14))
                                .foregroundStyle(s.chatInput.isEmpty ? Color.secondary : .primary)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 4)
                        .frame(height: 26, alignment: .top)
                    } else {
                        TextField("输入内容，⌘↩ 发送；可拖入图片或用「粘贴」", text: $s.chatInput, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(.system(size: 14))
                            .lineLimit(1...4)
                            .focused($inputFocused)
                            .padding(.vertical, 4)
                    }
                    // 想画图时提前说清能力边界，别等发出去才看到模型自己编「调用失败」
                    if ChatIntent.looksLikeImageGen(s.chatInput) {
                        Text("这个模型只能看图、不能画图（Ollama 只跑文本与视觉理解，没有文生图）。要出图请用 ComfyUI / 即梦 / Midjourney，我可以先帮你写好提示词。")
                            .font(.system(size: 11)).foregroundStyle(T.warn)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        Button {
                            s.attachImages()
                        } label: {
                            Label("图片", systemImage: "photo").font(.system(size: 12))
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        .help("从文件选图（PNG/JPEG/HEIC/WebP）")

                        Button {
                            s.pasteImages()
                        } label: {
                            Label("粘贴", systemImage: "doc.on.clipboard").font(.system(size: 12))
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        .help("把剪贴板里的截图或图片加进来（⌘C 之后点这里）")

                        if !s.pendingImages.isEmpty, s.modelKind(s.chatModel) == .text {
                            Text("当前模型是纯文本，图片不会被理解")
                                .font(.system(size: 11)).foregroundStyle(T.bad)
                        }

                        Spacer()
                        Text("本地推理，内容不出本机").font(.system(size: 11)).foregroundStyle(.secondary)
                        Button(s.chatBusy ? "生成中…" : "发送") { s.sendChat() }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(s.chatBusy || s.chatModel.isEmpty
                                      || (s.chatInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                          && s.pendingImages.isEmpty))
                    }
                }
            }
            // 直接把图片文件拖到输入框上也能加图（截图模式不挂，避免离屏渲染出黄块）
            .modifier(DropImages(enabled: !s.snapshot) { list in
                s.addImageData(list)
            })
        }
        .onAppear {
            // 没扫过盘就拿不到 manifest，能力徽章会退化成「未知」
            if s.disk.scannedAt == nil { s.scanDisk() }
            if s.chatModel.isEmpty { s.chatModel = s.chatModels.first?.name ?? "" }
        }
        .alert("重命名会话", isPresented: $s.renamingChat) {
            TextField("会话名", text: $s.chatRenameDraft)
            Button("取消", role: .cancel) {}
            Button("保存") { s.renameChat(s.chatRenameTarget, to: s.chatRenameDraft) }
        } message: {
            Text("只改显示名，消息内容不受影响。")
        }
        .alert("删除这个会话？", isPresented: deletingBinding) {
            Button("取消", role: .cancel) { s.deletingChat = "" }
            Button("删除", role: .destructive) {
                if !s.deletingChat.isEmpty { s.deleteChat(s.deletingChat) }
                s.deletingChat = ""
            }
        } message: {
            Text("会话文件与它的图片会移入废纸篓，可从废纸篓恢复。")
        }
        // 孤儿图片目录的回收：和模型那边的无主数据块同一个规矩——
        // 先给数目与体积，移入废纸篓而不是直接抹掉。
        .alert("确认回收这些图片目录？", isPresented: $s.confirmReclaimChat) {
            Button("取消", role: .cancel) { }
            Button("移入废纸篓", role: .destructive) { s.performReclaimChatOrphans() }
        } message: {
            Text("将把 \(s.chatUsage.orphanIDs.count) 个找不到对应会话的图片目录（约 \(s.chatUsage.orphanText)）移入废纸篓，可从废纸篓恢复。")
        }
    }

    /// 会话标题：当前会话从索引里取，草稿态回落到「新会话」。
    private var currentChatTitle: String {
        s.chatSessions.first { $0.id == s.chatSessionID }?.title ?? "新会话"
    }

    /// 空 id 表示草稿会话，选中它就是「新建」，不能走 openChat（那里会去读文件）。
    private var chatPickBinding: Binding<String> {
        Binding(
            get: { s.chatSessionID },
            set: { v in
                if v.isEmpty { s.newChat() } else { s.openChat(v) }
            }
        )
    }

    private var deletingBinding: Binding<Bool> {
        Binding(
            get: { !s.deletingChat.isEmpty },
            // set 只在系统关闭弹窗时触发；按钮里已各自处理，不能在这里删
            set: { _ in }
        )
    }

    var hint: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("这里直接调用本机 Ollama 跑模型，请求不发到外部。")
                .font(.system(size: 13))
            Text("带图片提问需要视觉模型（模型行会标「视觉」）。导入的 GGUF 注册后也在这里。")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder func bubble(_ m: ChatMsg) -> some View {
        let mine = m.role == "user"
        HStack {
            if mine { Spacer(minLength: 80) }
            VStack(alignment: .leading, spacing: 5) {
                if !m.images.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(Array(m.images.enumerated()), id: \.offset) { _, ref in
                            if let img = thumb(ref) {
                                Image(nsImage: img).resizable().frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                }
                if !m.text.isEmpty {
                    Text(m.text)
                        .font(.system(size: 14))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(mine ? T.accent.opacity(0.16) : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(T.line, lineWidth: 0.5)
            )
            if !mine { Spacer(minLength: 80) }
        }
    }

    func thumb(_ ref: String) -> NSImage? {
        // ref 可能是 `file:img/x.png`（已外置），也可能是老会话的裸 base64
        guard let d = s.chatImageData(ref) else { return nil }
        return NSImage(data: d)
    }
}

// MARK: - 智能体

struct AgentView: View {
    @EnvironmentObject var s: AppState

    /// 没装 dsh 就只给内置引擎，避免出现「选了但跑不起来」的选项。
    private var availableEngines: [AgentEngine] {
        s.dshAvailable == nil ? [AgentEngine.builtin] : AgentEngine.allCases
    }

    /// 精简模式下判为噪音、直接不显示的行。
    ///
    /// 只摘两类：「第 N 轮」纯粹是轮次分隔符（用户看不懂也不需要看懂），
    /// 以及上下文压缩提示（那是 dsh 自己的运维动作，不是任务的进展）。
    /// 思考、工具、结果、答复一律留着——把工具行也藏掉，
    /// 用户就完全不知道它跑了什么、为什么跑这么久。
    private var meaningfulSteps: [AgentStep] {
        s.agentSteps.filter { st in
            if st.kind == .thought && st.title.hasPrefix("第 ") && st.title.hasSuffix(" 轮") { return false }
            if st.title == "压缩上下文" { return false }
            return true
        }
    }

    /// 精简模式默认只露最近 6 条：长任务的早期步骤对「现在进行到哪」没有价值，
    /// 但完全不给回看通道也不行，所以配一个展开按钮。
    private var shownSteps: [AgentStep] {
        guard s.agentCompact else { return s.agentSteps }
        guard !s.agentAllSteps else { return meaningfulSteps }
        let keep = 6
        return meaningfulSteps.count > keep ? Array(meaningfulSteps.suffix(keep)) : meaningfulSteps
    }

    private var hiddenCount: Int {
        max(0, meaningfulSteps.count - shownSteps.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 输入区
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHead(title: "交给模型一件事",
                                sub: "它会自己拆步骤、调用工具、把结果拼成答复。工具在后台执行，每一步都记录在下面。")

                    // 引擎选择。只在装了 dsh 时才出现第二个选项：
                    // 没装却给一个选了就跑不起来的按钮，比不给更糟。
                    HStack(spacing: 8) {
                        Text("引擎").font(.system(size: 12)).foregroundStyle(.secondary)
                        if s.snapshot {
                            // 分段 Picker 是 AppKit 控件，离屏渲染会画成黄色 ⊗，
                            // 截图模式按真实选中态画一个等高的静态替身。
                            HStack(spacing: 0) {
                                ForEach(availableEngines) { e in
                                    Text(e.label)
                                        .font(.system(size: 11, weight: e == s.agentEngine ? .semibold : .regular))
                                        .foregroundStyle(e == s.agentEngine ? Color.white : Color.secondary)
                                        .padding(.horizontal, 12)
                                        .frame(height: 20)
                                        .background(e == s.agentEngine ? T.accent : Color.clear)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(T.line, lineWidth: 0.7))
                        } else {
                            Picker("", selection: $s.agentEngine) {
                                ForEach(availableEngines) { e in
                                    Text(e.label).tag(e)
                                }
                            }
                            .labelsHidden().pickerStyle(.segmented)
                            .frame(width: 280).controlSize(.small)
                            .help(s.agentEngine.hint)
                        }
                        if s.agentEngine == .dsh {
                            if let loc = s.dshAvailable {
                                Badge(text: "dsh \(loc.version)", color: T.good)
                                Text(loc.profile).font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            } else {
                                Badge(text: "未安装", color: T.warn)
                            }
                            if !s.dshStatus.isEmpty {
                                Text(s.dshStatus).font(.system(size: 11))
                                    .foregroundStyle(s.dshStatus == "running" ? T.accent : .secondary)
                            }
                        }
                        Spacer()
                    }

                    Text(s.agentEngine.hint)
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Picker("", selection: $s.agentModel) {
                            Text("选择模型").tag("")
                            ForEach(s.chatModels) { m in
                                Text(s.modelLabel(m)).tag(m.name)
                            }
                        }
                        .labelsHidden().frame(width: 260).controlSize(.small)

                        Text("工作目录").font(.system(size: 12)).foregroundStyle(.secondary)
                        Text(s.snapshot ? "~" : s.agentCwd)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .frame(width: 200, alignment: .leading)
                        Button("改目录") { s.pickAgentCwd() }
                            .buttonStyle(.bordered).controlSize(.small)
                        Spacer()
                    }

                    if s.chatModels.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(T.warn)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("还没有可用的模型，智能体暂时跑不起来。")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("去「在线模型」页拉一个支持工具调用的模型（推荐 qwen2.5:14b / 32b，或 llama3.x），装好后这里会自动出现。")
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(T.warn.opacity(0.08)))
                    }

                    if s.snapshot {
                        HStack {
                            Text(s.agentInput.isEmpty ? "描述要完成的事，例如：在 ~/code 下找出所有用了 TODO 标记的文件" : s.agentInput)
                                .font(.system(size: 14))
                                .foregroundStyle(s.agentInput.isEmpty ? Color.secondary : .primary)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 4).frame(height: 26, alignment: .top)
                    } else {
                        TextField("描述要完成的事，例如：在 ~/code 下找出所有用了 TODO 标记的文件", text: $s.agentInput, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(.system(size: 14))
                            .lineLimit(1...4)
                            .padding(.vertical, 4)
                    }

                    HStack(spacing: 8) {
                        if s.agentEngine == .dsh {
                            // dsh 子进程自带权限与沙箱策略（sdk-minimal 里是
                            // danger-full-access + workspaceRoot=cwd），
                            // 我们不能在它外面再拦一层——拦了它自己也看不见确认框。
                            Image(systemName: "info.circle").font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Text("dsh 自己管权限与沙箱，工作目录即其 workspace 根")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        } else if s.snapshot {
                            HStack(spacing: 6) {
                                Image(systemName: s.agentAllowWrite ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 13))
                                Text("允许写文件和执行命令").font(.system(size: 12))
                            }
                            .foregroundStyle(s.agentAllowWrite ? T.good : .secondary)
                        } else {
                            Toggle("允许写文件和执行命令", isOn: $s.agentAllowWrite)
                                .toggleStyle(.switch).controlSize(.small)
                                .font(.system(size: 12))
                        }
                        Spacer()
                        if s.agentBusy {
                            Button("停止") { s.stopAgent() }
                                .buttonStyle(.bordered).controlSize(.small).tint(T.bad)
                        }
                        Button(s.agentBusy ? "运行中…" : "开始") {
                            s.runAgent(task: s.agentInput)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(s.agentBusy || s.agentModel.isEmpty
                                  || s.agentInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let e = s.agentError {
                        Text(e).font(.system(size: 12)).foregroundStyle(T.bad)
                    }
                    Text(s.agentEngine == .dsh
                         ? "dsh 的权限由它自己的沙箱策略决定，应用不再在中间拦一层——外面拦了，dsh 内部也看不见确认框，只会互相打架。"
                         : "开关关着时，模型要写文件或跑命令会先弹窗问你是否放行；纯读操作（读文件、列目录、搜索）不需要授权。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if s.agentEngine == .dsh, !s.skillLinkNote.isEmpty {
                        HStack(spacing: 5) {
                            Image(systemName: "books.vertical")
                                .font(.system(size: 11))
                            Text(s.skillLinkNote)
                                .font(.system(size: 11, design: .monospaced))
                            Text("· 启动任务时自动挂载，改动在 ~/.workbuddy/skills 里即时生效")
                                .font(.system(size: 11))
                        }
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help("技能目录是每轮任务启动前注入的：文献检索、引用核验、数据分析、写作与审稿回复。")
                    }
                }
            }

            // 任务状态（仅 dsh 引擎有数据时出现）
            if s.agentEngine == .dsh { DSHPanel() }

            // 交付物：本轮真写出来/改过的文件。放在过程之前——
            // 用户关心的是「东西在哪」，过程是次要的。
            if !s.agentArtifacts.isEmpty { DeliveryCard() }

            // 引用核验：只在有 markdown 交付物时出现。
            // 提示词压不住编造——实测它会给真实 arXiv 号安上假标题，所以要有机器闸门。
            if !s.citeCandidates.isEmpty { CiteAuditCard() }

            // 步骤记录
            if s.agentSteps.isEmpty {
                Card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("还没有运行记录").font(.system(size: 14, weight: .medium))
                        Text("可以试：\n· 读 ~/Desktop 下的某个文档并总结\n· 在当前目录找带 TODO 的代码文件\n· 写一个 Python 脚本并跑一遍")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack(spacing: 10) {
                    SectionHead(title: "运行过程",
                                sub: s.agentCompact
                                    ? "只留关键行。切到「详细」看每一步的完整输入输出"
                                    : "模型想什么、调了什么工具、工具回了什么，全在这里")
                    Spacer()
                    if s.agentCompact && hiddenCount > 0 {
                        Button(s.agentAllSteps ? "收起" : "展开其余 \(hiddenCount) 条") {
                            s.agentAllSteps.toggle()
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                    }
                    if s.snapshot {
                        HStack(spacing: 5) {
                            Image(systemName: s.agentCompact ? "checkmark.square.fill" : "square")
                                .font(.system(size: 12))
                            Text("精简").font(.system(size: 12))
                        }
                        .foregroundStyle(s.agentCompact ? T.accent : .secondary)
                    } else {
                        Toggle("精简", isOn: $s.agentCompact)
                            .toggleStyle(.switch).controlSize(.mini)
                            .font(.system(size: 12))
                            .help("精简只显示关键行；关掉则每一步的完整参数与输出都铺开")
                    }
                }
                VStack(alignment: .leading, spacing: s.agentCompact ? 5 : 8) {
                    ForEach(shownSteps) { step in
                        AgentStepRow(step: step,
                                     isSubagent: step.isFromChild(of: s.dshMainSession),
                                     compact: s.agentCompact)
                    }
                }
            }
        }
        .onAppear {
            if s.agentModel.isEmpty, let f = s.chatModels.first { s.agentModel = f.name }
        }
        .alert("允许这个操作吗？", isPresented: confirmBinding) {
            Button("允许", role: .none) { s.resolveConfirm(true) }
            Button("拒绝", role: .cancel) { s.resolveConfirm(false) }
        } message: {
            if let c = s.agentPendingConfirm {
                Text(describe(c))
            } else {
                Text("")
            }
        }
    }

    private var confirmBinding: Binding<Bool> {
        Binding(
            get: { s.agentPendingConfirm != nil },
            // set 只在 alert 被程序化关闭时触发；用户点按钮已通过 resolveConfirm 处理，
            // 这里不做任何覆盖，避免把"允许"误重置为"拒绝"。
            set: { _ in }
        )
    }

    private func describe(_ c: ToolCall) -> String {
        switch c.name {
        case "write_file":
            let p = c.arguments["path"] ?? "?"
            return "模型要写入文件：\(p)\n内容长度 \(c.arguments["content"]?.count ?? 0) 字符。"
        case "run_command":
            return "模型要执行命令：\(c.arguments["command"] ?? "?")\n工作目录：\(c.arguments["cwd"] ?? s.agentCwd)"
        default:
            return "模型要调用工具：\(c.name)"
        }
    }
}

/// dsh 的任务状态面板：计划模式、待办清单、子代理。
///
/// 这三块都能直接从事件流推出来（`plan/mode`、`todo/write`、`subagent.*`），
/// 不需要额外请求。刻意不放进步骤流里——清单每次整表替换，混进对话会刷屏。
struct DSHPanel: View {
    @EnvironmentObject var s: AppState

    private var hasContent: Bool {
        s.dshPlanActive || !s.dshTodos.isEmpty || !s.dshChildren.isEmpty
    }

    var body: some View {
        if hasContent {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        SectionHead(title: "任务状态",
                                    sub: "计划模式、待办、子代理，全部来自 dsh 的事件流")
                        Spacer()
                        if s.dshPlanActive { Badge(text: "计划模式", color: T.accent) }
                    }

                    if !s.dshTodos.isEmpty {
                        let done = s.dshTodos.filter { $0.status == "completed" }.count
                        Text("待办 \(done) / \(s.dshTodos.count)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(done == s.dshTodos.count ? T.good : .secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(s.dshTodos) { t in
                                HStack(alignment: .top, spacing: 7) {
                                    Image(systemName: todoIcon(t.status))
                                        .font(.system(size: 12))
                                        .foregroundStyle(todoTint(t.status))
                                        .frame(width: 14)
                                    Text(t.content)
                                        .font(.system(size: 12))
                                        .foregroundStyle(t.status == "completed" ? .secondary : .primary)
                                        .strikethrough(t.status == "completed", color: .secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }

                    if !s.dshChildren.isEmpty {
                        HStack(spacing: 6) {
                            Text("子代理").font(.system(size: 12)).foregroundStyle(.secondary)
                            ForEach(s.dshChildren, id: \.id) { c in
                                Badge(text: "\(short(c.id)) · \(c.status == "finished" ? "完成" : "运行")",
                                      color: c.status == "finished" ? T.good : T.accent)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func short(_ id: String) -> String {
        id.count > 8 ? String(id.prefix(8)) : id
    }

    private func todoIcon(_ status: String) -> String {
        switch status {
        case "completed": return "checkmark.circle.fill"
        case "in_progress": return "circle.lefthalf.filled"
        default: return "circle"
        }
    }

    private func todoTint(_ status: String) -> Color {
        switch status {
        case "completed": return T.good
        case "in_progress": return T.accent
        default: return .secondary
        }
    }
}

/// 本轮产物。用户的原话是「生成图片直接扔桌面了，在界面里也看不到」——
/// 智能体的产出落在文件系统上，界面必须把它捞回来，否则「做完了」和「没做」看起来一样。
///
/// 图片给缩略图（这类交付物看一眼就知道对不对），其它文件给一行名字 + 大小。
/// 全部可点：点缩略图用默认程序打开，右键菜单或右上按钮在访达里定位。
struct CiteAuditCard: View {
    @EnvironmentObject var s: AppState

    private var bad: Int {
        s.citeResults.filter { $0.verdict == .mismatch || $0.verdict == .notFound }.count
    }

    private func tint(_ v: CiteVerdict) -> Color {
        switch v {
        case .ok: return T.good
        case .mismatch, .notFound: return T.bad
        case .unknown: return T.warn
        }
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("引用核验").font(.system(size: 13, weight: .medium))
                    Text("对 arXiv id / DOI 逐个解析，并比对笔记里写的标题")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    if !s.citeSummary.isEmpty {
                        Text(s.citeSummary)
                            .font(.system(size: 11))
                            .foregroundStyle(bad > 0 ? T.bad : .secondary)
                            .lineLimit(1)
                    }
                    Button(s.citeRunning ? "核验中…" : (s.citeResults.isEmpty ? "核验" : "重新核验")) {
                        s.auditAgentCitations()
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(s.citeRunning)
                }

                if s.citeRunning && s.citeResults.isEmpty {
                    Text("正在逐个解析 arXiv id / DOI，再比对笔记里写的标题。一条一条打网络，十几条要等一会儿。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !s.citeResults.isEmpty {
                    HStack(spacing: 6) {
                        Text("核验对象：\(s.citeFile)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                        if s.citeAuto {
                            Text("任务结束时自动跑")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(s.citeResults.prefix(8).enumerated()), id: \.offset) { _, r in
                            HStack(alignment: .top, spacing: 6) {
                                Text(r.verdict.label)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(tint(r.verdict))
                                    .frame(width: 62, alignment: .leading)
                                Text(CitationAudit.line(r))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if s.citeResults.count > 8 {
                        Text("另有 \(s.citeResults.count - 8) 条未展开（命令行的 citeaudit 可看全）")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    if bad > 0 {
                        Text("有问题的条目不能进论文或申报书：标识真实但标题错配，比编号更隐蔽。")
                            .font(.system(size: 11)).foregroundStyle(T.bad)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

struct DeliveryCard: View {
    @EnvironmentObject var s: AppState

    private var videos: [URL] { s.agentArtifacts.filter { DSHArtifactScanner.isVideo($0) } }
    private var images: [URL] {
        s.agentArtifacts.filter { DSHArtifactScanner.isImage($0) && !DSHArtifactScanner.isVideo($0) }
    }
    private var others: [URL] {
        s.agentArtifacts.filter {
            !DSHArtifactScanner.isImage($0) && !DSHArtifactScanner.isVideo($0)
        }
    }

    /// 每行最多 4 张。攒多了不该把页面撑向右侧，也不该强迫用户横向滚动。
    private var imageRows: [[URL]] {
        stride(from: 0, to: images.count, by: 4).map {
            Array(images[$0..<min($0 + 4, images.count)])
        }
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    SectionHead(title: "交付物",
                                sub: "本轮新写或改过的文件，共 \(s.agentArtifacts.count) 个")
                    Spacer()
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting(s.agentArtifacts)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }

                if !images.isEmpty {
                    // 不用横向 ScrollView：它在离屏渲染（ImageRenderer）里不出内容，
                    // 截图核对时整块是空白，看不出缩略图对不对。
                    // 手动按 4 个一行切断，行为确定，实时与离屏一致。
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(imageRows.enumerated()), id: \.offset) { _, row in
                            HStack(alignment: .top, spacing: 10) {
                                ForEach(row, id: \.self) { u in imageTile(u) }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }

                // 视频单列：GIF 能当图片显示首帧，MP4 不行——它落在「其它文件」里
                // 只有一行文件名，用户根本不知道里面是刚才那个动画。
                if !videos.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(videos, id: \.self) { u in videoRow(u) }
                    }
                }

                if !others.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(others, id: \.self) { u in fileRow(u) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func imageTile(_ u: URL) -> some View {
        Button {
            NSWorkspace.shared.open(u)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Group {
                    if let img = NSImage(contentsOf: u) {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Color.primary.opacity(0.06)
                            .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                    }
                }
                .frame(width: 168, height: 105)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(T.line, lineWidth: 0.7))

                Text(u.lastPathComponent)
                    .font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                    .frame(width: 168, alignment: .leading)
                Text(sizeLabel(u)).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help("\(u.path)\n点击用默认程序打开")
        .contextMenu {
            Button("打开") { NSWorkspace.shared.open(u) }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
            Button("拷贝路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(u.path, forType: .string)
            }
        }
    }

    /// 视频产物一行：胶片图标 + 文件名 + 大小 + 时长（能读就读，读不到不编）。
    private func videoRow(_ u: URL) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .frame(width: 44, height: 30)
                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: 14)).foregroundStyle(T.accent)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(u.lastPathComponent)
                    .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Text(videoMeta(u)).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("播放") { NSWorkspace.shared.open(u) }
                .buttonStyle(.bordered).controlSize(.mini)
            Button("定位") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                .buttonStyle(.bordered).controlSize(.mini)
        }
        .padding(.vertical, 3)
    }

    /// 只报文件大小，**不在视图里起子进程读时长**。
    ///
    /// 试过在 `videoMeta` 里同步调 `ffprobe`：带视频产物的智能体页一进离屏渲染就
    /// SIGABRT（退出码 134，日志全空）。on-body 起子进程是 fork 类风险，
    /// 而且真机上也确实会卡住主线程。要看时长就点「播放」，别在列表里做 I/O。
    private func videoMeta(_ u: URL) -> String {
        sizeLabel(u)
    }

    private func fileRow(_ u: URL) -> some View {
        HStack(spacing: 8) {
            Image(systemName: iconFor(u))
                .font(.system(size: 12)).foregroundStyle(T.accent).frame(width: 16)
            Text(u.lastPathComponent)
                .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
            Text(sizeLabel(u)).font(.system(size: 10.5)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button("打开") { NSWorkspace.shared.open(u) }
                .buttonStyle(.bordered).controlSize(.mini)
            Button("定位") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                .buttonStyle(.bordered).controlSize(.mini)
        }
        .padding(.vertical, 3)
    }

    private func iconFor(_ u: URL) -> String {
        switch u.pathExtension.lowercased() {
        case "md", "txt": return "doc.text"
        case "csv", "xlsx": return "tablecells"
        case "json": return "curlybraces"
        case "html": return "globe"
        case "pdf": return "doc.richtext"
        case "zip": return "archivebox"
        case "swift", "py", "js", "ts", "sh": return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }

    private func sizeLabel(_ u: URL) -> String {
        let n = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? nil
        guard let n else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
}

struct AgentStepRow: View {
    let step: AgentStep
    /// 该步骤来自子代理的会话（session 与主会话不同）
    var isSubagent: Bool = false
    /// 精简：非答复行压成一行，答复仍完整显示
    var compact: Bool = false

    var body: some View {
        if compact && step.kind != .answer {
            compactRow
        } else {
            fullCard
        }
    }

    /// 一行式：图标 + 标题 + 参数摘要。没有卡片底色，靠行距区分——
    /// 一屏能塞十几条，扫一眼就知道它调了什么、有没有失败。
    ///
    /// 标题保留（`调用 read` / `工具结果` / `思考`），摘要只放「动了什么」，
    /// 不重复工具名：两处都写 read 会白占掉一行的宽度。
    private var compactRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 13, alignment: .center)
            Text(step.title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(step.kind == .result ? Color.secondary : .primary)
                .lineLimit(1)
                .layoutPriority(1)
            Text(summary)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            if isSubagent {
                Text("子").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(T.accent)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 2)
    }

    private var fullCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 16, alignment: .center)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(step.title).font(.system(size: 12, weight: .semibold))
                    // 答复行的标题本来就是「答复」，再挂一个「答复」徽章纯属重复
                    if step.kind != .answer { Badge(text: kindLabel, color: tint) }
                    if isSubagent { Badge(text: "子代理", color: T.accent) }
                }
                Text(step.detail)
                    .font(.system(size: step.kind == .tool || step.kind == .result ? 10.5 : 12))
                    .foregroundStyle(step.kind == .tool || step.kind == .result ? Color.secondary : .primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(T.line, lineWidth: 0.5))
    }

    /// 一行摘要。取数逻辑在 `DSHStepDigest`（可测），这里只负责选哪一路。
    private var summary: String {
        DSHStepDigest.summary(kind: step.kind, title: step.title, detail: step.detail)
    }

    var icon: String {
        switch step.kind {
        case .thought: return "brain"
        case .tool: return "wrench"
        case .result: return "doc.text"
        case .answer: return "checkmark.circle"
        }
    }
    var tint: Color {
        switch step.kind {
        case .thought: return T.accent
        case .tool: return Color(red: 0.42, green: 0.70, blue: 0.96)
        case .result: return .secondary
        case .answer: return T.good
        }
    }
    var kindLabel: String {
        switch step.kind {
        case .thought: return "思考"
        case .tool: return "工具"
        case .result: return "结果"
        case .answer: return "答复"
        }
    }
}

// MARK: - 实测

struct BenchView: View {
    @EnvironmentObject var s: AppState

    var body: some View {
        let rows = s.benchRecords.values.sorted { $0.tps > $1.tps }
        let median = rows.isEmpty ? 0 : rows.sorted { $0.tps < $1.tps }[rows.count / 2].tps
        let gaps: [Double] = rows.compactMap { r in
            guard let m = s.catalogEntry(r.model) else { return nil }
            let e = s.estTokS(m)
            return e > 0 ? (r.tps - e) / e * 100 : nil
        }
        return VStack(alignment: .leading, spacing: 12) {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHead(title: "推理后端",
                                sub: "文本这条线的服务器。生图与改图走内置 sd-cli，与本卡片无关")
                    HStack(spacing: 8) {
                        Picker("", selection: $s.activeBackendID) {
                            ForEach(s.backends) { e in
                                Text(e.label).tag(e.id)
                            }
                        }
                        .labelsHidden().frame(width: 160).controlSize(.small)
                        .onChange(of: s.activeBackendID) { _, _ in
                            s.probeBackends()
                            if let e = s.backends.first(where: { $0.id == s.activeBackendID }),
                               e.kind == .openAICompat {
                                s.refreshRemoteModels(e)
                            }
                            // 换后端后原来的模型名不一定存在，清掉避免选中一个不存在的
                            s.chatModel = s.chatModels.first?.name ?? ""
                            s.agentModel = s.chatModels.first?.name ?? ""
                        }

                        Button("重新探测") { s.probeBackends() }
                            .buttonStyle(.bordered).controlSize(.small)
                        Button("拉取模型清单") {
                            if let e = s.backends.first(where: { $0.id == s.activeBackendID }) {
                                s.refreshRemoteModels(e)
                            }
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        Button("新增 OpenAI 兼容") { s.addOpenAIEndpoint() }
                            .buttonStyle(.bordered).controlSize(.small)
                        Spacer()
                    }

                    ForEach(s.backends) { e in
                        HStack(spacing: 8) {
                            Badge(text: e.kind.label,
                                  color: e.kind == .ollamaNative ? T.accent : T.good)
                            Text(e.normalizedBase)
                                .font(.system(size: 11, design: .monospaced))
                            let h = s.backendHealth[e.id] ?? "未探测"
                            Text(h)
                                .font(.system(size: 11))
                                .foregroundStyle(h.hasPrefix("✓") ? T.good
                                                 : (h.hasPrefix("✗") ? T.bad : .secondary))
                                .lineLimit(1)
                            if !e.note.isEmpty {
                                Text("· \(e.note)")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if s.backends.count > 1 {
                                Button("移除") { s.removeBackend(e.id) }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if let e = s.backends.first(where: { $0.id == s.activeBackendID }),
                       e.kind == .openAICompat {
                        HStack(spacing: 8) {
                            Text("地址").font(.system(size: 11)).foregroundStyle(.secondary)
                            TextField("http://127.0.0.1:8080", text: Binding(
                                get: { e.baseURL },
                                set: { v in s.updateBackend(e.id) { $0.baseURL = v } }))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(width: 240)
                            Text("key").font(.system(size: 11)).foregroundStyle(.secondary)
                            SecureField("可空", text: Binding(
                                get: { e.apiKey },
                                set: { v in s.updateBackend(e.id) { $0.apiKey = v } }))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                                .frame(width: 160)
                            Spacer()
                        }
                    }

                    Text("口径提醒：Ollama 回 eval_duration，速度是服务端量的；"
                         + "OpenAI 兼容端点不回耗时，tok/s 只能按客户端墙钟估。"
                         + "两种数不要直接当同一个量比。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Card {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHead(title: "让 Ollama 真跑一次",
                                sub: "读 eval_count / eval_duration，不经过任何估算公式")
                    HStack(spacing: 8) {
                        Picker("", selection: $s.pickedModel) {
                            Text("选择模型").tag("")
                            ForEach(s.installed.filter { $0.engine == "Ollama" }) { m in
                                Text(m.name).tag(m.name)
                            }
                        }
                        .labelsHidden().frame(width: 240).controlSize(.small)

                        Button(s.benchRunning == nil ? "实测这一个" : "运行中…") {
                            if !s.pickedModel.isEmpty { s.benchmark(model: s.pickedModel) }
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(s.pickedModel.isEmpty || s.benchRunning != nil)

                        Button("全部已装跑一遍") { s.benchmarkAll() }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(s.benchRunning != nil || s.benchQueue != nil)

                        if let q = s.benchQueue {
                            Text("\(q.done)/\(q.total)").font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !rows.isEmpty {
                            Button("导出实测") { s.exportBench() }
                                .buttonStyle(.bordered).controlSize(.small)
                            Button("清空记录") {
                                for r in rows { s.clearBench(r.model) }
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                    if !s.benchMsg.isEmpty {
                        Text(s.benchMsg).font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    Text("第一次调用含模型加载时间，第二次起才是稳定速度。全部跑一遍是串行执行的——同时跑会让带宽互相争抢，测出来的数都偏低。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 10) {
                MetricCard(title: "已实测", value: "\(rows.count) 个",
                           sub: rows.isEmpty ? "还没跑过" : "占已装 Ollama 模型的一部分")
                MetricCard(title: "中位速度", value: rows.isEmpty ? "—" : String(format: "%.1f", median),
                           sub: "tok/s，去掉极值看中间那个",
                           tint: rows.isEmpty ? Color.secondary : T.good)
                MetricCard(title: "实测与估算的差",
                           value: gaps.isEmpty ? "—" : String(format: "%+.0f%%", gaps.sorted()[gaps.count / 2]),
                           sub: gaps.isEmpty ? "清单外的模型不给估算" : "取中位，负值表示估算偏乐观",
                           tint: (gaps.isEmpty ? Color.secondary : (gaps.sorted()[gaps.count / 2] < -10 ? T.warn : .primary)))
                MetricCard(title: "内存带宽", value: s.bandwidth.map { String(format: "%.0f", $0) } ?? "—",
                           sub: "GB/s，速度估算的输入")
            }

            // 长上下文稳定性测试
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    SectionHead(title: "长上下文稳定性测试",
                                sub: "把答案藏在长文本末尾，看模型能否提取——测的是「部署即变笨」")
                    HStack(spacing: 8) {
                        Picker("", selection: $s.pickedModel) {
                            Text("选择模型").tag("")
                            ForEach(s.installed.filter { $0.engine == "Ollama" }) { m in
                                Text(m.name).tag(m.name)
                            }
                        }
                        .labelsHidden().frame(width: 220).controlSize(.small)

                        Picker("", selection: $s.lctxTokens) {
                            Text("8K 上下文").tag(8192)
                            Text("32K 上下文").tag(32768)
                            Text("64K 上下文").tag(65536)
                        }
                        .labelsHidden().frame(width: 120).controlSize(.small)

                        Button(s.lctxRunning ? "测试中…" : "跑测试") {
                            if !s.pickedModel.isEmpty { s.runLongContextTest(model: s.pickedModel, targetTokens: s.lctxTokens) }
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(s.pickedModel.isEmpty || s.lctxRunning)
                        Spacer()
                    }
                    if let r = s.lctxResult {
                        Text(r).font(.system(size: 13))
                            .foregroundStyle(r.hasPrefix("✅") ? T.good : T.warn)
                    }
                    if let d = s.lctxDetail {
                        Text(d).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Text("短对话看不出问题，上下文变长后注意力误差会累积，导致答非所问、工具调用失败。用「大海捞针」法：答案藏在长文本末尾，答对说明该档上下文还稳定。不同模型的原生长度不同，超了会先失败。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // KV 缓存精度提示（针对 Apple Metal + Ollama 的准确说明）
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHead(title: "KV 缓存精度",
                                sub: "本机 Ollama 默认 FP16，无需担心量化导致的精度损失")
                    Text("Ollama 在 Apple Silicon 上默认用 FP16 的 KV 缓存，不会自动量化。除非你手动设置了 OLLAMA_KV_CACHE_TYPE=q4_0（那种 4-bit 量化才会在长上下文里造成明显精度损失），否则长上下文「变笨」更可能来自模型本身的原生长度上限，而不是 KV 精度。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if rows.isEmpty {
                Card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("还没有实测记录").font(.system(size: 14, weight: .medium))
                        Text("上面选一个模型跑一次即可。跑完之后，推荐页和对话页会用实测值替换估算值，并用颜色区分两者。")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                SectionHead(title: "本机实测记录",
                            sub: "同一模型再跑一次会覆盖旧值，两次差 5% 以上会标出来")
                Card(pad: 0) {
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            Text("模型").frame(maxWidth: .infinity, alignment: .leading)
                            Text("实测").frame(width: 62, alignment: .trailing)
                            Text("估算").frame(width: 54, alignment: .trailing)
                            Text("预填充").frame(width: 58, alignment: .trailing)
                            Text("时间").frame(width: 96, alignment: .trailing)
                            Color.clear.frame(width: 28)
                        }
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 6)

                        ForEach(rows) { r in
                            Divider().opacity(0.4)
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(r.model).font(.system(size: 13, weight: .medium))
                                    if !r.note.isEmpty {
                                        Text(r.note).font(.system(size: 11)).foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Text(String(format: "%.1f", r.tps))
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .foregroundStyle(T.good)
                                    .frame(width: 62, alignment: .trailing)

                                Text(estText(r))
                                    .font(.system(size: 13)).monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 54, alignment: .trailing)

                                Text(r.prefill > 0 ? String(format: "%.0f", r.prefill) : "—")
                                    .font(.system(size: 13)).monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 58, alignment: .trailing)

                                Text(stamp(r.at))
                                    .font(.system(size: 12)).monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 96, alignment: .trailing)

                                Button {
                                    s.clearBench(r.model)
                                } label: {
                                    Image(systemName: "xmark.circle").font(.system(size: 12))
                                }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                                .frame(width: 28)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                        }
                    }
                }
            }

            Card {
                VStack(alignment: .leading, spacing: 7) {
                    SectionHead(title: "为什么实测常比估算低")
                    Bullet("估算只算了权重", "公式里的每 token 字节数按权重体积和激活比例算，KV cache 的读写、注意力计算、采样都没算进去。上下文越长，差距越大。")
                    Bullet("首次调用含加载", "从磁盘读几十 GB 权重进内存，这段时间也被算进第一次的耗时。第二次跑同一个模型才是稳定的。")
                    Bullet("机器不空闲", "后台在跑索引、Time Machine、浏览器，带宽会被分走。同一台机器上午和下午测同一个模型差 10% 很常见。")
                    Bullet("估算偏乐观的用处", "正因为估算偏乐观，才不能只靠它下结论。清单外的模型（自己转换的 GGUF）不给估算值，直接显示「—」。")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear {
            if s.pickedModel.isEmpty, let f = s.installed.first(where: { $0.engine == "Ollama" }) {
                s.pickedModel = f.name
            }
        }
    }

    func estText(_ r: AppState.BenchRecord) -> String {
        guard let m = s.catalogEntry(r.model) else { return "—" }
        return String(format: "%.0f", s.estTokS(m))
    }

    func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "今天 HH:mm" : "MM-dd HH:mm"
        return f.string(from: d)
    }
}

