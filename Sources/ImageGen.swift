import Foundation
import SwiftUI
import AppKit
import ImageIO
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

    /// 各族的采样默认值。步数/cfg/尺寸来自 stable-diffusion.cpp 对应模型的官方示例文档，
    /// 不是猜的：换族必须换 cfg，否则出图会糊或过曝。
    ///
    /// 采样器则来自本机实测（同种子、同提示词、中心 256² 原生裁切的细节指数）：
    /// 768²/20 步下 euler 0.083 → dpm++2m 0.147（+77%）；
    /// 1024²/30 步下 euler 0.100 → dpm++2m 0.145（+45%），耗时 328s vs 324s 基本持平。
    /// Qwen-21 也已实测（768²/23 步，cfg 5.0，种子 42）：euler 0.0447 → dpm++2m 0.0524（+17%），
    /// 且更快（531.6s → 475.6s）。所以 Qwen-21 也改 dpm++2m。
    /// Qwen-1.0 族仍未做对照，保留引擎默认 euler。
    var defaults: (steps: Int, cfg: Double, sampler: String, size: Int) {
        switch self {
        case .mossBase, .mossSFT: return (30, 3.0, "dpm++2m", 1024)
        case .qwen21: return (35, 5.0, "dpm++2m", 1024)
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
    /// 本机产物：由别的组件在本机合并/转换得到，不存在于任何仓库。
    /// 这类组件不能下载，也不该参与「体积对不上」的校验——`bytes` 只是合并目标的估计值。
    var localArtifact: Bool = false
    /// 只作合并原料的 LoRA：要被融进权重，但生成时**不能**再挂进提示词。
    /// 若不加这个区分，「彻底版」条目会在 --lora-model-dir 与 <lora:...> 上重复施加一次。
    var mergeInputOnly: Bool = false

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
        /// 回退源。去审查类仓库是 MindModel 的立身之本，而 hf-mirror 会以
        /// 「This repository is unavailable under this site's content policy」
        /// 直接 403 掉它们（实测：同一文件镜像 403 / 64 字节，官方直连 200 / 6.3 MB/s）。
        /// 所以镜像失败时必须有直连兜底，否则这个功能在镜像源下完全不可用。
        var fallback: Source { self == .mirror ? .direct : .mirror }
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
/// 本机合并配方：把某个源模型上的 LoRA 融进去噪器权重，产出一个「彻底版」独立 GGUF。
///
/// 为什么要这么做：社区的去审查产物基本都以 LoRA 形式发布，生成时要在提示词里挂
/// `<lora:名:权重>` 才生效，换提示词、换模型、换工具就全丢。合并进权重之后，
/// 去审查是**权重本身**的属性，不依赖任何触发词，也不怕以后换前端。
///
/// sd.cpp 的 `-M convert` 支持这条路：源码里 `has_active_loras()` 为真时会把整个模型
/// 载入内存、应用 LoRA、再导出（src/convert.cpp）。
struct ImgMerge: Equatable {
    /// 提供去噪器权重（以及共用编码器/VAE）的源模型 id
    let sourceModelID: String
    /// 融合强度。不要随手写 1.0：作者发布「已合并版」时用的强度才是基准，
    /// 例如 MOSS 去审查 LoRA 的 merge_info.json 写的是 0.8（checkpoint 1750）。
    /// 强度不同，画面风格与「过不过度」差别很明显。
    var loraScale: Double = 1.0
}

struct ImgModel: Identifiable, Equatable {
    let id: String
    let title: String
    let family: ImgFamily
    let tier: ImgTier
    let license: String
    let licenseNote: String
    let components: [ImgComponent]
    /// 非空表示这套权重不是下载来的，而是由 `sourceModelID` + 一个 LoRA 在本机合并而成。
    var merge: ImgMerge? = nil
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
    /// 采样器覆盖。少步蒸馏模型对采样器是敏感的：实测 8 步蒸馏配 dpm++2m 会过饱和、
    /// 发脆、树叶变噪点，配 euler 才干净。所以这类条目必须把采样器钉死，
    /// 不能跟着族默认走——族默认会随优化调整，钉不死就会在某次调整后悄悄劣化。
    var samplerOverride: String? = nil

    /// 实际生效的采样默认值。
    var effectiveDefaults: (steps: Int, cfg: Double, sampler: String, size: Int) {
        var d = family.defaults
        if let s = stepsOverride { d.steps = s }
        if let c = cfgOverride { d.cfg = c }
        if let m = samplerOverride { d.sampler = m }
        return d
    }

    /// 生成时真正要挂的 LoRA。合并原料（`mergeInputOnly`）不算——它已经在权重里了。
    var runtimeLora: ImgComponent? {
        components.first { $0.role == .lora && !$0.mergeInputOnly }
    }

    /// 挂在提示词里的 LoRA 引用。sd.cpp 的 --lora-model-dir 只是解析目录，
    /// 不写 <lora:名:权重> 就完全不生效（实测无任何 LoRA 日志）。
    var loraTrigger: String? {
        guard let l = runtimeLora else { return nil }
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
            note: "把 30 步压到 8 步、cfg 1.0，768² 实测 56 秒（常规 20 步要 136 秒），画面干净但纹理略柔。注意两点：① 作者原始配方还需要 time_embedding 替换与自定义 data-space DMD 采样器，sd.cpp 这两样都没有，这里走的是普通 LoRA 通道——格式兼容（756/756 张量全部命中），但不是作者原始配方；② **必须配 euler**，换成 dpm++2m 会过饱和、发脆、树叶变噪点（实测对比度 63.4 vs 55.2，天空出现色块），不要因为「看着更锐」就用。",
            evidence: "实测：sd-cli 报「diffusion: (756 / 756) LoRA tensors have been applied」；512²/8 步/cfg 1.0 用时 16 秒出图。",
            commercialUse: true,
            stepsOverride: 8,
            cfgOverride: 1.0,
            samplerOverride: "euler"),

        // ── MOSS-Image 去审查（本机合并成独立权重）────────────────────────
        // 这条不是「下载」，是「原料 + 配方」：把社区 LoRA 按作者强度融进去噪器，
        // 产出不依赖任何提示词的独立 GGUF。合并两步走（f16 → 8 位），原因见 mergeModel。
        ImgModel(
            id: "moss-sft-uncensored-merged-q8",
            title: "MOSS-Image SFT 去审查 · 权重已合并 Q8_0",
            family: .mossSFT,
            tier: .weightTuned,
            license: "Apache-2.0",
            licenseNote: "可商用",
            components: [
                ImgComponent(role: .diffusion,
                             repo: "local/merge",
                             path: "MOSS-Image-SFT-Q8_0-CF-Merged.gguf",
                             bytes: 5_634_063_456,
                             localArtifact: true),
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
                // 合并原料。生成时不再挂进提示词——它已经融在权重里了。
                ImgComponent(role: .lora,
                             repo: "axiomofmind/Moss-image-nsfw-uncensored-lora",
                             path: "MOSS-Image-NSFW-Uncensored-LoRA-ComfyUI.safetensors",
                             bytes: 74_379_592,
                             localName: "moss-nsfw-uncensored.safetensors",
                             mergeInputOnly: true),
            ],
            merge: ImgMerge(sourceModelID: "moss-sft-q4", loraScale: 0.8),
            note: "社区去审查 LoRA（axiomofmind，504 个适配张量 / 252 层）按作者强度 0.8 融进去噪器，导出独立 GGUF——去审查是权重本身的属性，不写触发词也生效，换前端/换提示词都不会丢。必须落在 8 位：同种子逐像素比对，Q8_0 相对原版差异 16.46（与运行时挂 LoRA 的 16.36 一致），Q6_K 掉到 13.35，Q4_K 只剩 2.08——4 位档的量化步长比 LoRA 增量大，效果被整段抹平。代价是比 Q4_K 多约 2.3 GB。作者另附推荐触发词 moss_xvstyle，合并版不依赖它。",
            evidence: "作者 merge_info.json：source=OpenMOSS-Team/MOSS-Image-SFT、lora_scale=0.8、checkpoint 1750/2000、adapter_tensors=504、validation 30 步 / guidance 3.0 / 1024²。本机实测：sd-cli -M convert 两步法，退出码 0；融合版可直接出图，逐像素差异见 note。",
            commercialUse: true),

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
    /// LoRA 单独放进 loras/ 子目录。注意 `--lora-model-dir` **只是「解析相对路径的基准目录」**，
    /// 并不会自动加载目录下的所有 LoRA（实测：只给 --lora-model-dir 而不写 `<lora:名:权重>`，
    /// 日志里一行 LoRA 都没有）。之所以仍要单独放子目录，是为了让提示词里的名字与文件名
    /// 一一对应，不跟编码器/VAE 混在一起。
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
        // 本机产物没有可供对账的官方体积：`bytes` 只是个估计值，允许一半的偏差，
        // 只用来拦住「convert 写到一半就被杀掉」留下的半截文件。
        if c.localArtifact { return n > 0 && n >= Int64(Double(c.bytes) * 0.5) }
        return n >= Int64(Double(c.bytes) * 0.9)
    }

    /// 本机合并产物的落盘位置。和源模型同目录——共用编码器与 VAE 才不会各存一份。
    static func mergedOutput(_ m: ImgModel) -> URL? {
        guard let c = m.components.first(where: { $0.localArtifact }) else { return nil }
        return modelDir(m).appendingPathComponent(c.fileName)
    }

    /// 合并产物的预期体积（只用于展示与「半截文件」判定）。
    static func mergeTargetBytes(_ m: ImgModel) -> Int64 {
        m.components.first(where: { $0.localArtifact })?.bytes ?? 0
    }

    /// 从权重文件名推 sd.cpp 的量化档位名。llama.cpp 的 `Q4_K_M` 是「混合档」的命名习惯，
    /// ggml 里只有 `Q4_K` 一种类型，所以 M / S 后缀一律折到主档。
    static func quantTag(_ fileName: String) -> String? {
        let u = fileName.uppercased()
        let table: [(String, String)] = [
            ("Q8_0", "q8_0"), ("Q6_K", "q6_K"), ("Q5_K", "q5_K"),
            ("Q4_K", "q4_K"), ("Q3_K", "q3_K"), ("Q2_K", "q2_K"),
        ]
        for (needle, tag) in table where u.contains(needle) { return tag }
        if u.contains("F16") || u.contains("BF16") { return "f16" }
        // 认不出来就不传 --type，让 sd.cpp 沿用源文件的类型，而不是猜一个可能爆内存的档位
        return nil
    }

    static func readyCount(_ m: ImgModel) -> Int {
        m.components.filter { isReady($0, model: m) }.count
    }

    static func isComplete(_ m: ImgModel) -> Bool {
        readyCount(m) == m.components.count
    }
}

// MARK: - 生成参数

/// 生图页的两种工作方式。这不是同一件事的两个选项，起点完全不同：
/// 文生图从纯噪声起步；改图从一张**已有像素**起步（img2img），
/// 再叠一张遮罩把改动限制在涂过的区域。
enum ImgMode: String, CaseIterable {
    case generate = "文生图"
    case edit = "改图"
}

struct ImgOptions: Equatable {
    var width = 1024
    var height = 1024
    var steps = 30
    var cfg = 3.0
    var seed = 42          // 负值表示每次随机
    var sampler = "euler"
    /// 空串 = 用引擎默认调度器。sd.cpp 的 sigma 调度（karras / exponential / ays）
    /// 会改变噪声在各步的分配，对「细节有没有被摊平」影响很大，必须能选。
    var scheduler = ""
    /// 高清重绘（hires fix）倍率，0 表示关闭。做法是先在首轮尺寸构图，
    /// 再把 latent 放大、用较低强度重新去噪一遍补细节——这是「细节发软」的正解，
    /// 比单纯把步数拉满更有效，因为细节来自第二遍的额外采样，不是来自更多步。
    var hiresScale: Double = 0
    var hiresStrength: Double = 0.5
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

/// 出图命令行的**唯一**构造点。界面（`ImageGenState.arguments`）与智能体
/// （`ImgAgentTool`）都走这里。
///
/// 为什么必须只有一个：两边各写一份的后果是「界面能出图、智能体出不来」，
/// 而失败样子只是「工具调用返回错误」，看不出是谁漏了哪个 flag。
enum ImgArgs {

    /// 按画质档位推出参数。步数规则复用 `Preset.steps(base:)`、族默认复用
    /// `effectiveDefaults`，不在这里重写数字——重写就会与界面悄悄分叉。
    static func options(for m: ImgModel, preset: ImageGenState.Preset = .standard) -> ImgOptions {
        var o = ImgOptions()
        let d = m.effectiveDefaults
        o.width = preset.size
        o.height = preset.size
        o.steps = m.stepsOverride != nil ? d.steps : preset.steps(base: d.steps)
        o.cfg = d.cfg
        o.sampler = d.sampler
        o.align(multiple: m.family.sizeMultiple)
        return o
    }

    static func build(model m: ImgModel, prompt raw: String, options o: ImgOptions,
                      dir: URL, initImage: URL? = nil, mask: URL? = nil,
                      strength: Double = 0.75, offloadToCPU: Bool = false) -> [String] {
        var a: [String] = []
        for c in m.components {
            guard let flag = c.role.flag else { continue }
            a += [flag, ImgRuntime.localURL(c, model: m).path]
        }
        if m.runtimeLora != nil {
            // --lora-model-dir 只给「解析基准目录」，真正加载由提示词里的 <lora:名:权重> 触发
            a += ["--lora-model-dir", ImgRuntime.modelDir(m).appendingPathComponent("loras").path]
        }
        var text = raw.isEmpty ? "a photo of a red apple on a wooden table" : raw
        if let trig = m.loraTrigger, !text.contains("<lora:") { text += " " + trig }
        a += ["-p", text]
        if !o.negative.isEmpty { a += ["-n", o.negative] }
        if let i = initImage { a += ["-i", i.path] }
        if let k = mask { a += ["--mask", k.path] }
        a += ["-W", "\(o.width)", "-H", "\(o.height)"]
        a += ["--steps", "\(o.steps)"]
        a += ["--cfg-scale", String(format: "%.2f", o.cfg)]
        a += ["--sampling-method", o.sampler]
        if !o.scheduler.isEmpty { a += ["--scheduler", o.scheduler] }
        if initImage != nil { a += ["--strength", String(format: "%.2f", strength)] }
        if o.hiresScale > 1 && initImage == nil {
            a += ["--hires"]
            a += ["--hires-scale", String(format: "%.2f", o.hiresScale)]
            a += ["--hires-denoising-strength", String(format: "%.2f", o.hiresStrength)]
            a += ["--hires-steps", "\(max(8, Int(Double(o.steps) * 0.6)))"]
        }
        a += ["-s", "\(o.seed)"]
        if o.batch > 1 { a += ["-b", "\(o.batch)"] }
        if offloadToCPU { a += ["--offload-to-cpu"] }
        let pattern = o.batch > 1 ? "out_%d.png" : "out.png"
        a += ["-o", dir.appendingPathComponent(pattern).path]
        return a
    }
}

/// 生图页的全部状态。独立成一个 ObservableObject 而不是并回 AppState：
/// 生成过程里每秒都在刷进度与日志，塞进 AppState 会让整窗口的无关视图跟着重算。
@MainActor
final class ImageGenState: ObservableObject {
    @Published var runtimePath: String? = ImgRuntime.binaryPath()
    @Published var runtimeVersion: String? = nil

    /// 启动时必须按默认选中项灌一次族默认值。否则界面上「采样」会停在 ImgOptions 的
    /// 出厂值 euler，而族默认已是 dpm++2m——参数面板显示的值就是实际会用的值，
    /// 两者不一致等于在骗人（实测 euler 比 dpm++2m 细节低 45%）。
    /// 不用 `init()` 而是惰性灌入：显式 `init()` 会与编译器为全默认属性合成的默认
    /// 初始化器撞在一起，报 ambiguous use of 'init()'。
    private var defaultsSeeded = false
    func seedDefaultsIfNeeded() {
        guard !defaultsSeeded else { return }
        defaultsSeeded = true
        // 先恢复上次选的权重，再灌族默认值——顺序反过来会把恢复的值覆盖掉
        if let saved = UserDefaults.standard.string(forKey: "mm.imggen.model"),
           ImgCatalog.byID(saved) != nil {
            selectedID = saved
        }
        adoptDefaults(for: selected)
        // 启动落在「标准 768」而不是族默认的 1024²/30 步。
        // 理由不是省事，是实测：768²/20 步 dpm++2m 的每单位面积细节指数 0.147，
        // 与 1024²/30 步的 0.145 持平，但耗时 136s vs 324s（2.4 倍差）。
        // 1024 多出来的像素买的是「画幅更大」，不是「纹理更细」。
        // 用户想要大图，点一下「精修 1024」即可，但不必默认就付这个时间。
        apply(.standard, for: selected)
        // 截图回归用：MM_IMG_MODE=edit 直接落在改图面板；MM_IMG_BASE=<图片路径>
        // 顺带把底图填上并涂一块示例遮罩，快照里才能看到真实版式。
        if ProcessInfo.processInfo.environment["MM_IMG_MODE"] == "edit" { enter(mode: .edit) }
        if let b = ProcessInfo.processInfo.environment["MM_IMG_BASE"], !b.isEmpty {
            enter(mode: .edit)
            loadEditImage(url: URL(fileURLWithPath: b))
            maskStrokes = MaskStroke.fill(rect: CGRect(x: 0.30, y: 0.42, width: 0.32, height: 0.20))
        }
    }

    /// 所有笔迹的外接框（归一化）。只用于截图示意与「涂了多大一片」的粗判，
    /// 不参与生成——真正喂给引擎的是逐笔渲染出的遮罩 PNG。
    var maskBounds: CGRect? {
        var box: CGRect?
        for s in maskStrokes {
            let r = s.radius
            for p in s.points {
                let c = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
                box = box.map { $0.union(c) } ?? c
            }
        }
        guard let b = box else { return nil }
        return b.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    // 清单与选择
    /// 选中的权重落盘。这不只是"记住上次"：智能体挑模型时也读它
    /// （`ImgAgentTool.pickModel`），否则 agent 会按清单顺序抓一套，
    /// 和你手上正在用的那套对不上，出来的图风格莫名其妙。
    @Published var selectedID: String = "moss-base-q4" {
        didSet { UserDefaults.standard.set(selectedID, forKey: "mm.imggen.model") }
    }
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

    // MARK: 改图（img2img + 遮罩）

    @Published var mode: ImgMode = .generate
    /// 底图。URL 给 sd-cli（`-i`），NSImage 给画布——两者必须来自同一份像素，
    /// 否则「涂的位置」和「实际改的位置」会错开。
    @Published var editImageURL: URL?
    @Published var editImage: NSImage?
    /// 底图的原始像素尺寸。遮罩要按这个尺寸导出，不能按屏幕上的显示尺寸。
    @Published var editPixel = CGSize.zero
    @Published var maskStrokes: [MaskStroke] = []
    /// 笔刷半径，归一化（相对底图宽度）。0.06 画在 1024 图上约 61 px。
    @Published var brushRadius: CGFloat = 0.06
    /// 画布工具：画笔（自由涂）或框选（拖一个矩形，一次成块）。
    @Published var maskTool: MaskTool = .brush
    /// 去噪强度。sd.cpp 默认 0.75。这是改图的唯一「力度」旋钮：
    /// 太低改不动（残影还在），太高等于几乎重画整幅。
    @Published var strength: Double = 0.75
    /// 上一次真跑用的遮罩文件，出图后用来做「遮罩内/外差异」自检。
    @Published var lastMaskURL: URL?
    /// 改图自检结论（一句话）。文生图模式下为 nil。
    @Published var editReport: String?
    /// 本次 run 实际喂给 `-i` 的底图路径（通常是 run 目录里的副本）。
    @Published var lastInitURL: URL?

    /// 遮罩是否够用。空遮罩提交会得到「什么都没改」的结果，而且不报错——
    /// 这种静默失败最费时间，所以在跑之前就拦住。
    var editReady: Bool {
        editImageURL != nil && !maskStrokes.isEmpty && editImage != nil
    }

    /// 读图片的**像素**尺寸。不能直接用 `image.size`：那是点（point），
    /// 在 2x 屏上 Retina 图片的 size 只有实际像素的一半，遮罩会缩成一半大小。
    /// 实现放在 `ImgDiff`（非 MainActor），这样渲染与自检两条路用的是同一个读数。
    static func pixelSize(of url: URL) -> CGSize? { ImgDiff.pixelSize(of: url) }

    /// 取整到 step 的最近倍数。用「最近」而不是「向下取整」：
    /// 向下取整会让 1000 px 的底图变成 960，形状被压扁 4%；
    /// 取最近只差 0.6%，肉眼看不出来。
    static func aligned(_ v: Int, to step: Int) -> Int {
        guard step > 1 else { return v }
        return max(step, Int((Double(v) / Double(step)).rounded()) * step)
    }

    /// 切换工作方式。切到改图时把底图尺寸同步成参数面板——改图不能凭空决定尺寸，
    /// 尺寸由底图定，否则输出会被引擎拉伸，用户看到的是「改完变形了」。
    func enter(mode newMode: ImgMode) {
        mode = newMode
        if newMode == .edit {
            // 高清重绘在改图模式下没验证过（hires 的第二遍带 mask 分支存在但未实测），
            // 一律先关掉，避免「改一张图，时间翻倍还多出一个采样阶段」这种莫名体感。
            options.hiresScale = 0
            if let u = editImageURL { adoptSize(from: u) }
        }
    }

    /// 把参数面板的尺寸对齐到底图。底图尺寸不是 64 倍数时按最近倍数取整，
    /// 引擎会把底图重采样到这个尺寸（差 <1%，不影响观感）。
    private func adoptSize(from url: URL) {
        guard let px = Self.pixelSize(of: url) else { return }
        editPixel = px
        let m = selected.family.sizeMultiple
        options.width = Self.aligned(Int(px.width), to: m)
        options.height = Self.aligned(Int(px.height), to: m)
    }

    func loadEditImage(url: URL) {
        guard let img = NSImage(contentsOf: url) else {
            error = "读不出这张图：\(url.lastPathComponent)。支持 PNG / JPEG / HEIC 等系统可解码的格式。"
            return
        }
        editImageURL = url
        editImage = img
        // 换底图必须清遮罩：旧遮罩是按旧图坐标涂的，留着会涂到完全不相干的位置。
        maskStrokes = []
        error = nil
        adoptSize(from: url)
    }

    /// 拖进来的原始数据。必须落盘再走同一条路——sd-cli 要的是文件路径，
    /// 而且出问题时用户能直接去 Finder 里找到那张底图。
    func loadEditImage(data: Data) {
        let dir = ImgRuntime.modelDir(selected).appendingPathComponent("edits", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("base-\(Int(Date().timeIntervalSince1970)).png")
        guard let img = NSImage(data: data),
              let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            error = "这张图解码失败，换一张试试。"
            return
        }
        do {
            try png.write(to: f)
        } catch {
            self.error = "写底图失败：\(error.localizedDescription)"
            return
        }
        loadEditImage(url: f)
    }

    /// 「继续改这张」：把刚出的一张图直接拿来当下一轮的底图。
    func editAgain(from out: URL) {
        enter(mode: .edit)
        loadEditImage(url: out)
    }

    func undoStroke() {
        guard !maskStrokes.isEmpty else { return }
        maskStrokes.removeLast()
    }

    func clearMask() {
        maskStrokes.removeAll()
    }

    /// 改图模式的诊断。和画质诊断一样，只写「当前设置踩了哪个坑、代价是什么」。
    var editNotes: [String] {
        guard mode == .edit else { return [] }
        var out: [String] = []
        if editImageURL == nil {
            out.append("还没有底图。改图必须从一张已有图片起步——先「选择图片」，或出图后点「继续改这张」。")
            return out
        }
        if maskStrokes.isEmpty {
            out.append("还没有涂遮罩。用画笔把要改的地方涂红；不涂遮罩就只等于整图重绘。")
        }
        if strength < 0.5 {
            out.append(String(format: "强度 %.2f 偏低。这套不是 inpaint 专用模型，遮罩区靠 img2img 重画，强度低于 0.5 时改动常常只剩一点残影。", strength))
        }
        if strength > 0.9 {
            out.append(String(format: "强度 %.2f 已经接近「重画整幅」。遮罩外的区域也会跟着变，只有确实想大改时才用。", strength))
        }
        if options.hiresScale > 1 {
            out.append("改图模式下高清重绘不参与（参数里已忽略）。")
        }
        if editPixel.width > 0,
           Int(editPixel.width) != options.width || Int(editPixel.height) != options.height {
            out.append("底图 \(Int(editPixel.width))×\(Int(editPixel.height)) 不是 \(selected.family.sizeMultiple) 的倍数，输出会重采样为 \(options.width)×\(options.height)（形状差 <1%）。")
        }
        return out
    }

    /// 最近一次实测的「每步秒数」及其当时的边长。用来代替拍脑袋的时间预估：
    /// MOSS-Image 实测 512² 为 3.0 s/步、1024² 为 19.4 s/步（相差 6.5 倍），
    /// 换算指数按实测拟合约 2.7 次方——接近注意力/线性的混合代价，不是线性的 2 倍。
    @Published var measured: (px: Int, secPerStep: Double)? = nil
    /// `measured` 是哪套权重测出来的。**必须记**：不同族的每步耗时差好几倍
    /// （实测 MOSS 768² ≈ 6.8 s/步，Qwen-21 768² ≈ 20.7 s/步，差 3 倍），
    /// 拿 MOSS 的实测值去估 Qwen 的耗时，会把 8 分钟说成 2.5 分钟。
    @Published var measuredModelID: String?
    /// 本次运行中引擎最近报告的每步秒数（来自进度行的 s/it）。
    @Published var liveStepSec: Double = 0

    /// 耗时构成（秒）。sd.cpp 会分别打印 encode_prompt / sample / vae_decode 的耗时，
    /// 加载走 mmap 只要 1 秒左右。把它们分开显示，才能回答「为什么这么慢」——
    /// 实测采样占 95%，加载根本不是瓶颈，用户凭感觉容易怪到加载上。
    @Published var tEncode: Double = 0
    @Published var tSample: Double = 0
    @Published var tDecode: Double = 0
    @Published var tLoad: Double = 0

    /// 一句话总结时间花在哪。只报真实量到的阶段，没量到的不编。
    var costBreakdown: String? {
        var parts: [String] = []
        if tLoad > 0 { parts.append(String(format: "加载 %.1fs", tLoad)) }
        if tEncode > 0 { parts.append(String(format: "编码 %.1fs", tEncode)) }
        if tSample > 0 { parts.append(String(format: "采样 %.1fs", tSample)) }
        if tDecode > 0 { parts.append(String(format: "解码 %.1fs", tDecode)) }
        guard parts.count >= 2 else { return nil }
        let total = tLoad + tEncode + tSample + tDecode
        let share = total > 0 ? tSample / total * 100 : 0
        return parts.joined(separator: " · ") + String(format: "（采样占 %.0f%%）", share)
    }

    /// 按实测值外推到当前尺寸的预计耗时（秒）。没有实测值时返回 nil，界面不显示估算。
    /// 只有「实测值来自当前这套权重」时才给估算，跨模型外推是错的（见 measuredModelID）。
    var estimatedSeconds: Double? {
        guard let m = measured, m.secPerStep > 0, options.width > 0,
              measuredModelID == selectedID else { return nil }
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
                .filter { $0.pathExtension.lowercased() == "png" && $0.lastPathComponent.hasPrefix("out") }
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
        // 高清重绘在不同族上的支持情况没逐一验证过，换模型时一律关掉，
        // 免得「换了个模型，出图尺寸突然变成两倍、时间翻倍」这种莫名其妙的体感。
        options.hiresScale = 0
        options.scheduler = ""
        options.align(multiple: m.family.sizeMultiple)
        // 改图时尺寸由底图定。换模型会走到这里，若不回填就会悄悄把底图缩放成族默认尺寸，
        // 出图和原图对不齐，用户只会看到「改完变形了」。
        if mode == .edit, let u = editImageURL { adoptSize(from: u) }
    }

    /// 画质诊断。细节发软几乎总能在参数里找到确定原因，所以不写「建议提高质量」
    /// 这种废话，而是逐条指出当前设置踩了哪个坑、代价多少。
    var qualityNotes: [String] {
        var out: [String] = []
        let native = 1024
        if options.hiresScale <= 1 && options.width < 768 {
            out.append("边长 \(options.width) 低于这套模型的训练分辨率（\(native)）。DiT 在分布外尺寸上会丢掉高频结构，画面必然发软——这是目前最可能的原因，且与步数无关。")
        }
        if options.hiresScale <= 1 && options.steps < 20 {
            out.append("步数 \(options.steps) 偏少。去掉蒸馏的模型在 20 步以下常留下未收敛的糊斑；30 步是本族默认。")
        }
        if options.cfg < 2.0 {
            out.append("引导 \(String(format: "%.1f", options.cfg)) 偏低会让画面「自由发挥」，对细节是负作用。本族默认 3.0。")
        }
        // 实测否决：karras 在这族模型上会毁图——768²/20 步跑出来结构整个消失，
        // 只剩一片灰泥。它的「细节指数」反而飙升，因为指标是高频/对比度比值，
        // 对比度塌陷会把比值虚抬。这正是「看指标会被骗、必须看图」的例子。
        if !options.scheduler.isEmpty && options.scheduler != "discrete" {
            out.append("调度器 \(options.scheduler) 在 MOSS 这族上没有验证过。实测 karras 会直接毁图（结构消失、灰泥感），不要因为它「看起来更锐」就采用。")
        }
        if options.sampler == "euler" && options.steps < 20 {
            out.append("euler 在低步数下细节收敛慢。实测同尺寸同步数下 dpm++2m 的砌石/路面纹理明显更清楚。")
        }
        return out
    }

    /// 采样器白名单。sd.cpp 支持二十多种，但在这族模型上验证过的只有两个：
    /// euler（引擎默认，稳定）、dpm++2m（实测同尺寸同步数下细节明显更好）。
    /// 剩下的一律不列——列出来就等于暗示它可用，而没验证过的东西不该给用户。
    static let samplers = ["euler", "dpm++2m"]

    /// 三档预设。不做的代价是可预期的：默认 1024²/30 步在这台机器上是 10 分钟，
    /// 用户第一次试就会以为坏了。
    enum Preset: String, CaseIterable {
        // 预设标签必须诚实：512 只能看构图，不能看细节。
        case draft = "草稿 512（仅构图）"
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
        // 蒸馏模型的步数是模型固有属性，不是「画质档位」——8 步蒸馏的调度就是按 8 步训的，
        // 预设按比例放大成 12 步会破坏它的调度（配 cfg 1.0 时更容易发散）。
        // 这类条目只让预设改尺寸，不改步数。
        if m.stepsOverride != nil {
            options.steps = base.steps
        } else {
            options.steps = p.steps(base: base.steps)
        }
        options.align(multiple: m.family.sizeMultiple)
        // 档位在改图模式下改的只是步数，尺寸仍归底图管（见 generatePanel 的分支）。
        if mode == .edit, let u = editImageURL { adoptSize(from: u) }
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
            // 本机产物不从任何仓库下载——它由 mergeModel 现场合并出来。
            if c.localArtifact { continue }
            if let r = restrictTo, r.id != c.id { continue }
            if onlyMissing && ImgRuntime.isReady(c, model: m) { continue }
            if Task.isCancelled { return }
            await MainActor.run {
                self.dlLabel = "\(c.role.label) · \(c.fileName)"
                self.dlProgress[c.id] = 0
            }
            let preferred = ImgComponent.Source(rawValue: self.dlSource) ?? .mirror
            // 顺序：首选源 → 另一个源。只有当首选是镜像、且失败属于「镜像以内容政策拒绝」
            // 时才真的切直连；其它错误（断网、磁盘满）切源没有意义，只会掩盖原因。
            var ok = false
            var failure: String? = nil
            for src in [preferred, preferred.fallback] {
                if Task.isCancelled { return }
                if src != preferred {
                    // 换源必须换一份干净的目标文件：镜像拒绝时若留下 64 字节的
                    // 假文件，直连会带 Range 续传接在它后面，得到一个既不属于任何一方
                    // 的坏文件——体积对不上，而且下次还会被判成「已下载」。
                    try? FileManager.default.removeItem(at: targetFile(c, model: m, dir: dir, loraDir: loraDir))
                    await MainActor.run {
                        self.dlStatus[c.id] = "镜像拒绝，已切官方直连…"
                        self.dlProgress[c.id] = 0
                        self.noteMirrorFallback = c.fileName
                    }
                }
                let host = src.effectiveHost
                let meta = await HFMeta.fetch(repo: c.repo, host: host)[c.path]
                do {
                    let saved = try await MSDownload.download(url: c.remoteURL(src), saveName: c.fileName,
                                                             to: c.role == .lora ? loraDir : dir) { recv, total in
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
                        // 体积对不上也可能是镜像拒了但回了 200（罕见）。判据：回退是否值得。
                        if src == .mirror && Self.looksRefused(saved, expect: c.bytes) {
                            failure = "镜像返回的内容被拒绝或截断（\(bad)）"
                            continue
                        }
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
                    ok = true
                    break
                } catch {
                    if src == .mirror && Self.isPolicyRefusal(error) {
                        failure = error.localizedDescription
                        continue
                    }
                    await MainActor.run {
                        self.dlProgress[c.id] = nil
                        self.dlStatus[c.id] = nil
                        self.error = "下载 \(c.fileName) 失败：\(error.localizedDescription)"
                        self.dlLabel = ""
                    }
                    return
                }
            }
            if !ok {
                await MainActor.run {
                    self.dlProgress[c.id] = nil
                    self.dlStatus[c.id] = nil
                    self.error = "下载 \(c.fileName) 失败：\(failure ?? "未知原因")"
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

    /// 首次用某套权重时的编译开销提示。不提示的话，用户会把一次性的 309 秒
    /// 当成「这个应用很慢」，而真实稳态是 153 秒。
    @Published var warmupNote: String?

    /// 本次会话中发生过「镜像拒绝 → 直连兜底」的文件名，用于在界面上如实说明走了哪条路。
    @Published var noteMirrorFallback: String?

    /// 组件应该落到哪个文件。换源清文件时要用，逻辑必须与 `localURL` 完全一致。
    private func targetFile(_ c: ImgComponent, model m: ImgModel, dir: URL, loraDir: URL) -> URL {
        (c.role == .lora ? loraDir : dir).appendingPathComponent(c.fileName)
    }

    /// 镜像的内容政策拒绝。判据是 HTTP 403 —— 这是本次实测拿到的确凿信号
    /// （`content-length: 64`，正文为「This repository is unavailable under this site's content policy.」）。
    /// 404 不在此列：那通常是路径写错，切直连也一样错。
    nonisolated static func isPolicyRefusal(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == "MS" && ns.code == 403 { return true }
        // 兜底：某些网络栈会重新包装错误，状态码只留在描述里
        let d = ns.localizedDescription
        return d.contains("HTTP 403") || d.lowercased().contains("content policy")
    }

    /// 校验失败是否属于「镜像给了个假文件」。真被拒绝时正文是一段几十字节的英文说明，
    /// 与权重差了六七个数量级；体积不符又不小，那就是下载被截断，切源没意义。
    nonisolated static func looksRefused(_ url: URL, expect: Int64) -> Bool {
        guard expect > 0 else { return false }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let sz = (attrs?[.size] as? Int64) ?? 0
        guard sz > 0 else { return true }   // 0 字节：直接当拒绝
        // 小于期望体积的 1%，或绝对小于 64 KB，都按「回了一段说明文字」处理
        return Double(sz) < Double(expect) * 0.01 || sz < 65_536
    }

    // MARK: 生成

    /// 组装命令行。参数名与 sd-cli 的 --help 一一对应，不做任何猜测性映射。
    ///
    /// `init` / `mask` 是改图专用的两个入口：
    /// - `-i, --init-img <path>`：底图。给了它就是 img2img，从这张图的噪声水平起步。
    /// - `--mask <path>`：遮罩，白色 = 重绘区，黑色 = 保留（实测遮罩内像素差 15.1、遮罩外 1.8，
    ///   遮罩外的 1.8 是 VAE 编解码往返误差，即确实只改遮罩区）。
    /// - `--strength <float>`：去噪强度（引擎默认 0.75）。
    ///
    /// 注意 `--img-cfg-scale` 不能用：源码 `generation_image.cpp` 里它只对
    /// inpaint / edit 专用模型生效，其余模型传了会直接抛
    /// "sample.guidance.img_cfg is not supported by this model with these inputs"。
    func arguments(model m: ImgModel, to dir: URL, init initImage: URL? = nil, mask: URL? = nil) -> [String]? {
        // 实现在 ImgArgs.build（唯一构造点），这里只把当前状态递进去
        ImgArgs.build(model: m, prompt: prompt, options: options, dir: dir,
                      initImage: initImage, mask: mask,
                      strength: strength, offloadToCPU: offloadToCPU)
    }

    func generate() {
        guard !running else { return }
        // 先清空上一次的产物与错误。下面有若干「守卫失败直接 return」的分支，
        // 若不清，界面上会留着上一轮的图，无人值守判定也会把失败读成成功。
        outputs = []
        error = nil
        progress = 0
        liveStepSec = 0
        warmupNote = nil
        lastMaskURL = nil
        lastInitURL = nil
        editReport = nil
        tEncode = 0; tSample = 0; tDecode = 0; tLoad = 0
        let m = selected
        guard let bin = runtimePath ?? ImgRuntime.binaryPath() else {
            error = "找不到生图运行时 sd-cli。请重新构建应用（./build.sh），或在「运行时」卡片里点安装。"
            return
        }
        let missing = m.components.filter { !ImgRuntime.isReady($0, model: m) }
        guard missing.isEmpty else {
            // 「还没合并」与「还没下载」是两回事，报错必须分开说，否则用户会去重复下载。
            if m.merge != nil, let art = missing.first(where: { $0.localArtifact }) {
                error = "这套的 \(art.role.label) 还是本机合并产物，尚未生成。请先在清单里点「合并生成权重」。"
            } else {
                error = "还缺 \(missing.count) 个组件：\(missing.map { $0.role.label }.joined(separator: "、"))"
            }
            return
        }
        let stamp = Int(Date().timeIntervalSince1970)
        let dir = ImgRuntime.modelDir(m).appendingPathComponent("runs/\(stamp)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // 改图的两个前置条件在启动进程之前就得查。空遮罩能「成功」跑完并输出一张
        // 几乎原样的图（退出码 0、有 PNG 落盘），是最容易被当成「改好了」的静默失败。
        var initURL: URL?
        var maskURL: URL?
        if mode == .edit {
            guard let iu = editImageURL else {
                error = "改图需要一张底图：先点「选择图片」，或出图后点「继续改这张」。"
                return
            }
            guard !maskStrokes.isEmpty else {
                error = "还没有涂遮罩。用画笔在要改的地方涂一下——只有涂成白色的区域会被重绘。"
                return
            }
            initURL = iu
            // 遮罩按底图的**像素**尺寸导出（不是屏幕上看到的尺寸），
            // 并且和底图一起留在本次 run 目录里，事后能复盘「当时涂的是哪儿」。
            guard let px = Self.pixelSize(of: iu),
                  let png = MaskRenderer.png(strokes: maskStrokes, size: px) else {
                error = "遮罩渲染失败（读不出底图像素尺寸，或画布是空的）。"
                return
            }
            // 遮罩必须放进子目录。放在 run 目录根下会被 finish() 的「扫 PNG」当成产物：
            // 实测 mask.png 按文件名排在 out.png 前面，结果界面上第一张图是遮罩，
            // 自检也在拿底图和遮罩比（报出 126/151 这种荒谬数）。
            // 子目录不被 contentsOfDirectory 递归，天然隔离。
            let inDir = dir.appendingPathComponent("inputs", isDirectory: true)
            try? FileManager.default.createDirectory(at: inDir, withIntermediateDirectories: true)
            // 底图也留一份进 run 目录：改图的「改了什么」只有把底图、遮罩、结果放在一起才讲得清。
            // 复制的成本是一两 MB，换来的是每次 run 都自包含、可复盘。
            let baseCopy = inDir.appendingPathComponent("base." + (iu.pathExtension.isEmpty ? "png" : iu.pathExtension))
            if (try? FileManager.default.copyItem(at: iu, to: baseCopy)) != nil {
                initURL = baseCopy
            }
            lastInitURL = initURL
            let mp = inDir.appendingPathComponent("mask.png")
            do { try png.write(to: mp) } catch {
                self.error = "遮罩写盘失败：\(error.localizedDescription)"
                return
            }
            maskURL = mp
            lastMaskURL = mp
        }
        guard let args = arguments(model: m, to: dir, init: initURL, mask: maskURL) else { return }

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
            // 分段耗时。sd.cpp 的行格式固定为 "xxx completed in 12.34 s" /
            // "loading tensors completed, taking 1.02s"，所以只认这几个关键词。
            if let v = Self.seconds(after: "sample completed in", in: s) { tSample = v; status = "采样完成" }
            if let v = Self.seconds(after: "vae_decode completed in", in: s) { tDecode = v }
            if let v = Self.seconds(after: "encode_prompt completed in", in: s) { tEncode = v }
            if let v = Self.seconds(after: "loading tensors completed, taking", in: s) { tLoad = max(tLoad, v) }
        }
    }

    /// 从一行日志里取出关键词后面的秒数。找不到就返回 nil，不做猜测。
    private nonisolated static func seconds(after key: String, in line: String) -> Double? {
        guard let r = line.range(of: key) else { return nil }
        let tail = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
        let num = tail.prefix { $0.isNumber || $0 == "." }
        guard let v = Double(num), v >= 0 else { return nil }
        return v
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
            // 只认 out*.png：sd-cli 用 -o out.png / out_%d.png，其余同名 PNG 都是我们自己放的
            // 中间件（遮罩等）。不加这一条，遮罩会被当成「第一张出图」（已实测踩过）。
            .filter { $0.pathExtension.lowercased() == "png" && $0.lastPathComponent.hasPrefix("out") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        outputs = files
        // 以产物为准：script 包装后退出码不保证透传，而「有没有 PNG 落盘」不会骗人。
        if !files.isEmpty {
            progress = 1
            UserDefaults.standard.set(dir.path, forKey: lastRunKey)
            let per = liveStepSec > 0 ? liveStepSec : (options.steps > 0 ? elapsed / Double(options.steps) : 0)
            // 首次用一套新权重要现场编译 Metal kernel，实测同一配置首跑 309 s、次跑 153 s。
            // 这一跑既不能拿来算「每步耗时」（会把 ETA 估成两倍），也不该当成常态展示。
            let warmKey = "mm.imgen.warmed.\(selectedID)"
            let firstRun = !UserDefaults.standard.bool(forKey: warmKey)
            if firstRun { UserDefaults.standard.set(true, forKey: warmKey) }
            if per > 0 && !firstRun {
                measured = (px: options.width, secPerStep: per)
                measuredModelID = selectedID
            }
            if firstRun {
                warmupNote = "这套权重是首次运行，含 Metal kernel 编译，这次耗时不代表常态（实测同配置首跑 309s / 次跑 153s）。再跑一次即可看到真实速度。"
            }
            status = "完成 · \(String(format: "%.1f", elapsed))s · \(files.count) 张 · \(String(format: "%.1f", per))s/步"
            // 改图必须自己验一遍「改的是不是那个地方」。不验的话，用户只能靠眼睛猜——
            // 而「遮罩没生效、整幅被重画」和「只改了遮罩」在缩略图上看差别很小。
            if let mp = lastMaskURL, let iu = lastInitURL ?? editImageURL, let first = files.first {
                if let d = ImgDiff.compare(initImage: iu, output: first, mask: mp) {
                    // 判词只能说到「改动是否被限制在涂过的地方」。它无法回答「有没有变成你要的样子」：
                    // 实测同一块水面遮罩，两版提示词都让遮罩内变了 16000+ 像素，
                    // 但都没长出石灯笼——变的是水面雾。数值真、语义假，必须分开说。
                    let verdict: String
                    if d.covered < 0.001 {
                        verdict = "遮罩里没有任何被涂的像素（全黑），没有可比区域"
                    } else if d.inside > d.outside * 3 {
                        verdict = "改动确实只发生在涂过的地方（是否变成你要的样子，得看画面本身）"
                    } else if d.covered > 0.85 {
                        verdict = "遮罩几乎涂满整幅，等于整图重绘"
                    } else {
                        verdict = "遮罩内改动不明显：强度可能偏低，或提示词没描述到要改的东西"
                    }
                    editReport = String(format: "遮罩内差异 %.1f · 遮罩外 %.1f（遮罩占画面 %.0f%%）—— %@",
                                        d.inside, d.outside, d.covered * 100, verdict)
                } else {
                    editReport = "改图自检没跑成（读图失败），遮罩文件在：\(mp.path)"
                }
            }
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
        // 退出码 0 却没有图：不能只报「完成 · 0 张」，那等于什么都没说。
        // 实测遇到过一次（同参数重跑就正常），所以至少要把日志尾巴留给用户判断。
        let tail = log.split(separator: "\n").suffix(6).joined(separator: "\n")
        status = "完成但无产物 · \(String(format: "%.1f", elapsed))s"
        error = "sd-cli 正常退出（退出码 0），但输出目录里没有图像。末几行日志：\n\(tail.isEmpty ? "（无输出）" : tail)"
    }

    func cancel() {
        cancelled = true
        proc?.terminate()
        timer?.invalidate()
        timer = nil
        running = false
        status = "已取消"
    }

    // MARK: 合并（把 LoRA 融进权重)

    /// 合并是 IO + 计算都很重的一步：整个去噪器要被读进内存、逐个张量加 delta、再写盘。
    /// 实测（M5 Max / 128 GB，MOSS-Image-SFT，379 个张量、内存里 9.61 GB）：
    /// 载入 1 秒、导出 43 秒（Q4_K）、75 秒（由 f16 再量化）。
    ///
    /// 必须**两步**：先合到 f16，再量化。一步到位把 LoRA 直接合进 Q4_K 会被重新量化吃掉。
    /// 同一随机种子、同一提示词的逐像素平均绝对差（相对 SFT 原版）实测：
    ///   运行时挂 LoRA（基准）16.36 ／ 合到 f16 16.77 ／ Q8_0 16.46 ／ Q6_K 13.35 ／ Q4_K **2.08**
    /// 也就是说 4 位档下这个 LoRA 的效果几乎完全消失（delta 幅度小于 Q4_K 的量化步长），
    /// 而 8 位档完整保留。所以合并产物的默认落点是 Q8_0，代价是比 Q4_K 多约 2.3 GB。
    @Published var merging = false
    @Published var mergeLog = ""
    @Published var mergeSeconds = 0
    /// 当前处在两步里的哪一步，界面上要看得见，否则 3 分钟的黑屏很像卡死。
    @Published var mergeStage = ""
    private var mergeProc: Process?
    private var mergeTimer: Timer?
    private var mergeOut: URL?
    private var mergeTmp: URL?
    private var mergeWant: Int64 = 0
    private var mergeQuant = "f16"
    private var mergeBin = ""
    /// 当前这一步跑完后要做的事。用属性而不是嵌套函数：嵌套函数被逃逸闭包捕获后，
    /// Swift 会要求函数体里所有 self 成员都写显式 self，写起来比状态机还绕。
    private var mergeNext: ((Int32) -> Void)?

    func mergeModel(_ m: ImgModel) {
        guard !merging, !running else { return }
        error = nil
        mergeLog = ""
        guard let recipe = m.merge else { return }
        guard let bin = runtimePath ?? ImgRuntime.binaryPath() else {
            error = "找不到生图运行时 sd-cli。请重新构建应用（./build.sh）。"
            return
        }
        guard let src = ImgCatalog.all.first(where: { $0.id == recipe.sourceModelID }),
              let srcDiff = src.components.first(where: { $0.role == .diffusion }) else {
            error = "清单里找不到合并源模型 \(recipe.sourceModelID)。"
            return
        }
        guard let lora = m.components.first(where: { $0.mergeInputOnly }) else {
            error = "这套清单条目没有登记合并用的 LoRA。"
            return
        }
        // 原料必须齐。缺哪个就直说，不要「跑一半才发现」。
        let srcPath = ImgRuntime.localURL(srcDiff, model: src)
        let loraPath = ImgRuntime.localURL(lora, model: src)
        guard ImgRuntime.isReady(srcDiff, model: src) else {
            error = "合并源 \(src.title) 的去噪器还没下载完，先把它下齐再合并。"
            return
        }
        guard ImgRuntime.isReady(lora, model: src) else {
            error = "合并原料 LoRA 还没下载完（\(lora.fileName)）。"
            return
        }
        guard let out = ImgRuntime.mergedOutput(m) else {
            error = "这套清单条目缺少本机产物文件名。"
            return
        }
        // 最终落点的量化档位由产物的文件名决定（例如 …-CF-Merged-Q8_0.gguf）。
        // 4 位档装不住 LoRA 的增量（实测 2.08，几乎归零），所以清单里只提供 8 位产物；
        // 万一有人把文件名写成 Q4_K，这里也不拦——但必须在日志里把实测结论摆出来。
        let quant = ImgRuntime.quantTag(out.lastPathComponent) ?? "f16"
        let tmp = ImgRuntime.modelDir(m).appendingPathComponent("merge-intermediate-f16.gguf")
        let want = ImgRuntime.mergeTargetBytes(m)
        // 旧的产物与中间件先删：convert 直接写目标文件，留着旧文件会让「这次失败」
        // 看起来像成功（体积还在）。
        try? FileManager.default.removeItem(at: out)
        try? FileManager.default.removeItem(at: tmp)

        merging = true
        mergeSeconds = 0
        mergeStage = "第一步 / 共两步：合并到 f16"
        mergeBin = bin
        mergeOut = out
        mergeTmp = tmp
        mergeWant = want
        mergeQuant = quant
        mergeLog = """
        合并开始（强度 \(String(format: "%.2f", recipe.loraScale))）
        源去噪器 \(srcDiff.fileName)
        原料 LoRA \(lora.fileName)
        最终产物 \(out.lastPathComponent)（\(quant)）
        中间件  merge-intermediate-f16.gguf，约 9.5 GB，完成后自动删除

        """

        mergeTimer?.invalidate()
        mergeTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in self.mergeSeconds += 1 }
        }

        // 第一步：把 LoRA 合进 f16 权重。为什么非要 f16 中转——直接把 LoRA 合进 4 位权重，
        // 加完 delta 立刻被重新量化，增量小于量化步长就会被整段抹平（实测图像差异 2.08，
        // 几乎与没合一个样）。f16 有足够裕度把 delta 存下来，再量化才不会丢。
        mergeLog += "[1/2] 合并 → f16\n"
        mergeNext = { [weak self] code in self?.afterMergeToF16(code) }
        startConvert(["-M", "convert",
                      "--diffusion-model", srcPath.path,
                      "-p", "<lora:\(loraPath.path):\(String(format: "%.2f", recipe.loraScale))>",
                      "--type", "f16",
                      "-o", tmp.path])
    }

    private func fileSize(_ url: URL) -> Int64 {
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (a?[.size] as? Int64) ?? 0
    }

    private func startConvert(_ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: mergeBin)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["TMPDIR"] = mergeOut?.deletingLastPathComponent().path ?? NSTemporaryDirectory()
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        mergeProc = p
        pipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let d = fh.availableData
            if d.isEmpty { fh.readabilityHandler = nil; return }
            guard let s = String(data: d, encoding: .utf8) else { return }
            Task { @MainActor in
                guard let self else { return }
                self.mergeLog += s
                if self.mergeLog.count > 60_000 { self.mergeLog = String(self.mergeLog.suffix(40_000)) }
            }
        }
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in
                guard let self else { return }
                pipe.fileHandleForReading.readabilityHandler = nil
                self.mergeProc = nil
                let next = self.mergeNext
                self.mergeNext = nil
                next?(proc.terminationStatus)
            }
        }
        do {
            try p.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            mergeProc = nil
            mergeNext = nil
            // 注意不能用 `error = ...`：catch 里的 `error` 是那个不可变的隐式变量。
            self.error = "合并进程启动失败：\(error.localizedDescription)"
            stopMerge(removeOutputs: true)
        }
    }

    private func afterMergeToF16(_ code: Int32) {
        guard let tmp = mergeTmp, fileSize(tmp) > 0, code == 0 else {
            let tail = mergeLog.split(separator: "\n").suffix(8).joined(separator: "\n")
            error = "第一步（合并到 f16）失败（退出码 \(code)）：\n\(tail)"
            stopMerge(removeOutputs: true)
            return
        }
        mergeLog += "\n[1/2] 完成，中间件 \(ByteCountFormatter.string(fromByteCount: fileSize(tmp), countStyle: .file))\n"
        // 第二步：按目标档位量化。8 位档实测完整保留 LoRA 效果（16.46 / 基准 16.36），
        // 6 位档保留约八成（13.35），4 位档归零（2.08）。
        mergeStage = "第二步 / 共两步：量化为 \(mergeQuant)"
        mergeLog += "[2/2] 量化 f16 → \(mergeQuant)\n"
        var args = ["-M", "convert", "--diffusion-model", tmp.path]
        if mergeQuant != "f16" { args += ["--type", mergeQuant] }
        if let out = mergeOut { args += ["-o", out.path] }
        mergeNext = { [weak self] c in self?.finaliseMerge(c) }
        startConvert(args)
    }

    private func finaliseMerge(_ code: Int32) {
        guard let out = mergeOut else {
            stopMerge(removeOutputs: false)
            return
        }
        let tmpOut = mergeTmp
        let want = mergeWant
        stopMerge(removeOutputs: false)
        if let t = tmpOut { try? FileManager.default.removeItem(at: t) }
        // 判定以产物为准：失败时 convert 也可能留下半截文件，所以退出码与体积都要过。
        let got = fileSize(out)
        let okSize = got > 0 && (want <= 0 || got >= Int64(Double(want) * 0.5))
        if code == 0 && okSize {
            diskTick += 1
            toastOK = "已合并出 \(out.lastPathComponent)（\(ByteCountFormatter.string(fromByteCount: got, countStyle: .file))），这套不依赖任何触发词"
            mergeLog += "\n=== 完成：\(out.path)\n"
        } else if code == 0 {
            error = "合并进程正常退出，但产物体积异常（\(got) 字节）。已删除半成品，请重试。"
            try? FileManager.default.removeItem(at: out)
        } else {
            let tail = mergeLog.split(separator: "\n").suffix(8).joined(separator: "\n")
            error = "合并失败（退出码 \(code)）：\n\(tail)"
            try? FileManager.default.removeItem(at: out)
        }
    }

    /// 收尾：停表、清状态。`removeOutputs` 为真时连中间件与目标文件一起删——
    /// 半截的 GGUF 留在磁盘上最容易被当成「已经有了」，下次生成会莫名其妙地崩。
    private func stopMerge(removeOutputs: Bool) {
        merging = false
        mergeStage = ""
        mergeProc = nil
        mergeNext = nil
        mergeTimer?.invalidate()
        mergeTimer = nil
        if removeOutputs {
            if let t = mergeTmp { try? FileManager.default.removeItem(at: t) }
            if let o = mergeOut { try? FileManager.default.removeItem(at: o) }
        }
    }

    func cancelMerge() {
        mergeProc?.terminate()
        // 取消后中间件必须删掉：9.5 GB 的半成品留在磁盘上，用户既不知道它是什么，
        // 也没法用它出图。
        if let t = mergeTmp { try? FileManager.default.removeItem(at: t) }
        stopMerge(removeOutputs: false)
        if let o = mergeOut { try? FileManager.default.removeItem(at: o) }
        mergeLog += "\n=== 已取消\n"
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
    func autoRun(modelID: String, prompt: String, exitWhenDone: Bool, preset: String? = nil,
                 sampler: String? = nil, timeout: Double = 1800) {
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
        // 采样器必须在 apply(preset) 之后覆盖：预设不碰采样器，但族默认值会把它重置，
        // 顺序反了就等于没设（对照实验最容易在这里出假结果）。
        if let s = sampler, !s.isEmpty {
            options.sampler = s
            print("MM_IMG_SAMPLER \(s)")
            fflush(stdout)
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

// MARK: - 无人值守改图（验证「遮罩只改遮罩区」用）

extension ImageGenState {
    /// `MM_EDIT=<底图路径>` 启动即真跑一次改图，并把自检数值打印成一行定界文本。
    ///
    /// 为什么必须能无人值守跑：改图的效果判据是「遮罩内变了多少 / 遮罩外变了多少」，
    /// 这个数只能从**同一套参数组装 + 同一套遮罩渲染**里跑出来才有意义。
    /// 手点界面既不可复现，也没法在改代码后回归。
    func autoEdit(initPath: String, prompt: String, rect: CGRect?, strength s: Double,
                  modelID: String?, exitWhenDone: Bool, timeout: Double = 1800) {
        if let id = modelID, let m = ImgCatalog.byID(id) ?? ImgCatalog.all.first(where: { $0.id == id }) {
            select(m)
        }
        enter(mode: .edit)
        loadEditImage(url: URL(fileURLWithPath: initPath))
        guard editImageURL != nil else {
            print("MM_EDIT_RESULT FAIL noload \(initPath) error=\(self.error ?? "-")")
            fflush(stdout)
            if exitWhenDone { exit(2) }
            return
        }
        strength = s
        // 不给矩形就用画面中心一块：这是「改中间那个东西」最常见的用法。
        let r = rect ?? CGRect(x: 0.35, y: 0.30, width: 0.30, height: 0.30)
        maskStrokes = MaskStroke.fill(rect: r)
        self.prompt = prompt
        print("MM_EDIT_START model=\(selected.id) init=\(initPath) rect=\(Int(r.minX*100))%,\(Int(r.minY*100))%,\(Int(r.width*100))%,\(Int(r.height*100))% strokes=\(maskStrokes.count) strength=\(String(format: "%.2f", s)) size=\(options.width)x\(options.height)")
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
                let rep = self.editReport?.replacingOccurrences(of: "\n", with: " ") ?? "-"
                print("MM_EDIT_RESULT \(ok ? "OK" : "FAIL") path=\(first) elapsed=\(String(format: "%.1f", self.elapsed))s mask=\(self.lastMaskURL?.path ?? "-") report=\(rep) error=\(e)")
                fflush(stdout)
                if exitWhenDone { exit(ok ? 0 : 1) }
            }
        }
    }
}

// MARK: - 无人值守合并（本机把 LoRA 融进权重）

extension ImageGenState {
    /// 与界面共用同一个 `mergeModel`，只多了一个「跑完退出并打印结果」的观察者。
    /// 合并的成功判据不看退出码，看「产物真的躺在磁盘上且体积对得上」——
    /// 与界面里的判定保持一致，避免自测说通了、界面其实还是红的。
    func autoMerge(modelID: String, exitWhenDone: Bool, timeout: Double = 900) {
        guard let m = ImgCatalog.all.first(where: { $0.id == modelID }) else {
            print("MM_MERGE_RESULT NOTFOUND \(modelID)")
            fflush(stdout)
            if exitWhenDone { exit(2) }
            return
        }
        guard m.merge != nil else {
            print("MM_MERGE_RESULT NO_RECIPE \(m.id)")
            fflush(stdout)
            if exitWhenDone { exit(2) }
            return
        }
        select(m)
        print("MM_MERGE_START \(m.id) ready=\(ImgRuntime.readyCount(m))/\(m.components.count)")
        fflush(stdout)
        mergeModel(m)

        let deadline = Date().addingTimeInterval(timeout)
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { t in
            Task { @MainActor in
                if self.merging && Date() < deadline { return }
                t.invalidate()
                if self.merging { self.cancelMerge() }
                let out = ImgRuntime.mergedOutput(m)
                let exists = out.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                let ok = self.error == nil && exists
                let e = self.error?.replacingOccurrences(of: "\n", with: " ⏎ ") ?? "-"
                let size = out.flatMap { u -> Int64? in
                    (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int64
                } ?? 0
                print("MM_MERGE_RESULT \(ok ? "OK" : "FAIL") model=\(m.id) path=\(out?.path ?? "-") bytes=\(size) elapsed=\(self.mergeSeconds)s error=\(e)")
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

// MARK: - 智能体用的生图执行器

/// 让智能体能**真的**在本机生图，而不是去 `curl` 一张网图。
///
/// 起因是实测：让它「生成一张工大雨天的图」，它调的是
/// `curl image.pollinations.ai/prompt/...` 再用 PIL 放大到 1920×1080——
/// 画面是别人家的，还顺带把 home 猜成 `/Users/sxfut` 连试五次写盘失败。
/// 根因不是模型笨：本机明明有 `sd-cli` 和 5 套权重，agent 手上却没有
/// 「生图」这个动作，只有 bash。给它一个工具，它才会用它。
///
/// 与界面共用 `ImgArgs.build`（唯一构造点），参数默认值走 `Preset.standard`，
/// 保证「界面能出什么图，它就能出什么图」。
enum ImgAgentTool {

    /// 解析出来的模型：先看显式 `model`，再看生图页上次选的，最后取第一套齐全的。
    /// 顺序有意义——用户在界面里选过的那套才是他心里的默认，不该被清单顺序覆盖。
    static func pickModel(_ explicit: String?) -> ImgModel? {
        if let id = explicit, !id.isEmpty, let m = ImgCatalog.byID(id) { return m }
        // 命令行验证用：CLI 进程没有应用的偏好域，读不到 mm.imggen.model，
        // 没有这个入口就只能靠清单顺序抓一套，测不到"用户选的那套"。
        if let e = ProcessInfo.processInfo.environment["MM_IMGGEN_MODEL"],
           let m = ImgCatalog.byID(e) { return m }
        if let saved = UserDefaults.standard.string(forKey: "mm.imggen.model"),
           let m = ImgCatalog.byID(saved) { return m }
        return ImgCatalog.all.first { ImgRuntime.isComplete($0) }
    }

    static func run(_ a: [String: String]) async -> ToolResult {
        // 一次出图几分钟起步，绝不能占主线程——`AgentExecutor.execute` 是在
        // AppState（@MainActor）的任务上下文里被调用的，同步跑会把整个界面冻住。
        await Task.detached(priority: .userInitiated) { runSync(a) }.value
    }

    private static func runSync(_ a: [String: String]) -> ToolResult {
        let name = "generate_image"
        guard let prompt = a["prompt"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !prompt.isEmpty else {
            return ToolResult(name: name, ok: false, output: "缺少 prompt 参数（要生成什么）")
        }
        guard let bin = ImgRuntime.binaryPath() else {
            return ToolResult(name: name, ok: false,
                              output: "本机没有 sd-cli 生图运行时（应用未内置或已被移动），请重新 ./build.sh")
        }
        guard let m = pickModel(a["model"]) else {
            return ToolResult(name: name, ok: false,
                              output: "清单里没有组件齐全的权重。先到「生图」页下齐一套。")
        }
        guard ImgRuntime.isComplete(m) else {
            let missing = m.components.filter { !ImgRuntime.isReady($0, model: m) }
            let why = missing.map { $0.localArtifact ? "\($0.role.label)（需本机合并）" : $0.role.label }
            return ToolResult(name: name, ok: false,
                              output: "「\(m.title)」还缺 \(missing.count) 个组件：\(why.joined(separator: "、"))。下齐/合并后再试。")
        }

        var o = ImgArgs.options(for: m)
        if let v = Int(a["width"] ?? ""), v > 0 { o.width = v }
        if let v = Int(a["height"] ?? ""), v > 0 { o.height = v }
        if let v = Int(a["steps"] ?? ""), v > 0 { o.steps = v }
        o.align(multiple: m.family.sizeMultiple)
        o.seed = Int(a["seed"] ?? "") ?? 0        // 0 = sd.cpp 自己随机
        if let neg = a["negative"], !neg.isEmpty { o.negative = neg }

        // 落点：给了 path 就用它的目录（文件名也照用），否则沿用生图页的 runs/ 约定
        var dir: URL
        var wanted: URL? = nil
        if let p = a["path"], !p.isEmpty {
            let u = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
            if u.pathExtension.lowercased() == "png" || u.pathExtension.lowercased() == "jpg" {
                dir = u.deletingLastPathComponent()
                wanted = u
            } else {
                dir = u
            }
        } else {
            dir = ImgRuntime.modelDir(m)
                .appendingPathComponent("runs/\(Int(Date().timeIntervalSince1970))-agent", isDirectory: true)
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return ToolResult(name: name, ok: false, output: "建不了输出目录：\(dir.path)")
        }

        let args = ImgArgs.build(model: m, prompt: prompt, options: o, dir: dir)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["TMPDIR"] = dir.path
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe

        let t0 = Date()
        do {
            try p.run()
        } catch {
            return ToolResult(name: name, ok: false, output: "启动 sd-cli 失败：\(error.localizedDescription)")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let log = String(decoding: data, as: UTF8.self)
        let secs = String(format: "%.0f", Date().timeIntervalSince(t0))

        let produced = dir.appendingPathComponent("out.png")
        guard p.terminationStatus == 0 else {
            return ToolResult(name: name, ok: false,
                              output: "sd-cli 退出码 \(p.terminationStatus)（\(secs)s）\n\(tail(log))")
        }
        guard FileManager.default.fileExists(atPath: produced.path) else {
            return ToolResult(name: name, ok: false,
                              output: "sd-cli 正常退出但没有产物（\(secs)s）\n\(tail(log))")
        }

        var final = produced
        if let w = wanted {
            try? FileManager.default.removeItem(at: w)
            if (try? FileManager.default.moveItem(at: produced, to: w)) != nil { final = w }
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: final.path))?[.size] as? Int64 ?? 0
        let mb = String(format: "%.0f KB", Double(size) / 1024)
        return ToolResult(name: name, ok: true, output: """
        已生成本地图片（\(secs)s，\(o.width)×\(o.height)，\(o.steps) 步，\(mb)，\(m.title)）
        绝对路径：\(final.path)
        这是本机 sd-cli 出图，不是网络图片。要在答复里引用就给这个路径。
        """)
    }

    /// 给外部智能体（dsh）用的命令行：把模型组件钉成固定参数，剩下一律透传给 sd-cli。
    ///
    /// 为什么是脚本而不是让 agent 自己拼完整命令：sd-cli 有 4 个模型参数要带，
    /// 少一个就是一条看不懂的报错；而 dsh 那边的模型可能连 sd-cli 是什么都不知道。
    /// 给它一个「能直接用的命令」，比给它一份文档更可靠。
    ///
    /// 每次任务前重写一遍：用户在生图页换了权重，脚本要跟着换，不能停留在上次那套。
    static func installCLI() -> String? {
        guard let bin = ImgRuntime.binaryPath(), let m = pickModel(nil) else { return nil }
        guard ImgRuntime.isComplete(m) else { return nil }
        // 为什么不用 Application Support：那条路径里有空格（"Application Support"），
        // 实测 dsh 会把示例命令原样重构出来、漏掉引号，于是 bash 报
        // `bash: /Users/xxx/Library/Application: No such file or directory`（exit 127）。
        // 与其教模型加引号，不如把路径本身做成不含空格的——这类失败就不存在了。
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".mindmodel/bin", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("mindmodel-imggen")

        // 一行拼完，不用续行符：脚本里的 "\\\n  " 这种续行在 Swift 字面量里
        // 的转义极易出错（上一次就直接编不过），而 bash 一行长命令完全合法。
        var cmd = "exec \"\(bin)\""
        for c in m.components {
            guard let flag = c.role.flag else { continue }
            cmd += " \(flag) \"\(ImgRuntime.localURL(c, model: m).path)\""
        }
        cmd += " \"$@\""
        var body = "#!/bin/bash\n"
        body += "# 由 MindModel 自动生成，勿手改（每次跑智能体会重写）。\n"
        body += "# 权重：\(m.title)\n"
        body += cmd + "\n"
        guard (try? body.write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    /// 注入到外部智能体任务前的一段环境说明。
    ///
    /// 措辞必须点名「不要 curl 网图」：实测 dsh 在没有这个工具时会
    /// `curl image.pollinations.ai` 下网图再 PIL 放大，产出根本不是本机生成的。
    /// 另外三条也都是实测踩出来的（见 docs/dsh-integration.md §3.7）：
    /// 漏引号导致 exit 127、先跑去调云端 image-generation 技能、往输出目录写任务日志。
    static func cliHint(_ path: String) -> String {
        """
        【本机工具：生成本地图片】这一段是环境说明，不是任务内容。

        要生成图片时，**直接运行下面这条命令**（只换提示词和输出路径，其余照抄）：

            "\(path)" -p "your prompt in english" -W 512 -H 512 --steps 8 -s 42 -o /绝对路径/out.png

        **输出文件由这条命令自己创建，不需要预先占位。** 不要先用 write 去建那个 png——
        你写进去的是文本，命令跑成功会把它覆盖（白花一步）；万一命令失败，那段文本
        就会被当成图片交上去。本机生图不联网，512×512 / 8 步约 40–60 秒，
        1024×1024 要几分钟，慢是正常的，等它跑完再下一步。

        其余禁令（每条都是实测踩过的）：
        1. 不要用 curl / wget 下载网络图片，不要用 python / PIL 放大或合成图片。
        2. 不要搜索网页查这个命令怎么用。上面就是完整用法，没有别的参数。
        3. 不要调用 image-generation 之类的技能：那是云端 OpenRouter，需要 API key 和
           余额，不是本机生成。本任务只用上面这条命令。
        4. 不要往输出目录里写 README、日志、说明、笔记之类的文件。你要交付的只有图片本身。
        5. 命令会在 stdout 打印产物绝对路径，原样引用它即可。
        6. 输出路径要落在**当前工作目录**内（沙箱只允许写这里）。写别处会被拒绝，
           那不是命令坏了，是位置不对——换到 cwd 下重跑。

        任务：
        """
    }

    private static func tail(_ s: String, _ n: Int = 600) -> String {
        s.count > n ? "…" + String(s.suffix(n)) : s
    }
}
