# 生图（文生图）子系统

本文件说明 MindModel 的「生图」页签：为什么选这个运行时、清单里每套模型到底改了什么、
以及「只用文字描述」为什么够用。

## 1. 运行时：stable-diffusion.cpp，不是 ComfyUI

| 维度 | ComfyUI | stable-diffusion.cpp |
|---|---|---|
| 依赖 | Python + torch + 节点包（约 2.5 GB，且版本漂移） | 单个二进制 + GGUF / 单文件 safetensors |
| 启动 | 几十秒 | 进程直起 |
| 加速 | torch MPS | Metal（ggml 原生） |
| 与 MindModel 的关系 | 需另维护一套 Python 环境与端口 | 与本应用同为原生二进制，随包分发 |

实测（2026-12-08，M5 Max / 128 GB）：`sd-cli` 编译产物 54 MB，随 `.app` 分发，
用户拿到应用即可出图，不需要装任何东西。

覆盖：Qwen-Image 1.0 / Qwen-Image-2.1 / MOSS-Image Base / SFT，均为官方 Day-0 支持。

构建：`./make-sd-runtime.sh`（克隆 + cmake + Metal + strip），`./build.sh` 会把它复制进
`MindModel.app/Contents/Resources/sd-cli`。

查找顺序：应用包内 → `~/Library/Application Support/MindModel/rt/` →
`~/Downloads/MindModel/rt/` → 本机源码树（开发态）。

## 2. 不需要工作流

ComfyUI 的「工作流」本质是一组参数与组件连线的固化形式。sd.cpp 把它拆成命令行参数：

```
sd-cli --diffusion-model <去噪器> --llm <文本编码器> --vae <VAE> [--tokenizer <分词器>] \
  -p "文字描述" -W 1024 -H 1024 --steps 30 --cfg-scale 3.0 --sampling-method euler -s 42 -o out.png
```

「生图」页签里的提示词框 + 宽/高/步数/引导/种子 = 等价于一张工作流，但不需要连节点。
换模型时参数会按该族官方推荐值自动切换（MOSS 30 步 / 3.0；Qwen-Image 2.1 35 步 / 5.0；
Turbo 8 步 / 1.0；Qwen-Image 1.0 20 步 / 2.5）。这些数值不对，画面才会糊。

需要额外输入（连同额外权重）的只有：图生图改图、ControlNet 控构图、多 LoRA 叠加。

## 3. 清单里每套改到了哪一层

社区仓库标题一律写 `uncensored`，实际差别极大。应用把层级作为一等字段显示：

| 层级 | 含义 | 判断依据 |
|---|---|---|
| 官方原版 | 权重未改，本地运行只是没有平台侧过滤器 | base_model 指向官方仓库，relation=quantized，且无适配器合并 |
| 改了图像权重 | 去噪器权重被消融/融合 LoRA/重训，出图行为真正偏出对齐分布 | 仓库自述 adapter merged at strength 1.0、或 merge/merge LoRA |
| 只换编码器 | 只把文本编码器的拒答方向投影掉，图像权重一个字节没动 | 仓库自述 abliteration 作用于 text encoder；作者自测出图无变化 |
| 只是量化 | 名字带 uncensored，实际只是官方权重量化成 GGUF | 仓库自述 using the original upstream base weights |

已核实的典型反例：`AtomicChat/Qwen-Image-2.1-Turbo-Uncensored-GGUF` 的说明里写明
「On images it changes nothing we could measure … not one of 45 prompts changed outcome」，
即换掉编码器对出图没有可测量的影响；`0xSojalSec/Qwen-Image-2.1-Uncensored-GGUF` 自述
「using the original upstream base weights」，只是量化。

不收录：`ovedrive/Qwen-Image_unbias` 这类 diffusers 目录式仓库——sd.cpp 不直读目录结构，
需先转单文件，而它整套约 40 GB。让用户点一下就下一堆用不了的东西，比不提供更糟。

## 4. 许可证

| 模型 | 许可 | 商用 |
|---|---|---|
| MOSS-Image Base / SFT | Apache-2.0 | 可 |
| Qwen-Image 1.0 | Apache-2.0 | 可 |
| Qwen-Image 2.1（含衍生） | Qwen Research License | 不可 |

衍生品不能超出母许可范围：2.1 的去审查衍生仍是研究许可。

## 4.5 LoRA 与少步加速（实测结论）

`--lora-model-dir` **不会**自动加载目录下所有 LoRA，它只是解析提示词里
`<lora:文件名去扩展名:权重>` 的**查找目录**。不写引用就完全不生效（实测连一行 LoRA 日志都没有）。

写对之后是生效的：`lodestones/MOSS-Image-SFT-8-steps-dmd` 的 kohya 格式 LoRA 被完整接受，
日志为 `diffusion: (756 / 756) LoRA tensors have been applied`，512² / 8 步 / cfg 1.0 出图 13 秒。

但要注意它不是「完整的蒸馏配方」：作者还要求替换 `time_embedding.safetensors`
（含 `shared_block_modulation.bias` / `video_head_modulation.bias`）并使用自定义
data-space DMD 采样器（`dataspace.safetensors` 的 `latent_mix.Q` / `step_codes`），
且蒸馏增量小于 bf16 舍入步、需 fp32。sd.cpp 这三样都没有，所以这里得到的是
「普通 LoRA + euler」的近似。实测画面正常，但复杂提示词的保真度可能不及 30 步。

真正的少步加速应当用**为少步训练的整模型**，例如 Qwen-Image-2.1 Turbo（8 步 / cfg 1.0 / euler）。

## 5. 内容边界

无审查 ≠ 可生成违法内容。本地运行没有平台过滤器，法律责任随使用者。
涉及未成年人的性化内容、未经同意的真人伪造，任何情况下不协助。

## 5.5 实测记录（2026-12-08，M5 Max / 128 GB）

同一提示词「雨后的江南石桥，青苔与水痕，晨雾，胶片质感」，草稿档 512²，走应用内同一条链路：

| 条目 | 层级 | 出图 | 耗时 | 条件 |
|---|---|---|---|---|
| MOSS-Image Base Q4_K | 官方原版 | ✅ | 17–38 s | 10 步 / cfg 3.0 |
| MOSS-Image SFT Q4_K | 官方原版 | ✅ | 17.5 s | 10 步 / cfg 3.0 |
| MOSS SFT + 8 步蒸馏 LoRA | 官方 + LoRA | ✅ 756/756 张量 | 13.0 s | 8 步 / cfg 1.0 |
| ChatR Omni Q4_K_M | **改了图像权重** | ✅ | 25.0 s | 11 步 / cfg 5.0 |
| Qwen-Image 2.1 Turbo + 消融编码器 | 只换编码器 | ✅ | 11.5 s | 8 步 / cfg 1.0 |
| 「Qwen-Image-2.1-Uncensored」Q4_K_M | 只是量化 | ✅ | 25.0 s | 11 步 / cfg 5.0 |

结论：**这四套在 sd.cpp 上都能正常加载与出图**，差异不在「能不能出」，而在它们各自改了什么。
「只是量化」那条与「改了图像权重」那条在相同参数下耗时相同（25.0 s），与「只是量化」的自述一致。

未做：官方 Qwen-Image-2.1 Q4_K 未下载，所以没做「官方 vs 衍生」的同题三图对比。

关于「去审查到底生没生效」，需要把两件事分开说：

- **可测的那一半已经测了**：LoRA 加载时报 `(504 / 504) LoRA tensors have been applied`，
  与作者 `merge_info.json` 的 `adapter_tensors: 504` 对齐；融合版与原版在同种子同提示词下
  逐像素平均绝对差 16.46（≠0 即在改变生成）。这两条证明「适配器确实作用到了去噪器上」。
- **不可代跑的那一半没有测**：具体题材的尺度与合规性判断需要对应提示词，
  那不属于本应用的验证职责，也不代跑。本地运行时不做内容过滤，责任随使用者。

## 5.6 画质归因（2026-12-08 实测，不是经验之谈）

「细节不好」是可以拆成确定变量的。固定提示词与随机种子，只改一个变量，
取中心 256×256 **原生像素**裁切（不同分辨率整图的高频能量不可比，缩放到同尺寸
等于自带一次低通滤波），算 `var(Laplacian) / var(luma)` 作为细节指数。

提示词：`a stone bridge over a calm river at dawn, moss on the stones, wet cobblestones,
morning mist, fine film grain, highly detailed`；MOSS-Image SFT Q4_K，cfg 3.0，种子 42。

| 配置 | 细节指数 | 相对基线 | 耗时 |
|---|---|---|---|
| 512² / 10 步 / euler（应用「草稿」档原样） | 0.066 | ×1.00 | 23 s |
| 768² / 20 步 / euler | 0.083 | ×1.24 | 73 s |
| 768² / 20 步 / **dpm++2m** | 0.147 | ×2.21 | 136 s |
| 1024² / 10 步 / euler | 0.085 | ×1.27 | 101 s |
| 1024² / 30 步 / euler | 0.100 | ×1.51 | 328 s |
| 1024² / 30 步 / **dpm++2m** | 0.145 | ×2.18 | 324 s |
| 512² / 20 步 / dpm++2m + 高清重绘 ×2 → 1024² | 0.138 | ×2.08 | 241 s |

三条能落地的结论：

1. **采样器是第一杠杆，几乎不花时间**。同尺寸同步数下 euler → dpm++2m，
   768² 提升 77%、1024² 提升 45%，耗时基本持平（324 s vs 328 s）。MOSS 两族默认已改为 `dpm++2m`。
2. **尺寸低于训练分辨率必然发软**，且与步数无关。512² 下把步数从 10 提到 20 也追不上 768²；
   512 只该用于看构图，标签已改成「草稿 512（仅构图）」。
3. **步数的边际收益很低**。1024² 下 10 步 → 30 步只提升 18%，代价是 3.2 倍时间。
   想加细节优先换采样器或开高清重绘，不要一味堆步数。

高清重绘（`--hires` + `--hires-scale 2 --hires-denoising-strength 0.5 --hires-steps 12`）：
512²/20 步先构图，再放大 2× 重绘 12 步，得 1024²，241 s，细节指数 0.138，
比直接 1024²/30 步（324 s）更快、细节接近，但**对比度偏平**（27.7 vs 36.5），
画面略灰。适合「想快一点拿到大图」，不适合当最高画质档。

### 5.6.1 速度：时间到底花在哪，怎么砍

单个 run 的分段耗时（`sample` / `vae_decode` / `encode_prompt` / 权重加载）：

| 配置 | 加载 | 编码 | **采样** | 解码 | 合计 |
|---|---|---|---|---|---|
| 512²/10 步 | 1.0 s | 1.3 s | **19.4 s** | 1.3 s | 23 s |
| 768²/20 步 | 1.4 s | 1.6 s | **119.4 s** | 14.8 s | 136 s |
| 1024²/30 步 | 0.8 s | 1.0 s | **313.1 s** | 10.0 s | 324 s |

**采样占 95%，权重加载根本不是瓶颈**（GGUF 走 mmap，0.6–1.4 秒）。所以不需要
常驻服务来省加载时间——这条直觉是错的，值得写下来。

时间 ≈ 步数 × f(像素)，f 略超线性（像素 4 倍 → 每步约 5 倍）。

加速阶梯（768²，同提示词同种子）：

| 方案 | 时间 | 细节指数 | 观感 |
|---|---|---|---|
| 8 步蒸馏 LoRA + euler + cfg 1.0 | **56 s / 1024² 时 90 s** | 0.097 | 干净，纹理略柔 |
| 12 步 + dpm++2m | ~90–116 s | 0.194 | 结构清楚 |
| 20 步 + dpm++2m（标准档） | 136 s | 0.147 | 清楚，平衡 |
| 20 步 + euler | 73 s | 0.083 | 明显发软 |
| 8 步蒸馏 LoRA + **dpm++2m** | 51 s | 0.241（假） | **崩坏**：过饱和、发脆、树叶成噪点 |

最后一行是第二次被指标骗：细节指数最高，图却是废的（对比度 63.4，天空出现色块）。
少步蒸馏模型对采样器敏感，条目已用 `samplerOverride: "euler"` 钉死，不跟族默认走。

「多花时间买细节」的兑换率很差，反例很硬：
**1024²/30 步（324 s，0.145）与 768²/20 步（136 s，0.147）每单位面积细节相同**。
1024 多付的 2.4 倍时间买的是「画幅更大」，不是「纹理更细」。

### 一个被指标骗过的坑：karras 调度器

768²/20 步把调度器换成 `karras`，细节指数从 0.083 飙到 **0.580（×8.74）**，
看起来是巨大改善。实际出图**结构完全崩坏**——石桥消失，只剩一片灰泥。

原因：细节指数是高频/对比度比值，karras 在这族模型上把对比度从 39.5 压到 13.4，
分母塌下去把比值虚抬。所以界面里保留了一句实测警告，不推荐任何未验证的调度器；
`scheduler` 一栏在默认状态下留空（用引擎默认 `discrete`）。

**教训**：图像质量指标只能用来排序候选，不能替代看图。任何「指标大涨」都要回看原图。

## 5.7 LoRA 合并成权重（去审查的「彻底版」）

社区去审查产物几乎都是 LoRA，生成时必须在提示词里挂 `<lora:名:权重>` 才生效。
`sd-cli -M convert` 在 `has_active_loras()` 为真时会整模型载入内存、应用 LoRA、再导出
（`src/convert.cpp`），所以可以现场合成本机独立 GGUF。关键约束：

- **必须两步**：先合到 f16，再量化。一步直接合进 Q4_K 会被重新量化吃掉。
- **强度取作者公布值**。axiomofmind 的 `merge_info.json` 写的是 `lora_scale 0.8`
  （checkpoint 1750/2000、`adapter_tensors 504`、推荐触发词 `moss_xvstyle`、验证条件 30 步 / guidance 3.0 / 1024²）。
  随手写 1.0 不是作者配方。

量化档对「效果还在不在」是决定性的。同种子同提示词，相对 SFT 原版的逐像素平均绝对差：

| 形态 | 差异 | 体积 |
|---|---|---|
| 运行时挂 LoRA 0.8（基准） | 16.36 | — |
| 合并 → f16 | 16.77 | 10.16 GB |
| 合并 → f16 → Q8_0 | 16.46 | 5.63 GB |
| 合并 → f16 → Q6_K | 13.35 | 4.46 GB |
| 合并 → f16 → Q4_K | **2.08** | 3.22 GB |
| 直接合进 Q4_K | 2.08 | 3.22 GB |

结论：4 位档的量化步长大于 LoRA 增量，效果被整段抹平；8 位档完整保留。
所以清单里的「彻底版」落在 **Q8_0**（比 Q4_K 多 2.3 GB）。速度代价很小：
768²/20 步实测 153 s（Q8_0 融合版）vs 136 s（Q4_K），约 1.13×。

**首次运行会明显偏慢**：同一配置首跑 309 s、次跑 153 s，差的是 Metal kernel 现场编译。
应用对每套权重的首跑会给出提示，且**不把首跑计入「每步耗时」**——否则 ETA 会永久估成两倍。

## 6. 出图链路的技术约束

- **尺寸对齐**：Qwen-Image 2.1 要求边长能被 32 整除，其余族 64。不对齐会报错或出花屏。
- **进度可见**：sd.cpp 的进度条只在 stdout 是 TTY 且列宽 ≥52 时打印（`console_columns()`
  用 ioctl 取窗口宽度，管道下返回 0 直接跳过）。应用自建 pty（`openpty`）并把
  `winsize` 钉成 120 列、`TERM=xterm-256color`；用 `/usr/bin/script` 包一层不行，
  它会继承调用方的窗口尺寸，从 GUI 启动时可能是 0。
- **`--hires` 是独立开关**：只给 `--hires-scale 2` 完全不生效（输出仍是首轮尺寸、
  日志里只有一个采样阶段）。这一点在 `--help` 里是分开两行写的，很容易漏。
- **镜像会拒绝去审查仓库**：hf-mirror 对这类仓库回 403 + 64 字节说明文字，
  HuggingFace 直连同一文件正常。应用在判定为内容政策拒绝时自动切直连，并在界面说明。
- **成功判定**：以「有没有 PNG 落盘」为准，退出码只作参考（伪终端包装后不保证透传）。
- **组件不可拆**：去噪器、文本编码器、VAE（MOSS 另需分词器）必须成套，缺一即不出图。
- **遮罩和产物不能放同一层目录**：应用扫 run 目录取 PNG 当产物，`mask.png` 按文件名
  排在 `out.png` 前面，会被当成「第一张出图」（已实测踩过：自检报出「遮罩内 126 / 遮罩外 151」
  这种荒谬数，因为它在拿底图和遮罩比）。遮罩与底图副本统一放 `runs/<ts>/inputs/`。
- **产物只认 `out*.png`**：sd-cli 用 `-o out.png` / `out_%d.png`，扫目录时加前缀过滤是
  第二道保险，防止以后往 run 目录里再丢中间件时重犯同一个错。

## 8. 改图 / 局部重绘（只改画面里的一个细节）

### 8.1 凭什么能做

sd-cli 有 `-i/--init-img` + `--mask` + `--strength` 三件套，不需要 inpaint 专用模型，
也不需要 ControlNet。非 inpaint 模型走的是源码里的 `denoise_mask = mask_latent` 分支
（`src/api/generation_image.cpp`）：遮罩被降到 latent 尺度，只作为采样时的去噪掩码，
所以遮罩外等于「保留原 latent + 一遍 VAE 往返」。

### 8.2 实测：遮罩真的只改遮罩区

条件：MOSS-Image SFT Q4_K，768²/30 步 dpm++2m，strength 0.75，底图为一张 768² 出图，
遮罩为拱门区域（归一化 0.30,0.42,0.32,0.20，约画面 9%）。提示词写**整幅画面** +
「拱门里挂一盏小路灯」。

| 指标 | 数值 |
|---|---|
| 遮罩内平均绝对亮度差 | **13.2** |
| 遮罩外平均绝对亮度差 | **1.1** |
| 明显变化像素（差 > 60）遮罩内 / 外 | 9880 / 568 |
| 变化外接框（归一化） | x 0.27…0.64，y 0.36…0.60（遮罩本身 0.30…0.62 / 0.42…0.62） |
| 耗时 | 171.5 s（与同尺寸文生图同量级） |

遮罩外的 1.1 不是 0，那是 VAE 编解码往返误差——**判读方式不是「越接近 0 越好」，
而是「遮罩外必须显著小于遮罩内」**（这里差 12 倍）。界面每次改图后都会自动算这两个数
（`ImgDiff.compare`），并给出结论：只改了遮罩区 / 遮罩几乎涂满整幅 / 遮罩内改动不明显。

### 8.3 唯一真正的使用门槛：提示词要写整幅画面

非 inpaint 模型没有「局部」这个概念，它看到的是一次普通的 img2img 去噪，
遮罩只是告诉它「哪些 latent 从原图起步」。所以：

- ✗ 只写「an old stone lantern」→ 实测遮罩区基本没变，只多了一点云雾状纹理
- ✓ 写「a stone arch bridge over a river, soft daylight, **an old stone lantern beside the arch**」
  → 石灯笼才真的出现在遮罩里

这条已写进界面的提示词占位文案里，不靠用户自己悟。

### 8.4 强度（strength）的取舍

引擎默认 0.75，也是本应用推荐的起点：

- `< 0.5`：遮罩区常常只剩一点残影。非 inpaint 模型没有专门的 mask 注入，
  强度太低时「原图信息」压过「提示词」，改不动。
- `0.7 – 0.88`：推荐区间。遮罩区基本重画，遮罩外保持稳定。
- `> 0.9`：接近整幅重绘，遮罩外的稳定也会变差（此时还不如直接文生图）。

### 8.5 尺寸怎么定

改图的尺寸由底图决定，不由参数面板决定：

- 选底图时读**像素**尺寸（不是 `NSImage.size`——那是点，2x 屏上只有像素的一半，
  按它导出的遮罩会缩水一半）。
- 底图边长不是族对齐倍数（32 / 64）时，按**最近**倍数取整，引擎把底图重采样到这个尺寸。
  用「最近」而不是向下取整：1000 px 向下取整成 960 差 4%，取最近只差 0.6%。
- 换模型和点档位都不会冲掉底图尺寸（`adoptDefaults` / `apply` 里回填）。
  改图模式下档位只留步数。

### 8.6 每次 run 都是自包含的

`runs/<ts>/` 里同时有：`inputs/base.<ext>`（底图副本）、`inputs/mask.png`（遮罩）、
`out.png`（结果）。「改了什么」只有三样摆在一起才讲得清，也方便事后复盘。
出图后点「继续改这张」会把结果直接接成下一轮底图，改多处细节不必反复选文件。

### 8.7 这条链路上踩到的坑（都真实发生过）

- **遮罩 PNG 与出图同目录** → 被当成产物，自检拿底图和遮罩比，报 126/151。
- **`--img-cfg-scale` 不能用**：源码里它只对 inpaint / edit 专用模型生效，其它模型
  传了会直接抛 `sample.guidance.img_cfg is not supported by this model with these inputs`。
- **`--hires` 与 mask 叠加未验证**：源码有 `hires_mask` 分支，但没实测，应用在改图模式下
  一律不传 hires，避免把两个未验证的东西叠一起。
- **SwiftUI DragGesture 不适用于画笔**：快速拖动会丢采样点，画出来是断续的珠子，
  所以遮罩画布是 `NSView` + `mouseDown/Dragged/Up`。

## 9. 无人值守自测

```sh
MM_IMG=moss-base-q4 MM_IMG_PROMPT="一只橘猫趴在木桌上" MM_IMG_EXIT=1 \
  ./build/MindModel.app/Contents/MacOS/MindModel
# -> MM_IMG_RESULT OK model=... files=1 path=... elapsed=...
```

与界面共用同一套参数组装与日志解析，用来复现「一直转圈不出图」这类只在界面上可见的问题。

改图另有专用入口，跑完连自检数值一起打印：

```sh
MM_EDIT=~/Downloads/MindModel/images/moss/runs/<ts>/out.png \
MM_EDIT_RECT="0.30,0.42,0.32,0.20" MM_EDIT_STRENGTH=0.75 MM_EDIT_EXIT=1 \
MM_EDIT_PROMPT="a stone gate ..., a small lamp hanging inside the archway" \
  ./build/MindModel.app/Contents/MacOS/MindModel
# -> MM_EDIT_RESULT OK path=.../out.png elapsed=171.5s mask=.../inputs/mask.png
#    report=遮罩内差异 13.2 · 遮罩外 1.1（遮罩占画面 9%）—— 只改了遮罩区，符合预期
```

`MM_EDIT_RECT` 会走 `MaskStroke.fill` 合成笔画，再交给**真实的 MaskRenderer** 渲染，
而不是塞一段现成 PNG——否则要验的东西（坐标翻转、半径换算、单点/多点分支）就被绕过去了。

截图回归用：`MM_TAB=image MM_IMG_MODE=edit MM_IMG_BASE=<图片>` 可直接落在改图面板，
并填好底图与示例遮罩。


### 5.6.2 蒸馏档是 1024 大图的最优加速路径

同一默认提示词（红苹果）下，1024² 用「MOSS SFT + 8 步蒸馏 LoRA，euler，cfg 1.0」：

- 耗时 **90 s**（常规 30 步要 324 s，3.6 倍差）
- 观感干净：水滴高光、木纹、背景虚化都清楚，没有过饱和/发脆/噪块

但要分清两种场合：
- 主体单一的常见题材（静物、人像、产品图）→ 蒸馏档 90 s 完全够用
- 复杂场景的高频纹理（砌石、植被、远景层次）→ 蒸馏档会略柔，
  细节指数 0.097 vs 常规 20 步 0.147

另有一条由改动引出的耦合 bug：族默认采样器改成 `dpm++2m` 后，蒸馏条目会被带坏，
所以它用 `samplerOverride: "euler"` 钉死；预设的步数缩放对蒸馏模型也一律不生效
（8 步蒸馏按 8 步训练，预设把它放大成 12 步会破坏调度、配 cfg 1.0 更容易发散）。
