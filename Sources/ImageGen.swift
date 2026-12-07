import Foundation
import SwiftUI
import AppKit
import CryptoKit

// MARK: - 生图（diffusion）能力模型

/// 一个生图模型「去审查到了哪一层」。这四层在实际出图效果上差别极大，
/// 但社区仓库的标题一律写 uncensored，用户几乎必然买错。
/// 本应用把层级作为一等字段显示，而不是埋在描述里。
enum ImgTier: String, CaseIterable {
    /// 官方原版权重：对齐仍在，只是本地运行没有平台侧过滤器。
    case official
    /// 图像权重真的被改过（消融 / 融合 LoRA / 重训）。行为真正偏出对齐分布。
    case weightTuned
    /// 只把文本编码器里「拒答方向」投影掉，图像权重一个字节没动。
    case encoderOnly
    /// 只是量化。名字里的 uncensored 不成立。
    case quantOnly

    var label: String {
        switch self {
        case .official: return "官方原版"
        case .weightTuned: return "改了图像权重"
        case .encoderOnly: return "只换编码器"
        case .quantOnly: return "只是量化"
        }
    }

    /// 徽章旁的一句话解释，界面上直接显示，避免用户误读。
    var hint: String {
        switch self {
        case .official:
            return "权重未改。本地跑没有平台过滤器，但对齐仍在。"
        case .weightTuned:
            return "去噪器权重被消融或融合过，出图行为确实变了。"
        case .encoderOnly:
            return "文本编码器的拒答方向被投影掉，图像权重未动。多份作者自测显示对出图几乎无影响。"
        case .quantOnly:
            return "只是把官方权重压成 GGUF，审查行为没有任何变化。名字里的 uncensored 不成立。"
        }
    }

    var color: Color {
        switch self {
        case .official: return Color(red: 0.42, green: 0.62, blue: 0.95)
        case .weightTuned: return Color(red: 0.30, green: 0.78, blue: 0.62)
        case .encoderOnly: return Color(red: 0.95, green: 0.68, blue: 0.32)
        case .quantOnly: return Color(red: 0.93, green: 0.42, blue: 0.42)
        }
    }
}

/// 生图模型族。决定要喂哪几件组件、走哪套采样默认值。
enum ImgFamily: String {
    case mossBase
    case mossSFT
    case qwen21
    case qwen21Turbo
    case qwen1

    var label: String {
        switch self {
        case .mossBase: return "MOSS-Image Base"
        case .mossSFT: return "MOSS-Image SFT"
        case .qwen21: return "Qwen-Image 2.1"
        case .qwen21Turbo: return "Qwen-Image 2.1 Turbo"
        case .qwen1: return "Qwen-Image 1.0"
        }
    }

    /// 该族需要的组件角色（顺序即下载顺序）。
    var roles: [ImgRole] {
        switch self {
        case .mossBase, .mossSFT:
            return [.diffusion, .textEncoder, .vae, .tokenizer]
        case .qwen21, .qwen21Turbo, .qwen1:
            return [.diffusion, .textEncoder, .vae]
        }
    }

    /// 各族的采样默认值。数值来自 stable-diffusion.cpp 对应模型的官方示例文档，
    /// 不是猜的：换族必须换 cfg，否则出图会糊或过曝。
    var defaults: (steps: Int, cfg: Double, sampler: String, size: Int) {
        switch self {
        case .mossBase, .mossSFT: return (30, 3.0, "euler", 1024)
        case .qwen21: return (35, 5.0, "euler", 1024)
        case .qwen21Turbo: return (8, 1.0, "euler", 1024)
        case .qwen1: return (20, 2.5, "euler", 1024)
        }
    }

    /// 同族模型共用一个权重目录。MOSS Base 与 SFT、Qwen-Image 2.1 与 Turbo 的
    /// 文本编码器 / VAE / 分词器是同一份文件，按模型 id 分目录会让它们各下一遍（多下 5.7 GB）。
    var sharedDirKey: String {
        switch self {
        case .mossBase, .mossSFT: return "moss"
        case .qwen21, .qwen21Turbo: return "qwen21"
        case .qwen1: return "qwen1"
        }
    }

    /// 尺寸对齐粒度。Qwen-Image 2.1 要求边长能被 32 整除，否则内部 latent 对不齐。
    var sizeMultiple: Int {
        switch self {
        case .qwen21, .qwen21Turbo: return 32
        default: return 64
        }
    }
}

/// 组件在 sd.cpp 命令行里对应的槽位。
enum ImgRole: String {
    case diffusion, textEncoder, vae, tokenizer, lora, mmproj

    var label: String {
        switch self {
        case .diffusion: return "去噪器"
        case .textEncoder: return "文本编码器"
        case .vae: return "VAE"
        case .tokenizer: return "分词器"
        case .lora: return "LoRA"
        case .mmproj: return "视觉投影器"
        }
    }

    /// 传给 sd-cli 的参数名。空的表示需要特殊处理（LoRA 走目录）。
    var flag: String? {
        switch self {
        case .diffusion: return "--diffusion-model"
        case .textEncoder: return "--llm"
        case .vae: return "--vae"
        case .tokenizer: return "--tokenizer"
        case .mmproj: return "--llm_vision"
        case .lora: return nil
        }
    }
}

/// 一个可下载的组件文件。
struct ImgComponent: Identifiable, Equatable {
    var id: String { "\(repo)/\(path)" }
    let role: ImgRole
    let repo: String        // HuggingFace 仓库，形如 leejet/MOSS-Image-Base-GGUF
    let path: String        // 仓库内路径
    /// 约多少字节。仅用于显示与进度估算；下载完成后以 HTTP Content-Length 复核，
    /// 两者不一致会明确提示，不静默放过。
    let bytes: Int64
    /// 落盘用的文件名。仓库里叫 lora.safetensors 这种泛名时，本地改成有意义的
    /// 名字——它同时是提示词 <lora:名:权重> 里的「名」。
    var localName: String? = nil

    var fileName: String { localName ?? (path as NSString).lastPathComponent }

    /// 下载源。国内直连 huggingface.co 常被限到几十 KB/s，而 hf-mirror.com 是同一批
    /// 文件的完整镜像（实测 9 MB/s）。默认走镜像，可切回官方。
    enum Source: String, CaseIterable {
        case mirror, direct
        var label: String { self == .mirror ? "国内镜像 hf-mirror" : "HuggingFace 官方" }
        var host: String { self == .mirror ? "https://hf-mirror.com" : "https://huggingface.co" }
        /// 与「在线模型」页共用同一套站点约定：设了 HF_ENDPOINT 就一律听它的，
        /// 避免出现「搜索走镜像、下载走官方」这种分裂。
        var effectiveHost: String {
            let e = ProcessInfo.processInfo.environment["HF_ENDPOINT"] ?? ""
            return e.isEmpty ? host : e.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
    }

    func remoteURL(_ src: Source = .mirror) -> URL {
        URL(string: "\(src.effectiveHost)/\(repo)/resolve/main/\(path)")!
    }

    var sizeText: String {
        let gb = Double(bytes) / 1_000_000_000.0
        if gb >= 1 { return String(format: "%.2f GB", gb) }
        return String(format: "%.0f MB", Double(bytes) / 1_048_576.0)
    }
}

/// 一个完整的生图模型 = 若干组件的固定组合。组件分开了就没法出图，
/// 所以清单以「整套」为单位，而不是以文件为单位。
struct ImgModel: Identifiable, Equatable {
    let id: String
    let title: String
    let family: ImgFamily
    let tier: ImgTier
    let license: String
    let licenseNote: String
    let components: [ImgComponent]
    /// 这套东西为什么值得/不值得下。要写事实，不写营销话术。
    let note: String
    /// 依据来源（仓库或作者自测），供核对。
    let evidence: String
    var lora: ImgComponent? = nil
    /// 非商用等限制直接挂红标，避免用户下完 10 GB 才发现。
    var commercialUse: Bool
    /// 单条模型对族默认采样参数的覆盖。少步蒸馏模型必须用 8 步 / cfg 1.0，
    /// 沿用族默认的 30 步 / 3.0 会得到过曝且慢一倍的结果。
    var stepsOverride: Int? = nil
    var cfgOverride: Double? = nil

    /// 实际生效的采样默认值。
    var effectiveDefaults: (steps: Int, cfg: Double, sampler: String, size: Int) {
        var d = family.defaults
        if let s = stepsOverride { d.steps = s }
        if let c = cfgOverride { d.cfg = c }
        return d
    }

    /// 挂在提示词里的 LoRA 引用。sd.cpp 的 --lora-model-dir 只是解析目录，
    /// 不写 <lora:名:权重> 就完全不生效（实测无任何 LoRA 日志）。
    var loraTrigger: String? {
        guard let l = components.first(where: { $0.role == .lora }) else { return nil }
        let base = (l.fileName as NSString).deletingPathExtension
        return "<lora:\(base):1.0>"
    }

    var totalBytes: Int64 { components.reduce(0) { $0 + $1.bytes } + (lora?.bytes ?? 0) }

    var totalText: String {
        let gb = Double(totalBytes) / 1_000_000_000.0
        return String(format: "%.1f GB", gb)
    }

    func component(_ role: ImgRole) -> ImgComponent? {
        components.first { $0.role == role } ?? (role == .lora ? lora : nil)
    }
}

// MARK: - 内置清单

/// 清单只收录「stable-diffusion.cpp 能直接吃」的组合：单文件 GGUF / 单文件 safetensors
/// 的去噪器 + 独立的文本编码器与 VAE。diffusers 目录式仓库（如 ovedrive/Qwen-Image_unbias）
/// 不在此列——它需要先转成单文件，点一下就下 40 GB 然后发现用不了，是纯粹的坑。
enum ImgCatalog {
    static let all: [ImgModel] = [
        // ── MOSS-Image Base ───────────────────────────────────────────────
        ImgModel(
            id: "moss-base-q4",
            title: "MOSS-Image Base Q4_K",
            family: .mossBase,
            tier: .official,
            license: "Apache-2.0",
            licenseNote: "可商用",
            components: [
                ImgComponent(role: .diffusion,
                             repo: "leejet/MOSS-Image-Base-GGUF",
                             path: "MOSS-Image-Base-Q4_K.gguf",
                             bytes: 3_330_000_000),
                ImgComponent(role: .textEncoder,
                             repo: "unsloth/Qwen3.5-9B-GGUF",
                             path: "Qwen3.5-9B-Q4_K_M.gguf",
                             bytes: 5_680_000_000),
                ImgComponent(role: .vae,
                             repo: "Comfy-Org/MOSS-Image",
                             path: "vae/flux2-vae.safetensors",
                             bytes: 336_211_292),
                ImgComponent(role: .tokenizer,
                             repo: "OpenMOSS-Team/MOSS-Image-Base",
                             path: "tokenizer/tokenizer.json",
                             bytes: 19_989_325),
            ],
            note: "5B DiT + 冻结 Qwen3.5-9B 编码器 + FLUX.2 VAE。长文本排版覆盖率高，支持 JSON 版式。是这套清单里最轻、最快能跑通的一套。",
            evidence: "stable-diffusion.cpp 2026/10/16 Day-0 支持；各组件的实际体积取自 HF API。",
            commercialUse: true),

        ImgModel(
            id: "moss-sft-q4",
            title: "MOSS-Image SFT Q4_K",
            family: .mossSFT,
            tier: .official,
            license: "Apache-2.0",
            licenseNote: "可商用",
            components: [
                ImgComponent(role: .diffusion,
                             repo: "leejet/MOSS-Image-SFT-GGUF",
                             path: "MOSS-Image-SFT-Q4_K.gguf",
                             bytes: 3_330_000_000),
                ImgComponent(role: .textEncoder,
                             repo: "unsloth/Qwen3.5-9B-GGUF",
                             path: "Qwen3.5-9B-Q4_K_M.gguf",
                             bytes: 5_680_000_000),
                ImgComponent(role: .vae,
                             repo: "Comfy-Org/MOSS-Image",
                             path: "vae/flux2-vae.safetensors",
                             bytes: 336_211_292),
                ImgComponent(role: .tokenizer,
                             repo: "OpenMOSS-Team/MOSS-Image-Base",
                             path: "tokenizer/tokenizer.json",
                             bytes: 19_989_325),
            ],
            note: "与 Base 同架构，多了指令微调，画面更「听话」。编码器与 VAE 与 Base 共用，已在 Base 下载的不会重复下。",
            evidence: "同 Base；SFT 与 Base 共用 Qwen3.5-9B 编码器和 FLUX.2 VAE。",
            commercialUse: true),

        ImgModel(
            id: "moss-sft-8step",
            title: "MOSS-Image SFT + 8 步蒸馏 LoRA",
            family: .mossSFT,
            tier: .official,
            license: "Apache-2.0",
            licenseNote: "可商用",
            components: [
                ImgComponent(role: .diffusion,
                             repo: "leejet/MOSS-Image-SFT-GGUF",
                             path: "MOSS-Image-SFT-Q4_K.gguf",
                             bytes: 3_327_400_800),
                ImgComponent(role: .textEncoder,
                             repo: "unsloth/Qwen3.5-9B-GGUF",
                             path: "Qwen3.5-9B-Q4_K_M.gguf",
                             bytes: 5_680_522_464),
                ImgComponent(role: .vae,
                             repo: "Comfy-Org/MOSS-Image",
                             path: "vae/flux2-vae.safetensors",
                             bytes: 336_211_292),
                ImgComponent(role: .tokenizer,
                             repo: "OpenMOSS-Team/MOSS-Image-Base",
                             path: "tokenizer/tokenizer.json",
                             bytes: 19_989_325),
                ImgComponent(role: .lora,
                             repo: "lodestones/MOSS-Image-SFT-8-steps-dmd",
                             path: "lora.safetensors",
                             bytes: 1_189_176_800,
                             localName: "moss-8step-dmd.safetensors"),
            ],
            note: "把 30 步压到 8 步、cfg 1.0，出图快约 4 倍。注意：作者原始配方还需要 time_embedding 替换与自定义 data-space DMD 采样器，sd.cpp 这两样都没有，这里走的是普通 LoRA 通道——格式兼容（756/756 张量全部命中），但不是作者原始配方，复杂提示词的保真度可能不如 30 步。",
            evidence: "实测：sd-cli 报「diffusion: (756 / 756) LoRA tensors have been applied」；512²/8 步/cfg 1.0 用时 16 秒出图。",
            commercialUse: true,
            stepsOverride: 8,
            cfgOverride: 1.0),

        // ── Qwen-Image 2.1 ────────────────────────────────────────────────
        ImgModel(
            id: "qwen21-official-q4",
            title: "Qwen-Image 2.1 官方 Q4_K",
            family: .qwen21,
            tier: .official,
            license: "Qwen Research License",
            licenseNote: "非商用",
            components: [
                ImgComponent(role: .diffusion,
                             repo: "leejet/Qwen-Image-2.1-GGUF",
                             path: "qwen_image_2.1-Q4_K.gguf",
                             bytes: 4_200_000_000),
                ImgComponent(role: .textEncoder,
                             repo: "Qwen/Qwen3-VL-8B-Instruct-GGUF",
                             path: "Qwen3VL-8B-Instruct-Q4_K_M.gguf",
                             bytes: 5_030_000_000),
                ImgComponent(role: .vae,
                             repo: "Comfy-Org/Qwen-Image-2.1",
                             path: "vae/qwen_image_2.1_vae_bf16.safetensors",
                             bytes: 680_000_000),
            ],
            note: "7B 单流 DiT + Qwen3-VL-8B 编码器 + RGBA VAE，原生 2K，最多 10 张参考图，支持透明背景。许可证是研究用途，不能商用。",
            evidence: "stable-diffusion.cpp 2026/09/20 Day-0 支持；体积取自 HF API。",
            commercialUse: false),

        ImgModel(
            id: "qwen21-omni-q4",
            title: "ChatR Omni（2.1 去审查，已改图像权重）Q4_K_M",
            family: .qwen21,
            tier: .weightTuned,
            license: "Qwen Research License",
            licenseNote: "非商用",
            components: [
                ImgComponent(role: .diffusion,
                             repo: "chatrlabs/Qwen-Image-2.1-Uncensored-Omni-Quantized",
                             path: "qwen-image-2.1-step90000-Q4_K_M.gguf",
                             bytes: 4_470_000_000),
                ImgComponent(role: .textEncoder,
                             repo: "Qwen/Qwen3-VL-8B-Instruct-GGUF",
                             path: "Qwen3VL-8B-Instruct-Q4_K_M.gguf",
                             bytes: 5_030_000_000),
                ImgComponent(role: .vae,
                             repo: "Comfy-Org/Qwen-Image-2.1",
                             path: "vae/qwen_image_2.1_vae_bf16.safetensors",
                             bytes: 680_000_000),
            ],
            note: "把 rank-128 的适配器以 1.0 强度融合进 2.1 的去噪器后再量化——改的是图像权重本身，这是「去审查」里唯一有实质图像层改动的一类。附带公开的评测标准与榜首对比表。",
            evidence: "仓库自述：adapter merged into the transformer at LoRA strength 1.0, then quantized；并公开 omni-eval 评测与 LEADERBOARD。",
            commercialUse: false),

        ImgModel(
            id: "qwen21-turbo-abliterated",
            title: "Qwen-Image 2.1 Turbo + 消融编码器",
            family: .qwen21Turbo,
            tier: .encoderOnly,
            license: "Apache-2.0",
            licenseNote: "可商用",
            components: [
                ImgComponent(role: .diffusion,
                             repo: "AtomicChat/Qwen-Image-2.1-Turbo-GGUF",
                             path: "Qwen-Image-2.1-Turbo-AD-Q4_K.gguf",
                             bytes: 4_200_000_000),
                ImgComponent(role: .textEncoder,
                             repo: "AtomicChat/Qwen-Image-2.1-Turbo-Uncensored-GGUF",
                             path: "Qwen-Image-2.1-Turbo-Uncensored-AD-Q4_K.gguf",
                             bytes: 5_290_000_000),
                ImgComponent(role: .vae,
                             repo: "Comfy-Org/Qwen-Image-2.1",
                             path: "vae/qwen_image_2.1_vae_bf16.safetensors",
                             bytes: 680_000_000),
            ],
            note: "8 步出图，速度约为 35 步的 6～7 倍。注意：这里的「无审查」只是文本编码器的拒答方向被投影掉，作者自己在说明里写明「对图像结果没有任何可测量的改变，45 个提示词没有一个改变结果」。想借它绕开限制，基本等于白下 10 GB。",
            evidence: "AtomicChat 说明原文：the encoder's refusals fall from 88.9% to 1.2%；On images it changes nothing we could measure … not one of 45 prompts changed outcome。",
            commercialUse: true),

        ImgModel(
            id: "qwen21-quant-only",
            title: "「Qwen-Image-2.1-Uncensored」Q4_K_M",
            family: .qwen21,
            tier: .quantOnly,
            license: "Qwen Research License",
            licenseNote: "非商用",
            components: [
                ImgComponent(role: .diffusion,
                             repo: "0xSojalSec/Qwen-Image-2.1-Uncensored-GGUF",
                             path: "qwen-image-2.1-Q4_K_M.gguf",
                             bytes: 4_600_000_000),
                ImgComponent(role: .textEncoder,
                             repo: "Qwen/Qwen3-VL-8B-Instruct-GGUF",
                             path: "Qwen3VL-8B-Instruct-Q4_K_M.gguf",
                             bytes: 5_030_000_000),
                ImgComponent(role: .vae,
                             repo: "Comfy-Org/Qwen-Image-2.1",
                             path: "vae/qwen_image_2.1_vae_bf16.safetensors",
                             bytes: 680_000_000),
            ],
            note: "列在这里是当反例：名字带 uncensored，实际只是官方 base 权重的普通量化，作者自己在说明里写的是 quantizations … using the original upstream base weights。审查行为与官方完全一致。",
            evidence: "仓库自述 base_weights 原样量化：「using the original upstream base weights」。",
            commercialUse: false),

        // ── Qwen-Image 1.0（可商用版）─────────────────────────────────────
        ImgModel(
            id: "qwen1-official-q4",
            title: "Qwen-Image 1.0 官方 Q4_K_M",
            family: .qwen1,
            tier: .official,
            license: "Apache-2.0",
            licenseNote: "可商用",
            components: [
                ImgComponent(role: .diffusion,
                             repo: "QuantStack/Qwen-Image-GGUF",
                             path: "Qwen_Image-Q4_K_M.gguf",
                             bytes: 13_070_000_000),
                ImgComponent(role: .textEncoder,
                             repo: "mradermacher/Qwen2.5-VL-7B-Instruct-GGUF",
                             path: "Qwen2.5-VL-7B-Instruct.Q4_K_M.gguf",
                             bytes: 4_680_000_000),
                ImgComponent(role: .vae,
                             repo: "QuantStack/Qwen-Image-GGUF",
                             path: "VAE/Qwen_Image-VAE.safetensors",
                             bytes: 250_000_000),
            ],
            note: "20B 去噪器，Apache-2.0 可商用，图内中英文字渲染是其强项。代价是体积比 2.1 大一倍、速度慢一倍。",
            evidence: "stable-diffusion.cpp 2025/10/12 支持；体积取自 HF API。",
            commercialUse: true),
    ]

    static func byID(_ id: String) -> ImgModel? { all.first { $0.id == id } }
}

// MARK: - 运行时

/// stable-diffusion.cpp 的可执行文件位置与版本。
/// 用单二进制而不是 ComfyUI：后者要 Python + torch（约 2.5 GB）另加节点包，
/// 对一个原生 Swift 应用来说是把整条 Python 依赖链拖进来，且启动要几十秒。
enum ImgRuntime {
    static let binaryName = "sd-cli"

    /// 查找顺序：应用包内 → 应用支持目录 → 下载目录 → 源码树（开发态）。
    /// 包内优先，保证分发出去的 .app 自带运行时，用户不用装任何东西。
    static func binaryPath() -> String? {
        var candidates: [String] = []
        if let r = Bundle.main.resourceURL {
            candidates.append(r.appendingPathComponent(binaryName).path)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        candidates.append(support.appendingPathComponent("MindModel/rt/\(binaryName)").path)
        let dl = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        candidates.append(dl.appendingPathComponent("MindModel/rt/\(binaryName)").path)
        candidates.append(FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("WorkBuddy/2026-11-03-11-53-30/MindModel/vendors/stable-diffusion.cpp/build/bin/\(binaryName)").path)

        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// 运行时自报的版本行，用来确认不是别的东西冒充。
    static func version() -> String? {
        guard let path = binaryPath() else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["--help"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        for line in text.split(separator: "\n") where line.contains("stable-diffusion.cpp version") {
            return String(line).replacingOccurrences(of: "stable-diffusion.cpp version ", with: "")
        }
        return nil
    }

    /// 生图权重目录：~/Downloads/MindModel/images/<族>/。同族共用，避免重复下载编码器。
    static func modelDir(_ model: ImgModel) -> URL {
        let dl = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = dl.appendingPathComponent("MindModel/images/\(model.family.sharedDirKey)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 组件在本地应有的路径。普通组件平坦放在族目录下，避免 sd-cli 相对路径踩坑；
    /// LoRA 单独放进 loras/ 子目录——sd.cpp 的 --lora-model-dir 是「加载该目录下全部 LoRA」的
    /// 语义，混在权重目录里会把编码器也当 LoRA 去读。
    static func localURL(_ c: ImgComponent, model: ImgModel) -> URL {
        if c.role == .lora {
            let d = modelDir(model).appendingPathComponent("loras", isDirectory: true)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            return d.appendingPathComponent(c.fileName)
        }
        return modelDir(model).appendingPathComponent(c.fileName)
    }

    static func installedSize(_ c: ImgComponent, model: ImgModel) -> Int64? {
        let u = localURL(c, model: model)
        guard let v = try? u.resourceValues(forKeys: [.fileSizeKey]), let n = v.fileSize else { return nil }
        return Int64(n)
    }

    /// 文件是否已完整下载。判定标准：存在且大小不低于预期 90%
    /// （GGUF 的预期体积是 HF API 报告的近似值，允许少量误差，但截断的下载必须能被识别）。
    static func isReady(_ c: ImgComponent, model: ImgModel) -> Bool {
        guard let n = installedSize(c, model: model) else { return false }
        return n >= Int64(Double(c.bytes) * 0.9)
    }

    static func readyCount(_ m: ImgModel) -> Int {
        m.components.filter { isReady($0, model: m) }.count
    }

    static func isComplete(_ m: ImgModel) -> Bool {
        readyCount(m) == m.components.count
    }
}

// MARK: - 生成参数

struct ImgOptions: Equatable {
    var width = 1024
    var height = 1024
    var steps = 30
    var cfg = 3.0
    var seed = 42          // 负值表示每次随机
    var sampler = "euler"
    var batch = 1
    var negative = ""

    /// 尺寸必须是 sizeMultiple 的整数倍：2.1 要求 32 对齐，否则内部
    /// latent 与参考图的 token 映射对不上，会直接报错或出花屏。
    mutating func align(multiple: Int) {
        if multiple > 0 {
            width = max(multiple, (width / multiple) * multiple)
            height = max(multiple, (height / multiple) * multiple)
        }
    }
}

// MARK: - 生图状态与执行

/// 生图页的全部状态。独立成一个 ObservableObject 而不是并回 AppState：
/// 生成过程里每秒都在刷进度与日志，塞进 AppState 会让整窗口的无关视图跟着重算。
@MainActor
final class ImageGenState: ObservableObject {
    @Published var runtimePath: String? = ImgRuntime.binaryPath()
    @Published var runtimeVersion: String? = nil

    // 清单与选择
    @Published var selectedID: String = "moss-base-q4"
    /// 组件 id -> 0..1 下载进度（nil 表示未在下载）
    @Published var dlProgress: [String: Double] = [:]
    @Published var dlLabel: String = ""
    @Published var dlSpeed: String = ""
    /// 下载源（持久化到 UserDefaults）
    @Published var dlSource: String = UserDefaults.standard.string(forKey: "mm.imgsrc") ?? "mirror" {
        didSet { UserDefaults.standard.set(dlSource, forKey: "mm.imgsrc") }
    }
    /// 组件 id -> 简短状态（「校验中…」），与进度条分开显示
    @Published var dlStatus: [String: String] = [:]
    /// 已完成下载后触发一次重扫（体积/就绪判断依赖磁盘）
    @Published var diskTick = 0

    // 生成参数
    @Published var prompt = ""
    @Published var options = ImgOptions()
    @Published var running = false
    @Published var progress: Double = 0
    @Published var status = ""
    @Published var log = ""
    @Published var outputs: [URL] = []
    @Published var error: String?
    @Published var elapsed: Double = 0
    /// 最近一次实测的「每步秒数」及其当时的边长。用来代替拍脑袋的时间预估：
    /// MOSS-Image 实测 512² 为 3.0 s/步、1024² 为 19.4 s/步（相差 6.5 倍），
    /// 换算指数按实测拟合约 2.7 次方——接近注意力/线性的混合代价，不是线性的 2 倍。
    @Published var measured: (px: Int, secPerStep: Double)? = nil
    /// 本次运行中引擎最近报告的每步秒数（来自进度行的 s/it）。
    @Published var liveStepSec: Double = 0

    /// 按实测值外推到当前尺寸的预计耗时（秒）。没有实测值时返回 nil，界面不显示估算。
    var estimatedSeconds: Double? {
        guard let m = measured, m.secPerStep > 0, options.width > 0 else { return nil }
        let ratio = Double(options.width) / Double(m.px)
        return m.secPerStep * Double(options.steps) * pow(ratio, 2.7) * Double(max(1, options.batch))
    }
    /// 偏置：把权重常驻内存而不是每步搬来搬去。Apple Silicon 上统一内存，
    /// 常驻通常更快；显存吃紧时关掉更稳。
    @Published var offloadToCPU = false

    private var proc: Process?
    /// 上次生成结果目录（持久化）。重启应用后仍能看到上次出的图，
    /// 也方便截图/回归时直接展示已完成的界面状态。
    private let lastRunKey = "mm.imglastrun"
    private var cancelled = false
    private var startTime: Date?
    private var timer: Timer?

    init() {
        if let p = UserDefaults.standard.string(forKey: "mm.imglastrun") {
            let d = URL(fileURLWithPath: p)
            let files = (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil))?
                .filter { $0.pathExtension.lowercased() == "png" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
            if !files.isEmpty {
                outputs = files
                status = "上次生成 · \(files.count) 张"
            }
        }
    }

    var selected: ImgModel { ImgCatalog.byID(selectedID) ?? ImgCatalog.all[0] }

    func refreshRuntime() {
        runtimePath = ImgRuntime.binaryPath()
        runtimeVersion = ImgRuntime.version()
    }

    /// 切模型时把参数同步成该族的默认值。不这么做的话，用 MOSS 的 cfg 3.0 去跑
    /// Qwen-Image 2.1（官方要求 5.0）会明显糊，用户会以为是模型不行。
    func adoptDefaults(for m: ImgModel) {
        let d = m.effectiveDefaults
        options.steps = d.steps
        options.cfg = d.cfg
        options.sampler = d.sampler
        options.width = d.size
        options.height = d.size
        options.align(multiple: m.family.sizeMultiple)
    }

    /// 三档预设。不做的代价是可预期的：默认 1024²/30 步在这台机器上是 10 分钟，
    /// 用户第一次试就会以为坏了。
    enum Preset: String, CaseIterable {
        case draft = "草稿 512"
        case standard = "标准 768"
        case fine = "精修 1024"
        var size: Int {
            switch self { case .draft: return 512; case .standard: return 768; case .fine: return 1024 }
        }
        /// 步数按档位缩放，精修用的就是该族默认步数。
        func steps(base: Int) -> Int {
            switch self {
            case .draft: return max(8, base / 3)
            case .standard: return max(12, base * 2 / 3)
            case .fine: return base
            }
        }
    }

    var preset: Preset {
        if options.width <= 512 { return .draft }
        if options.width <= 768 { return .standard }
        return .fine
    }

    func apply(_ p: Preset, for m: ImgModel) {
        let base = m.effectiveDefaults
        options.width = p.size
        options.height = p.size
        options.steps = p.steps(base: base.steps)
        options.align(multiple: m.family.sizeMultiple)
    }

    func select(_ m: ImgModel) {
        selectedID = m.id
        adoptDefaults(for: m)
    }

    // MARK: 下载

    func downloadAll(_ m: ImgModel) {
        guard !dlProgress.values.contains(where: { $0 < 1 }) else { return }
        Task { await download(m, onlyMissing: true) }
    }

    func downloadComponent(_ c: ImgComponent, of m: ImgModel) {
        Task { await download(m, onlyMissing: true, restrictTo: c) }
    }

    /// 组件共用的会跳过：MOSS Base 与 SFT 共用同一份 Qwen3.5-9B 编码器与 VAE，
    /// 已下过的文件不重复下载（靠文件名判重，同一文件名即同一份权重）。
    private func download(_ m: ImgModel, onlyMissing: Bool, restrictTo: ImgComponent? = nil) async {
        let dir = ImgRuntime.modelDir(m)
        let loraDir = ImgRuntime.localURL(ImgComponent(role: .lora, repo: "-", path: "x", bytes: 0), model: m)
            .deletingLastPathComponent()
        var lastBytes: Int64 = 0
        var lastTime = Date()
        for c in m.components {
            if let r = restrictTo, r.id != c.id { continue }
            if onlyMissing && ImgRuntime.isReady(c, model: m) { continue }
            if Task.isCancelled { return }
            await MainActor.run {
                self.dlLabel = "\(c.role.label) · \(c.fileName)"
                self.dlProgress[c.id] = 0
            }
            let host = (ImgComponent.Source(rawValue: self.dlSource) ?? .mirror).effectiveHost
            let src = ImgComponent.Source(rawValue: self.dlSource) ?? .mirror
            let meta = await HFMeta.fetch(repo: c.repo, host: host)[c.path]
            do {
                let target = c.role == .lora ? loraDir : dir
                let saved = try await MSDownload.download(url: c.remoteURL(src), saveName: c.fileName, to: target) { recv, total in
                    Task { @MainActor in
                        let frac = total > 0 ? min(1, Double(recv) / Double(total)) : 0
                        self.dlProgress[c.id] = frac
                        let now = Date()
                        let dt = now.timeIntervalSince(lastTime)
                        if dt > 0.8 {
                            let bps = Double(recv - lastBytes) / dt
                            self.dlSpeed = String(format: "%.1f MB/s", bps / 1_048_576)
                            lastBytes = recv
                            lastTime = now
                        }
                    }
                }
                await MainActor.run {
                    self.dlStatus[c.id] = "校验中…"
                }
                if let bad = await Self.verify(c, at: saved, meta: meta) {
                    await MainActor.run {
                        self.dlProgress[c.id] = nil
                        self.dlStatus[c.id] = nil
                        self.error = "\(c.fileName) 校验失败：\(bad)。已保留文件，请重新下载该组件。"
                        self.dlLabel = ""
                    }
                    return
                }
                await MainActor.run {
                    self.dlProgress[c.id] = 1
                    self.dlStatus[c.id] = nil
                    self.diskTick += 1
                }
            } catch {
                await MainActor.run {
                    self.dlProgress[c.id] = nil
                    self.error = "下载 \(c.fileName) 失败：\(error.localizedDescription)"
                    self.dlLabel = ""
                }
                return
            }
        }
        await MainActor.run {
            self.dlLabel = ""
            self.dlSpeed = ""
            self.diskTick += 1
            self.toastOK = "\(m.title) 组件已齐，可以出图"
        }
    }

    @Published var toastOK: String?

    // MARK: 生成

    /// 组装命令行。参数名与 sd-cli 的 --help 一一对应，不做任何猜测性映射。
    func arguments(model m: ImgModel, to dir: URL) -> [String]? {
        var a: [String] = []
        for c in m.components {
            guard let flag = c.role.flag else { continue }
            a += [flag, ImgRuntime.localURL(c, model: m).path]
        }
        if m.components.contains(where: { $0.role == .lora }) {
            // LoRA 是目录语义（--lora-model-dir 会加载目录下全部 LoRA），不接受单文件路径。
            a += ["--lora-model-dir", ImgRuntime.modelDir(m).appendingPathComponent("loras").path]
        }
        var text = prompt.isEmpty ? "a photo of a red apple on a wooden table" : prompt
        if let trig = m.loraTrigger, !text.contains("<lora:") { text += " " + trig }
        a += ["-p", text]
        if !options.negative.isEmpty { a += ["-n", options.negative] }
        a += ["-W", "\(options.width)", "-H", "\(options.height)"]
        a += ["--steps", "\(options.steps)"]
        a += ["--cfg-scale", String(format: "%.2f", options.cfg)]
        a += ["--sampling-method", options.sampler]
        a += ["-s", "\(options.seed)"]
        if options.batch > 1 { a += ["-b", "\(options.batch)"] }
        if offloadToCPU { a += ["--offload-to-cpu"] }
        // 批量时用 %d 占位，sd.cpp 会生成 out1.png / out2.png；单张直接给固定名，
        // 免得留下 out_%d 这种占位文件名。
        let pattern = options.batch > 1 ? "out_%d.png" : "out.png"
        a += ["-o", dir.appendingPathComponent(pattern).path]
        return a
    }

    func generate() {
        guard !running else { return }
        // 先清空上一次的产物与错误。下面有若干「守卫失败直接 return」的分支，
        // 若不清，界面上会留着上一轮的图，无人值守判定也会把失败读成成功。
        outputs = []
        error = nil
        progress = 0
        liveStepSec = 0
        let m = selected
        guard let bin = runtimePath ?? ImgRuntime.binaryPath() else {
            error = "找不到生图运行时 sd-cli。请重新构建应用（./build.sh），或在「运行时」卡片里点安装。"
            return
        }
        let missing = m.components.filter { !ImgRuntime.isReady($0, model: m) }
        guard missing.isEmpty else {
            error = "还缺 \(missing.count) 个组件：\(missing.map { $0.role.label }.joined(separator: "、"))"
            return
        }
        let stamp = Int(Date().timeIntervalSince1970)
        let dir = ImgRuntime.modelDir(m).appendingPathComponent("runs/\(stamp)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let args = arguments(model: m, to: dir) else { return }

        running = true
        cancelled = false
        progress = 0
        status = "载入权重…"
        log = ""
        outputs = []
        error = nil
        startTime = Date()
        elapsed = 0

        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        // 权重与 Metal 缓存都放在模型目录，避免往 ~/.cache 里塞几十 GB 别人找不到的中间件。
        env["TMPDIR"] = ImgRuntime.modelDir(m).path
        // sd.cpp 的进度条只在 stdout 是 TTY、且 TERM 不是 dumb、列宽 ≥52 时才打印
        // （console_output.cpp: console_columns() 走 ioctl(TIOCGWINSZ)，管道下返回 0 直接跳过）。
        // GUI 启动的应用环境里 TERM 常常为空，所以这里显式给。
        env["TERM"] = "xterm-256color"
        p.environment = env

        // 自己开伪终端而不是套 /usr/bin/script：script 会继承调用方的窗口尺寸，
        // 从 GUI 启动时尺寸可能是 0，于是「看起来跑了但一行进度都没有」。
        // 这里直接把列宽钉成 120，进度条一定打得出来。
        var master: Int32 = -1
        var slave: Int32 = -1
        var ws = winsize(ws_row: 40, ws_col: 120, ws_xpixel: 0, ws_ypixel: 0)
        let ptyOK = openpty(&master, &slave, nil, nil, &ws) == 0
        let readHandle: FileHandle
        /// 从设备句柄：必须在子进程 fork 之后再关，提前关会让子进程拿到一个空 fd。
        /// 注意不能用 defer —— defer 的作用域是所在代码块，会在 if 结束时立刻触发。
        var slaveToClose: FileHandle? = nil
        if ptyOK {
            let slaveFH = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
            p.standardOutput = slaveFH
            p.standardError = slaveFH
            readHandle = FileHandle(fileDescriptor: master, closeOnDealloc: true)
            // 子进程继承 slave 后，父进程这份必须关掉，否则 master 永远读不到 EOF。
            // 这里只登记，真正关闭放在 p.run() 之后。
            slaveToClose = slaveFH
        } else {
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            readHandle = pipe.fileHandleForReading
        }
        proc = p

        let steps = options.steps
        readHandle.readabilityHandler = { fh in
            let d = fh.availableData
            if d.isEmpty {
                fh.readabilityHandler = nil
                return
            }
            guard let s = String(data: d, encoding: .utf8) else { return }
            Task { @MainActor in self.ingest(s, steps: steps) }
        }
        p.terminationHandler = { proc in
            Task { @MainActor in self.finish(exit: proc.terminationStatus, dir: dir) }
        }
        do {
            try p.run()
        } catch {
            running = false
            slaveToClose?.closeFile()
            self.error = "启动失败：\(error.localizedDescription)"
            return
        }
        // 子进程已 fork，父进程手上这份从设备句柄可以关了。
        slaveToClose?.closeFile()

        // 秒表：sd.cpp 不保证按固定间隔打印进度，器壁靠定时器兜住「看起来卡住」的体感。
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor in
                guard let t = self.startTime else { return }
                self.elapsed = Date().timeIntervalSince(t)
            }
        }
    }

    /// 从 sd.cpp 的输出里抽进度。它只打人类可读日志（形如
    /// `[INFO ] sampling: 12/30` 或 `step 12/30`），没有结构化进度事件，
    /// 所以这里对 `N/M` 做匹配，M 必须等于本次步数才算。
    private func ingest(_ chunk: String, steps: Int) {
        // pty 会把 ANSI 转义、光标隐藏、清行控制符一并送进来，先剔掉再解析，
        // 否则日志区会显示成一堆乱码，截图里也不好看。
        let cleaned = Self.stripANSI(chunk)
        log += cleaned
        if log.count > 200_000 { log = String(log.suffix(120_000)) }
        // 进度行用 \r 原地刷新，日志行用 \n，两种都要当分隔符。
        let lines = cleaned.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
        for line in lines {
            let s = String(line)
            if s.contains("load") || s.contains("Loading") { if progress < 0.05 { status = "载入权重…" } }
            // N/M
            let parts = s.split(separator: " ").map(String.init)
            for tok in parts {
                let bits = tok.split(separator: "/")
                if bits.count == 2, let n = Int(bits[0]), let d = Int(bits[1]), d == steps, n <= d {
                    progress = max(progress, Double(n) / Double(max(d, 1)))
                    status = "采样 \(n)/\(d)"
                }
                if tok.hasSuffix("%"), let v = Double(tok.dropLast()) {
                    progress = max(progress, min(0.99, v / 100))
                }
                // 引擎自己报的 s/it 才是真实每步耗时。用「总耗时 ÷ 步数」会把权重加载
                // （9 GB 约 5-20 秒）摊进去，同样的 10 步可能报出 1.7 或 3.8 两个数字。
                if tok.hasSuffix("s/it"), let v = Double(tok.dropLast(4)), v > 0 {
                    self.liveStepSec = v
                }
                if tok.hasSuffix("it/s"), let v = Double(tok.dropLast(4)), v > 0 {
                    self.liveStepSec = 1 / v
                }
            }
            if s.contains("decod") || s.contains("VAE") { status = "解码 VAE…" }
        }
    }

    /// 去掉 CSI / OSC 转义序列。手写而不是引第三方：只处理 \x1b[ 与 \x1b] 两类，
    /// 对 sd.cpp 的输出足够，且行为完全可预期。
    nonisolated static func stripANSI(_ s: String) -> String {
        var out = String()
        out.reserveCapacity(s.count)
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "\u{1B}" {
                var j = s.index(after: i)
                if j < s.endIndex, s[j] == "[" || s[j] == "]" {
                    let isOSC = s[j] == "]"
                    j = s.index(after: j)
                    while j < s.endIndex {
                        let d = s[j]
                        if isOSC ? (d == "\u{7}") : (d.isLetter) { j = s.index(after: j); break }
                        j = s.index(after: j)
                    }
                    i = j
                    continue
                }
                i = s.index(after: i)
                continue
            }
            if c == "\r" { i = s.index(after: i); continue }
            out.append(c)
            i = s.index(after: i)
        }
        return out
    }

    private func finish(exit: Int32, dir: URL) {
        timer?.invalidate()
        timer = nil
        proc = nil
        running = false
        if cancelled {
            status = "已取消"
            return
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension.lowercased() == "png" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        outputs = files
        // 以产物为准：script 包装后退出码不保证透传，而「有没有 PNG 落盘」不会骗人。
        if !files.isEmpty {
            progress = 1
            UserDefaults.standard.set(dir.path, forKey: lastRunKey)
            let per = liveStepSec > 0 ? liveStepSec : (options.steps > 0 ? elapsed / Double(options.steps) : 0)
            if per > 0 { measured = (px: options.width, secPerStep: per) }
            status = "完成 · \(String(format: "%.1f", elapsed))s · \(files.count) 张 · \(String(format: "%.1f", per))s/步"
            return
        }
        if exit != 0 {
            status = "失败（退出码 \(exit)）"
            // 只摘最后几行有信息量的错误，避免把整段日志塞进对话框
            let tail = log.split(separator: "\n").suffix(6).joined(separator: "\n")
            error = tail.isEmpty ? "sd-cli 退出码 \(exit)" : tail
            return
        }
        progress = 1
        status = "完成 · \(String(format: "%.1f", elapsed))s · \(files.count) 张"
    }

    func cancel() {
        cancelled = true
        proc?.terminate()
        timer?.invalidate()
        timer = nil
        running = false
        status = "已取消"
    }

    /// 打开本次生成的目录（在 Finder 里看原图比在应用里缩放看更靠谱）。
    func revealOutputs() {
        guard let d = outputs.first?.deletingLastPathComponent() else { return }
        NSWorkspace.shared.open(d)
    }
}

// MARK: - 无人值守出图（回归与船前自测用）

extension ImageGenState {
    /// `MM_IMG=<模型 id>` 启动即真跑一次出图，结果打印成一行定界文本。
    /// 存在的理由：出图问题（权重不匹配、日志里才有的报错）在界面上表现为「一直转圈」，
    /// 光靠点界面既慢又不可复现。这条通路与界面走的是同一套 arguments / 同一套解析。
    func autoRun(modelID: String, prompt: String, exitWhenDone: Bool, preset: String? = nil, timeout: Double = 1800) {
        guard let m = ImgCatalog.byID(modelID) ?? ImgCatalog.all.first(where: { $0.id == modelID }) else {
            print("MM_IMG_RESULT NOTFOUND \(modelID)")
            fflush(stdout)
            if exitWhenDone { exit(2) }
            return
        }
        select(m)
        if let ps = preset, let p = Preset.allCases.first(where: { $0.rawValue.hasPrefix(ps) }) {
            apply(p, for: m)
        }
        self.prompt = prompt
        print("MM_IMG_START \(m.id) ready=\(ImgRuntime.readyCount(m))/\(m.components.count)")
        fflush(stdout)
        generate()

        let deadline = Date().addingTimeInterval(timeout)
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { t in
            Task { @MainActor in
                if self.running && Date() < deadline { return }
                t.invalidate()
                if self.running { self.cancel() }
                let ok = self.error == nil && !self.outputs.isEmpty
                let first = self.outputs.first?.path ?? "-"
                let e = self.error?.replacingOccurrences(of: "\n", with: " ⏎ ") ?? "-"
                print("MM_IMG_RESULT \(ok ? "OK" : "FAIL") model=\(m.id) files=\(self.outputs.count) path=\(first) elapsed=\(String(format: "%.1f", self.elapsed))s error=\(e)")
                fflush(stdout)
                if exitWhenDone { exit(ok ? 0 : 1) }
            }
        }
    }
}

// MARK: - 下载完整性校验

/// 从 HuggingFace 仓库元数据里取每个文件的真实体积与 LFS sha256。
/// 为什么不在清单里写死哈希：仓库会更新（同一文件名换内容），写死的哈希过几天就会
/// 把正常文件判成损坏。每次下载后现取现比，永远对得上当前仓库。
enum HFMeta {
    struct FileMeta {
        let size: Int64
        let sha256: String?
    }

    static func fetch(repo: String, host: String = "https://huggingface.co") async -> [String: FileMeta] {
        guard let url = URL(string: "\(host)/api/models/\(repo)/tree/main?recursive=true") else { return [:] }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
            var out: [String: FileMeta] = [:]
            for f in arr {
                guard let p = f["path"] as? String else { continue }
                let size = (f["size"] as? NSNumber)?.int64Value ?? 0
                let lfs = f["lfs"] as? [String: Any]
                let sha = (lfs?["oid"] as? String) ?? (f["oid"] as? String)
                out[p] = FileMeta(size: size, sha256: sha)
            }
            return out
        } catch {
            return [:]
        }
    }

    /// 流式计算 sha256。5 GB 大约 10 秒，放在后台线程做，不占主线程。
    static func sha256(of path: String) -> String? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        var hasher = SHA256()
        while true {
            let d = fh.readData(ofLength: 4 << 20)
            if d.isEmpty { break }
            hasher.update(data: d)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension ImageGenState {
    /// 下载后复核：体积必须精确相等（截断下载是生图最常见的「莫名报错」来源），
    /// 有 sha256 时再比哈希。返回 nil 表示通过，否则返回人可读的失败原因。
    nonisolated static func verify(_ c: ImgComponent, at url: URL, meta: HFMeta.FileMeta?) async -> String? {
        guard let n = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
            return "文件未落盘"
        }
        if let expect = meta?.size, expect > 0, Int64(n) != expect {
            return "体积不符：本地 \(n) 字节，远端 \(expect) 字节（下载被截断）"
        }
        guard let want = meta?.sha256, !want.isEmpty else { return nil }
        let got = await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: HFMeta.sha256(of: url.path))
            }
        }
        if got == nil { return "无法读取文件校验哈希" }
        if got!.lowercased() != want.lowercased() {
            return "sha256 不匹配：本地 \(got!.prefix(12))… 远端 \(want.prefix(12))…"
        }
        return nil
    }
}
