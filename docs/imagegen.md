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

未做：官方 Qwen-Image-2.1 Q4_K 未下载，所以没做「官方 vs 衍生」的同题三图对比；
去审查的**效果**本身未验证——那需要 NSFW 提示词，不在本应用的验证职责内，也不代跑。

## 6. 出图链路的技术约束

- **尺寸对齐**：Qwen-Image 2.1 要求边长能被 32 整除，其余族 64。不对齐会报错或出花屏。
- **进度可见**：sd.cpp 的进度条只在 stdout 是 TTY 且列宽 ≥52 时打印（`console_columns()`
  用 ioctl 取窗口宽度，管道下返回 0 直接跳过）。应用因此用 `/usr/bin/script -q /dev/null`
  包一层伪终端，否则整个采样过程一行进度都没有，界面只能干等。
- **成功判定**：以「有没有 PNG 落盘」为准，退出码只作参考（伪终端包装后不保证透传）。
- **组件不可拆**：去噪器、文本编码器、VAE（MOSS 另需分词器）必须成套，缺一即不出图。

## 7. 无人值守自测

```sh
MM_IMG=moss-base-q4 MM_IMG_PROMPT="一只橘猫趴在木桌上" MM_IMG_EXIT=1 \
  ./build/MindModel.app/Contents/MacOS/MindModel
# -> MM_IMG_RESULT OK model=... files=1 path=... elapsed=...
```

与界面共用同一套参数组装与日志解析，用来复现「一直转圈不出图」这类只在界面上可见的问题。
