# MindModel

这台机器能跑哪个模型、跑多快、为什么是它。

> **🌐 官网**：https://sxhfut.github.io/MindModel/ ｜ **📦 下载**：见 [Releases](https://github.com/sxhfut/MindModel/actions)（三平台安装包）｜ **🖥 无需安装**：`cargo run -p mindmodel-server` 后用浏览器打开

本地模型的选型有个常见麻烦：网上按「显存够不够」列的清单，把权重体积当成唯一门槛，忽略了 KV cache、上下文长度和内存带宽。照单下了一个 70 GB 的模型，上了 30K 上下文才发现余量吃掉一半，生成速度 4 tok/s。

MindModel 把选型拆成能算的几步：预算、需求、上下文、速度、能力分。给定机器和任务，给出一个结论，以及结论背后的每一个数字。预算、上下文、速度与能力分全部在本机计算，不上传任何本机数据；只有主动使用「在线模型」搜索或下载时才会联网。

```
$ mindmodel scan
芯片      : Apple M5 Max
统一内存  : 128.0 GB（unified=true）
工作集    : 107.5 GB
预算      : 102.4 GB
带宽实测  : 344 GB/s（峰值；中位 336 · 最低 330）

可承载 78/79 个内置候选；建议档位 ≈117B-A5B
```

## 界面

![总览](docs/shots/overview.png)

总览页给出预算来源、带宽实测值、当前可承载的模型档位，以及各分类的容量分布。

![任务推荐](docs/shots/task-multiselect.png)

任务页支持多选。选中的任务会合并成一个筛选条件，页面上写明每道门槛的数值、被砍掉多少候选、首选模型的能力分拆解。合成规则见下文。

![筛选过程](docs/shots/task-narrow.png)

筛选过程逐步显示：候选池 79 → 去掉非对话模型 → 容量 → 上下文 → 速度 → 中文 → 通过 19。哪一道门槛砍得最狠，一眼能看出来。

## 判定怎么算

```
预算   = min(平台建议工作集, 0.80 × 物理内存)
需求   = 权重 + KV + 运行时(1.6 GB)
KV     = 2 × 层数 × KV头数 × head_dim × 2B × 上下文
速度   = 实测带宽 × 0.45 ÷ (权重 × 激活占比 + 0.25)
档位   = 需求/预算 ≤ 40% 余量足 / 72% 流畅 / 92% 可运行 / 115% 偏紧 / 超出
```

速度这一行是整个工具的核心。每生成一个 token，都要把参与计算的权重从内存里完整读一遍，所以速度大致等于带宽除以每 token 的字节数。MoE 只读被激活的专家，`0.45` 是实测拟合出的效率系数，不是理论峰值。

三条实现上的约束，都是踩过坑之后定下的：

1. **MoE 的激活占比不钳下限。** 钳到 0.25 会把 30B-A3B 当成 6B，系统性高估大体积 dense 模型。
2. **GGUF 数组按真实元素个数跳过。** 分词表动辄 12.8 万条，截断一次后面全部错位，得出的参数量是假的。
3. **估算值可以被实测覆盖。** 跑过一次 generate 之后，界面用实测值，并用颜色区分两者来源。

## 多选任务的合并规则

真实场景很少是单一任务。同时要"写论文 + 看图表"时，两套门槛怎么合成写死在代码里（Rust `task.rs` 与 Swift `TaskBlend` 逐条对齐）：

| 维度 | 合并方式 | 理由 |
|---|---|---|
| 七维权重 | 每个任务先归一化到 sum=1 再取均值 | 原始权重之和不同的任务混在一起，等于偷偷给某些维度加码 |
| 上下文门槛 | 取最大 | 组合里有一个要 64K，就必须撑得住 64K |
| 速度门槛 | 取最高 | 有一个要 28 tok/s，就按 28 筛 |
| 中文门槛 | 任一任务以中文为主即生效 | 放宽会让中文语感 3.0 的模型拿下中文写作 |
| 模态门槛 | 任一任务需看图，则排除纯文本模型 | 图表理解是硬需求，不是权重高一点 |
| 家族修正 | 按各任务取均值 | 否则只要选了编码，写作分就被整体腰斩 |

门槛一律取最严。取平均时，"写论文 + 看图表"会被一个两样都不行的中庸模型夺冠。

候选池只按模态收窄，不按类别收窄。多模态模型同样是称职的文本模型，Qwen3-VL 30B-A3B 的中文和写作都不弱；按类别把文本任务的候选池砍到 34 个是错的，会白白丢掉好候选。只有明确要求看图的任务才筛 `vision > 1.5`。

筛选账目必须闭合。某道门槛把候选砍光时会自动退回上一级，否则用户永远拿不到结果；此时账目标 `(已放宽)` 并单独给一行警告，不会出现"速度 -34… 通过 19"这种自相矛盾的数字。

## 页面

| 页面 | 内容 |
|---|---|
| 总览 | 机器信息、预算、带宽、建议档位、容量分布、模型体检 |
| 任务 | 12 类任务多选，门槛明细，首选与备选，筛选过程账目 |
| 在线模型 | 在应用内搜索 HuggingFace + 魔搭的 GGUF 模型，清单外也能找，按下载量排序、展示 license，一键下载 |
| 导入 | 拖入 GGUF 或整个目录，自动识别分片与投影器，改模型名，批量注册进 Ollama |
| 模型 | 已装模型列表，量化/参数量/上下文/能力标签，搜索排序，多选删除，磁盘体检与孤儿 blob 回收 |
| 硬件 | 完整探测结果，重新实测带宽，导出报告 |
| 实测 | 对已装模型跑一次生成，记录 tok/s，覆盖估算值 |
| 对话 | 直接调用本机 Ollama 模型，支持图片输入，流式输出，记录实测速度；**会话落盘**，可切回、重命名、删除、续聊 |
| 智能体 | 让模型动手：读文件、列目录、搜索、写文件、跑命令、**本机生图**，工具调用循环，写与命令需确认 |
| 生图 | 文生图（diffusion）走另一套权重与运行时：清单按「改到了哪一层」标注，组件成套下载、下载后 sha256 校验，提示词直接出图；**还能改图**——涂一块遮罩只重绘那一块；画质有实测归因（采样器/尺寸/步数各自的影响），LoRA 可现场融合成独立权重 |

模型清单内置 79 条，覆盖十类：通用对话、代码、推理、多模态理解、Agent、轻量、图像生成、语音、向量、重排。只有可对话的类别参与对话选型——把图像生成模型混进推荐列表，会让它拿下"首选"并打印一个编造出来的 tok/s。

## 会话持久化

对话页每次发送后立即落盘，体现为三件事：

| 行为 | 落点 | 说明 |
|---|---|---|
| 会话列表 | `~/Library/Application Support/MindModel/chat/index.json` | 只存元信息（标题、时间、条数、模型），正文单独存 |
| 单条会话 | `.../chat/<id>.json` | 消息、模型名、创建/更新时间；图片只留 `file:img/xxx.png` 引用 |
| 图片本体 | `.../chat/<id>/img/` | 按需读、随会话一起删；删会话时整棵目录带走 |
| 索引重建 | 读不到索引时扫目录 | 索引是**缓存**不是账本，坏了能自己长回来 |

### 会话的搜索、导出与回收

三条都是"会话攒多了"才暴露的问题，做完才算能用：

- **搜索**：会话行放一个过滤框。会话攒到十几条之后，下拉里靠肉眼翻已经不现实。
  当前会话即使不匹配也**钉在列表首位**——选择器的选中值必须在候选列表里，
  否则会出现「下拉显示 A、选中其实是 B」。计数写「命中 N/M」，不含被钉住那条。
- **导出**：「导出」给当前会话、「全部」给所有会话，落在桌面。
  产物是**一个目录**：`会话.md` + `img/`，图片用相对路径引用。
  不塞成一个文件，是因为图片本来就是盘上的文件，编回 base64 只会让 markdown 变成乱码。
  目录名用 `yyyyMMdd-HHmm` 而不是 `HH:mm`——冒号在 APFS 上虽然写得进去，
  Finder 会显示成 `/`，看着像一个路径。
- **回收**：`chat/<id>/` 在、`chat/<id>.json` 不在，就是一个孤儿。
  这种孤儿会真实产生（Finder 里删了 .json、某次升级中途崩过），图片没人指着就一直占盘。
  提示条给出「N 个目录 / 占多少」，清理**移入废纸篓**。
- **删会话也是移入废纸篓**。同一个应用不能有两套规矩：无主数据块回收是可恢复的，
  删会话却永久销毁，明显不一致。废纸篓不可用（外接盘没废纸篓）时才退回直接删——
  否则用户点了删除、记录还在，比删不掉更让人困惑。

三条设计取舍：

- **没有用户消息就不写盘**。空会话不进列表——否则每次打开应用都多一条「新会话」。
- **标题一旦生成就不再覆盖**。取第一条用户消息裁 28 字；手工重命名之后 `persist` 不会把它改回去。
- **索引读时剔除幽灵项**。会话文件被外部删掉、索引里还留着条目时，`loadIndex()` 直接跳过，
  不用等下一次重建。

图片外置有个必须守住的边界：**老的裸 base64 仍要能读**。外置之前落盘的历史会话里存的是
一整段 base64，如果只认 `file:` 引用，升级一次就等于把用户所有带图历史读成空白。
所以 `imageData()` 两种形态都认，`save()` 边写边迁移，迁移是幂等的。

续聊会按会话里存的 `model` 恢复模型选择。同目录下 `dsh-sessions/` 是 dsh 引擎自己的会话根，
与上面这套**互不相干**——两套引擎的格式不同，混在一起会互相踩。

## 模型从哪里来

MindModel 专注**本地模型**，模型来源分三层，相互补充：

| 来源 | 说明 | 是否自动 |
|---|---|---|
| 内置精选目录（79 条） | 精心挑选 + 手工标注适配数据（体积/KV/速度），是推荐引擎的权威源 | 手工维护（改清单后跑 `gen_models_toml.py`） |
| 在线搜索（HF + 魔搭） | 应用内直接搜 HuggingFace 和魔搭的 GGUF 模型，清单外也能找，按下载量排序 | 实时（每次搜索都拉最新） |
| GGUF 导入 | **任意 .gguf 均可导入，无模型白名单**——从任何渠道下的本地文件都能注册进来用 | 手动导入 |

内置目录的价值在"适配判定"（这台机器能不能跑、跑多快），这些数据需要手工标注，无法自动生成；所以它不自动刷新。清单之外的模型由"在线搜索 + 无白名单导入"覆盖——你在 HuggingFace、魔搭、网盘、任何地方找到的 GGUF，都能导进来用，不受内置 79 条限制。

### 在线模型的源与自定义端点

- HuggingFace 源默认走 `https://hf-mirror.com` 镜像（国内可达），魔搭走 `modelscope.cn` 直连；两源独立容错，一个失败不影响另一个。
- 设 `HF_ENDPOINT` 可换源，例如 `HF_ENDPOINT=https://huggingface.co ./build/MindModel.app/Contents/MacOS/MindModel`，或指向自建镜像。写站点根（`https://host`）或直接写到 `/api/models` 都行，应用会归一化。
- **搜索、仓库文件列表、详情页、下载直链、以及调用 `huggingface-cli` 时的环境变量，全部共用这一个站点根**；不会出现"搜索走官方站、下载还打镜像"的分裂。用户已设置的 `HF_ENDPOINT` 不会被 CLI 下载路径覆盖。

## 生图（与对话完全不同的技术栈）

对话页的模型只做文本生成与看图理解，**没有任何文生图能力**。出图要另一种权重（DiT + VAE）
和另一个运行时。

- 运行时选 **stable-diffusion.cpp**（单二进制、Metal、随 `.app` 分发），不用 ComfyUI——
  后者是一条 Python + torch 依赖链，对一个原生 Swift 应用来说代价过大。
- 覆盖 Qwen-Image 1.0 / Qwen-Image-2.1 / MOSS-Image Base / SFT。
- **不需要工作流**：ComfyUI 的工作流本质是「模型 + 步数 + 引导 + 尺寸」的固化形式，
  这里拆成提示词框加四个数字，换模型时按该族官方推荐值自动切换。
- 清单把「uncensored 改到了哪一层」作为一等字段：官方原版 / 改了图像权重 / 只换编码器 /
  只是量化。多数仓库标题写 uncensored 但只换了文本编码器，对出图没有可测量影响。
- 下载后按 HF 元数据精确校验体积与 sha256；国内默认走 `hf-mirror`，可用 `HF_ENDPOINT` 覆盖。
- 支持 LoRA：`--lora-model-dir` 只是解析目录，真正生效要靠提示词里的 `<lora:名:权重>`，
  应用在有 LoRA 的条目上会自动注入。MOSS 的 8 步蒸馏 LoRA 实测 756/756 张量全部命中。
- **LoRA 可以合成本机独立权重**：清单里有「权重已合并」条目，现场把社区 LoRA 按作者强度
  融进去噪器，产出不依赖任何触发词的 GGUF。必须两步（先合到 f16 再量化）：
  直接合进 4 位权重的效果会被重新量化抹平（实测差异 2.08 / 8 位 16.46）。
- **画质有实测归因，不靠感觉**：同种子对照下，采样器是第一杠杆（euler → dpm++2m 细节
  +45%～77%，耗时不变），尺寸低于训练分辨率必然发软，堆步数收益很低（10→30 步仅 +18%，
  代价 3.2 倍时间）。MOSS 两族默认采样器已改为 `dpm++2m`；512² 只用于看构图。
- 实测（M5 Max / 128 GB，MOSS-Image Base Q4_K）：512² 约 3.0 s/步、1024² 约 19.4 s/步；
  768²/20 步约 136 秒、1024²/30 步约 324 秒；512² 构图 + 高清重绘 ×2 得 1024² 约 241 秒。
  首次使用某套权重含 Metal kernel 编译，首跑约为稳态的 2 倍（309 s vs 153 s）。

### 改图（只改画面里的一个细节）

不是只有「从零生成」。切到「改图」后：选一张底图（或直接点出图上的「继续改这张」），
用画笔把要改的地方涂红，写一句提示词，就只重绘涂过的那块。

- 走 `-i/--init-img` + `--mask` + `--strength`，**不需要 inpaint 专用模型**，也不需要 ControlNet。
- 实测（768²/30 步，strength 0.75，遮罩占画面 9%）：遮罩内平均绝对差 **13.2**、
  遮罩外 **1.1**——遮罩外那 1.1 是 VAE 编码解码往返误差，即真的只改了遮罩区。
  每次改图后应用会自己算这两个数并给出结论，不用靠眼睛猜。
- 门槛有两条，第一条是决定性的：**遮罩要涂在那个东西该出现的位置**。
  反例实测：同一块水面遮罩，只写局部物体、和写整幅描述+石灯笼，两版遮罩内都变了
  16000+ 像素，**都没长出石灯笼**，只是水面多了层雾。第二条是**提示词写整幅画面**
  并说明遮罩里改成什么（正例：遮罩涂在拱洞口 + 「一盏灯挂在拱门里」→ 真的挂上了）。
- 自检数值的边界说清楚：它只能证明「改动被限制在涂过的地方」，不能证明「变成了你要的样子」。
- 尺寸由底图决定（读像素尺寸、按族对齐倍数取最近值），强度 0.7–0.88 是推荐区间。
- 每次 run 目录自带 `inputs/base.*`、`inputs/mask.png`、`out.png`，改了什么一目了然。

细节见 `docs/imagegen.md`。

## 推理后端（文本这条线）

先说清楚边界：**生图与改图不在这套抽象里**。oMLX 与 Ollama 都是 LLM/VLM 服务器，
不提供扩散模型管线，所以生图那条线保持自立（内置 `sd-cli`）。这里抽象的是对话、
智能体、实测用到的**文本推理**。

两种线协议，两套适配器：

| 类型 | 路径 | 谁在用 | 速度数据来源 |
|---|---|---|---|
| Ollama 原生 | `/api/chat`、`/api/generate`、`/api/tags` | Ollama | 服务端 `eval_count/eval_duration`，精确 |
| OpenAI 兼容 | `/v1/chat/completions`、`/v1/models` | oMLX、vLLM、LM Studio、llama.cpp server | `stream_options.include_usage` 拿服务端计时；拿不到才退化按分片估 |

差异不止路径，有三处必须显式处理，否则错得无声：

1. **多模态图片**：Ollama 收裸 base64 数组；OpenAI 要 `content` 数组 + `data:` URL。
2. **工具调用**：Ollama 的 `role:tool` 按 `name` 配对；OpenAI 必须用 `tool_call_id`
   与 assistant 的 `tool_calls` 一一对应，缺了第二轮就 400。
3. **思考通道**：思考型模型（`qwen4-35b`、mindchan 系列）先吐 `thinking` /
   `reasoning_content`，`content` 长时间是空串。不单独收起来，界面就是「点了没反应」。

`/v1` 这一层做得归一化：少写会拼成 `/chat/completions`（404），多写会成
`/v1/v1/chat/completions`（404），两种都自动吸收。

选后端的位置：**实测页顶部「推理后端」卡片**——可切换、可探测、可加任意
OpenAI 兼容端点；对话页标题栏也有一个快捷切换。

默认仍是 Ollama，因为实测下来它不是最慢的那个：同模型下 MLX 在 3B 稠密上快
12–18%，但在 30B-A3B 这类 MoE 上反而慢 7%（关缓存后慢 14%）。数据与口径见
`docs/backends.md`。

跨后端对照用 `build/tools/backendbench`（与 App 共用同一份 `Sources/Backends.swift`，
量的就是应用真实路径）：

```bash
./build/tools/backendbench \
  --spec "ollama|http://127.0.0.1:11434|qwen2.5:3b" \
  --spec "openai|http://127.0.0.1:8099|qwen2.5-3b|$OMLX_KEY" \
  --tokens 128 --runs 3
```

细节见 `docs/backends.md`。

## 智能体（两套引擎）

「智能体」页有两套引擎，不是替换关系：

| | 内置 | DeepSeek Harness |
|---|---|---|
| 实现 | `Sources/Agent.swift`，App 内直接跑 | `Sources/DSHBridge.swift`，外部 dsh 子进程 |
| 依赖 | 无 | Node + `@deepseek-ai/dsh` |
| 工具 | 6 个（读/写/列/搜/联网/命令） | 14 个（fs/edit/grep/web/skill/subagent/todo/goal/workflow/jobs/bash…） |
| 步数 | 上限 12 | dsh 自己的循环（带中途压缩） |
| 权限 | 写/命令前弹窗确认 | dsh 沙箱策略（可显示审批、但不能回应） |
| 会话 | 单轮 | 持久化，可续聊 |
| 适合 | 小任务、要逐步确认、不想装 Node | 长任务、多工具组合、要可审计轨迹 |

**默认仍是内置。** 没装 dsh 时界面上不会出现第二个选项。

dsh 引擎启用时，界面上多一块「任务状态」面板，全部数据来自 `session.event` 流，
不需要额外请求：

| 面板 | 事件 | 说明 |
|---|---|---|
| 计划模式徽章 | `plan/mode` | `{ active }` |
| 待办清单 | `todo/write` | **整表替换**，无增量更新 |
| 子代理 | `subagent.started` / `finished` | 步骤按 `sessionId` 归到子会话，标「子代理」 |

长任务里还会显示上下文压缩（`compaction/*`）与斜杠命令（`command/run`）。
审批（`approval/asked`）能显示但**无法回应**——SDK 协议只有单向通知。

一个容易踩的坑：profile 必须用 **`sdk` 模板**（`dsh-base` + `dsh-sdk-app`，86 插件 / 14 工具）。
用 `sdk-minimal` 模板只有 2 个工具（bash / pwsh），表现为"不管让它干什么都去调 bash"。
应用首次启用会自动建 `mindmodel-agent` profile。

### 交付物与过程密度

两件事直接来自使用中的抱怨：「生成图片直接扔桌面了，界面里也看不到」和
「溜了一大堆处理过程文字」。

- **交付物卡片**：产物落在文件系统上，协议里没有「这是我做的东西」这条消息
  （`present` 工具在 `sdk` 模板里没启用）。所以 `DSHArtifactScanner` 扫步骤文本里的
  绝对路径 → 后缀白名单 → `stat` 验真 → 按开始时刻过滤 → 归一化去重（`/tmp` 与
  `/private/tmp` 是同一个文件）→ 最多 12 个。图片给缩略图，其余给一行名字 + 大小，
  点开用默认程序打开、右键在访达定位。扫描是**边跑边扫**，不是结束才扫。
- **过程密度**：默认「精简」。藏掉轮次分隔（`第 N 轮`）与压缩提示，其余压成
  「图标 + 标题 + 参数摘要」一行，只露最近 6 条 + 「展开其余 N 条」。
  工具行的摘要由 `DSHStepDigest` 挑关键参数生成（`调用 read (file_path=data.txt, limit=1)`），
  不能直接截 `detail` 第一行——那是多行 JSON，第一行永远是 `{`。

细节与四个过滤条件的由来见 `docs/dsh-integration.md` §3.5 / §3.6。

### 智能体也会生图

内置引擎有 `generate_image` 工具，dsh 引擎没有——它是外部进程，拿不到 App 里的类型。
给它的只有两样东西：一个脚本 + 一段话。

- **脚本**：`~/.mindmodel/bin/mindmodel-imggen`，每次跑智能体前按当前权重重写一遍。
  落点刻意**不含空格**——放 `Application Support` 里时，实测 dsh 重构命令会漏引号，
  直接 `bash: /Users/xxx/Library/Application: No such file or directory`（exit 127）。
- **话**：`cliHint()` 拼在任务前面，给完整命令形状 + 六条禁令（不 curl 网图、不用 `write`
  造 png、不搜网页、不调云端 `image-generation` 技能、不写 README/日志、慢是正常的）。

两套引擎共用 `ImgArgs.build()` **唯一构造点**，避免「界面能出图、agent 出不来」的分叉。
外部引擎那条路的实测记录（三次踩坑与修法）见 `docs/dsh-integration.md` §3.7。

另外，扫描器对图片产物加了**魔数校验**：扩展名是 `.png` 但前 12 字节不是 PNG 头的不算交付物。
起因是 agent 会先 `write` 一个占位文本到目标路径——真命令成功时被覆盖、看不出来，
失败时就会伪造成一张「已出好的图」。扩展名可以随便写，文件头骗不了人。

dsh 是 Node 运行时，所以桥的是**协议**不是实现：stdin/stdout 上的
newline-delimited JSON-RPC 2.0，整个协议只有三个请求（`initialize` /
`session/prompt` / `shutdown`）加四个通知（`session.event` / `session.status` /
`subagent.started` / `subagent.finished`）。

关键一点：dsh 的模型可指向本地。它的 LLM 适配器读 `$DEEPSEEK_BASE_URL`，
形状是 OpenAI chat/completions，所以 Ollama 与 oMLX 都能接，跟着「推理后端」开关走：

```bash
# 一次性建 profile（应用也会自动代劳）
npx @deepseek-ai/dsh --profile mindmodel-agent --from-default-profile sdk --dump-config

# 验证协议本身（JS 探针）
DEEPSEEK_BASE_URL=http://127.0.0.1:8099/v1 DEEPSEEK_API_KEY=<key> \
  node Integrations/dsh/probe.mjs "只回答两个字：在线"

# 验证 Swift 侧的桥（App 里真正跑的代码）
DSH_CWD=/tmp/某目录 build/tools/dshrun "读 data.txt 第一行，只回答内容"
```

两条命令不可互相替代：探针验协议，`dshrun` 验桥。事件映射、帧判别、覆盖层生成
与端点拼装共 166 项断言，夹具是真实抓下的协议帧（`tools/DSHTests/fixtures/`）。

### 科研搭子：技能目录与引用核验

外部引擎要当科研助理用，光「能调工具」不够，还得**该走的流程走得到**、
**引用停得住**。这两块各补了一层（细节与实测数据见 `docs/dsh-integration.md` §七）：

- **技能接入**：dsh 只扫 `~/.dsh/skills`、`<project>/.dsh/skills` 这几个根，
  而本机的技能在 `~/.workbuddy/skills`——位置对不上，agent 看到的是「没有技能」，
  且不报错。现在把科研线那 23 个（文献综述、引用核验、统计分析、绘图、
  写作与审稿回复、申报、降 AIGC）用符号链接挂到 `~/.mindmodel/skills`，
  覆盖层里加 `customSkillDirs`。实测合成后目录共 131 条（其中 108 条来自 dsh 自带），
  约 2 万字符；简介上限压到 120 字，否则本地 32K 上下文会被目录吃掉。
- **引用核验**：提示词压不住编造（实测：明确禁止后仍写出三个真实但错配的 arXiv 号
  加三个 404 DOI，并声称「严格遵循」）。所以加机器闸门：逐条解析 arXiv id / DOI、
  比对标题、判「通过 / 标题错配 / 标识不存在 / 无法核验」，网络失败一律不算通过。
  任务收尾自动跑，只对确实带引用标识的笔记发起。

```bash
build/tools/skilllink --install     # 挂技能（幂等，顺带清理过期链接）
build/tools/citeaudit 笔记.md        # 核验引用，有问题非零退出
```

顺带修掉一个更严重的问题：本地 Ollama 模型在 dsh 里**根本跑不起来**——
用户级设置里的 `reasoningEffort: high` 被原样带进请求，Ollama 对不支持 thinking
的模型直接 400，而 dsh 收到 400 后**不报错、直接转 idle**，界面表现是
「点了开始什么都没发生」。修法在覆盖层里对本地端点写
`llm-deepseek.thinking: disabled` + `reasoningEffort: off`（三个想当然的写法都已验证是死路，
见文档）。修完实测 4.6 秒出答复。

### 动画：模型写 SVG，本机转码

本机没有视频扩散模型，`sd-cli` 只出静态图。所以「动画」这条链路的形状是
**模型写 SMIL 动画 SVG → `mm-anim` 逐帧渲染 → ffmpeg 合成 GIF/MP4**：

```bash
mindmodel-anim --svg ball.svg --duration 2 --fps 12   # → ball.gif + ball.mp4
```

`mm-anim` 随包在 `Contents/MacOS/`，并在 `~/.mindmodel/bin/mindmodel-anim` 留一个
不含空格的启动器；智能体启动时自动注入用法说明，不会自己去 `pip install` 渲染库
或手拼 ffmpeg（实测三条路对比：给了命令 98.5 秒，不给 415 秒）。

抽帧靠 Chrome/Edge/Chromium 的 headless（`pauseAnimations()` + `setCurrentTime(t)`
精确 seek），合成靠 ffmpeg；两者缺哪一个都报明确错误、退出码 6，不会假装成功。
交付物卡片里 GIF 归图片、MP4 单列视频行。细节与三个坑见 `docs/dsh-integration.md` §八。

已知限制、踩坑记录与实测数据见 `docs/dsh-integration.md`。

## 架构

一套算法，三种壳。内核是 Rust 纯逻辑，外层 Tauri 桌面 / 浏览器兜底 / CLI 三种入口共用同一份前端：

```
        ┌─ Tauri 桌面 ──┐
        │ macOS/Win/Linux│
        ├─ 浏览器兜底 ──┤      ┌──────────────────────────────┐
        │ 麒麟/龙芯/服务器│─────▶│  共享前端 ui/                 │
        └─ 命令行 CLI ──┘      │  (Vite + 原生 JS)            │
                               └──────────────┬───────────────┘
                                              │
              ┌───────────────────────────────▼───────────────┐
              │  Rust 内核（零外部依赖）                       │
              │  core   · gguf / advisor / catalog / task     │
              │  probe  · 硬件探测（按 target 编译）           │
              │  backend· Ollama / llama.cpp / MLX 抽象       │
              │  server · 本地 HTTP（/api/scan·engines·advise）│
              └───────────────┬───────────────────────────────┘
                              │
              ┌───────────────▼───────────────┐
              │  data/models.toml · 79 条清单  │
              └───────────────────────────────┘
```

算法全在本地跑，不依赖网络。Swift 版（macOS 桌面）与 Rust 版是同一套公式的独立实现，用断言维持两端选型逐字一致。桌面版另有一个独立的「在线模型」搜索/下载功能，那部分需要联网。

## 命令行

Rust 版是同一套算法的独立实现，用于交叉校验和 CI：

```
mindmodel scan                              硬件体检 + 带宽实测 + 预算
mindmodel advise [--ctx 16384] [--purpose writing|coding|reasoning|vision|longdoc|alwayson]
mindmodel task [--tasks paper,lit,code,...] [--ctx 16384] [--bandwidth 344] [--budget 102.4]
mindmodel parse <文件...>                   解析 GGUF 头部（含分片/投影器识别）
mindmodel list                              列出内置模型清单
mindmodel engines                           检测本机推理后端
```

`--bandwidth` 与 `--budget` 用于离线复算：拿到别人的报告时，可以指定同样的输入验证结果。

无 GUI 平台还有浏览器兜底：`cargo run -p mindmodel-server` 起本地 HTTP 服务，浏览器打开 `http://127.0.0.1:8462` 即用（见 `shells/browser/README.md`）。

## 编译

macOS 桌面版（SwiftUI，无第三方依赖）：

```bash
./build.sh              # 产出可直接双击运行的 build/MindModel.app
./make-dmg.sh           # 产出 build/MindModel-<版本>.dmg（拖动安装）
./make-dmg.sh --zip     # 额外产出单文件 build/MindModel-<版本>.app.zip
./make-icon.sh          # 改了图标设计才需要跑：Tools/IconGen.swift → AppIcon.icns
```

**要找能直接运行的程序，就是 `build/MindModel.app`** —— `./build.sh` 每次都会重新生成它，
也是开发时 `open build/MindModel.app` 启动的那一份。DMG 里装的是它的副本，`.app.zip` 是同一份的单文件打包；三者同源，不要同时改多份。

`swiftc` 以 `-target arm64-apple-macos14.0` 直编，所以产物是 **Apple Silicon 专属、macOS 14+**，Intel Mac 跑不了。`LSMinimumSystemVersion` 也是 14.0。要支持 Intel 需改成 universal 二进制并重编（改 `build.sh` 的 `-target` 加 `x86_64`，或用 `lipo` 合并两份）。

### 打包 DMG

`./make-dmg.sh` 只依赖系统自带的 `hdiutil` / `ditto` / `PlistBuddy`，不需要第三方 `create-dmg`：

- 版本、最低系统、架构从 `Info.plist` 和 `file` 自动读，不写死；
- 卷内含 `MindModel.app`、`/Applications` 快捷方式、`安装说明.txt`（写明架构限制、签名状态、首次打开方法）；
- 生成后跑 `hdiutil verify` 校验 CRC，并**挂载卷逐项核验**可执行文件、Info.plist、图标、快捷方式都在；
- 输出 `build/MindModel-0.1.0.dmg`（UDZO 压缩只读 / HFS+），打印体积与 SHA-256。

常用参数：`./make-dmg.sh --rebuild` 强制先重新编译；`--zip` 额外生成单文件 `.app.zip`（`ditto --keepParent` 打包、解压即得 `MindModel.app`，脚本内用 `unzip -t` 自检）；两个开关可叠加；`OUT=/path/x.dmg ./make-dmg.sh` 自定义输出位置。

**分发限制（别忽略）**：当前是 **ad-hoc 签名、未公证**，没有 Developer ID 证书。别人双击会看到「无法验证开发者」，需右键→「打开」或执行 `xattr -dr com.apple.quarantine /Applications/MindModel.app`。要对实验室外部正式分发，必须先做 Developer ID 签名 + Apple 公证，再重新打包。另外 DMG 每次生成的 SHA-256 都不同（卷创建时间/UUID 不同），内容一致但字节不可复现，属正常。

图标是代码画出来的，不是位图：`Tools/IconGen.swift` 用 Core Graphics 在 1024 坐标系里绘制，一次输出 10 个尺寸的 iconset（16/32/64px 走简化画法：弧线加粗、去掉斜线与节点，否则小尺寸糊成一团），再由 `iconutil` 打包成 `AppIcon.icns` 入库。改配色或造型只改这一个文件。

Rust 核心与命令行：

```bash
cd rust
cargo test          # 26 个测试（24 core + 2 backend），其中 5 条钉住与 Swift 首次选型逐字一致
cargo build --release
```

两边的一致性靠断言维持，不靠人工比对：同一台机器、同一组任务，Swift 与 Rust 的首选、候选数、每道门槛的砍掉数量、能力分、估算速度都必须相同。改算法时改一边，另一边的测试会红。

## 现在是什么状态

macOS 已在 Apple M5 Max / 128 GB / macOS 27.0.1 上实跑验证，包含带宽实测、GGUF 导入、Ollama 注册、真实生成测速、以及智能体的工具调用（qwen2.5:14b 的 function calling 端到端跑通）。

跨平台桌面壳（`shells/tauri` + `ui/`）已可编译：本机 `cargo tauri build` 产出 11MB 的 macOS 应用；Windows 与 Linux 的 `.exe` / `.deb` / `.AppImage` 由 CI 在对应 runner 上编译（`.github/workflows/release.yml`），产物上传为 artifact。**但 Windows/Linux 尚未在真实硬件上打开运行过**，探测层（DXGI/NVML、sysfs/NVML）与打包结果需要真机点开验证。

无 GUI 平台的浏览器兜底壳（`shells/browser` + `rust/crates/server`）已在本机端到端跑通：`mindmodel-serve` 起本地 HTTP 服务，暴露 scan/engines/models/advise/task 五个 JSON 端点 + 静态文件，浏览器打开即用。这是国产平台（鲲鹏/飞腾/龙芯/海光）最可行的入口。

Rust core 的跨平台探测按 `cfg(target_os)` 分文件，国产平台（鲲鹏、飞腾、龙芯、海光）只做到代码能编译，没有任何实测数据。界面上区分「未验证 / 可运行 / 已实测」三档。

内置候选两边一致：Swift 版与 Rust core 均为 79 条。`data/models.toml`（79 条）已作为单一数据源生成，Swift 的 `Catalog.swift` 是权威源，改清单后跑 `python3 tools/gen_models_toml.py` 重新生成。

## 目录

```
MindModel/
├── Sources/
│   ├── Probe.swift      硬件探测：sysctl + Metal 工作集 + 带宽实测
│   ├── Catalog.swift    模型清单、能力画像、已装模型盘点与磁盘体检
│   ├── GGUF.swift       GGUF 头部解析：量化、参数量、KV、分片、mmproj
│   ├── Advisor.swift    预算/需求/速度/能力分/任务合成
│   ├── Agent.swift      智能体工具层：读文件/列目录/搜索/写文件/跑命令
│   ├── Backends.swift   推理后端抽象：Ollama 原生与 OpenAI 兼容两套线协议
│   ├── DSHBridge.swift  DeepSeek Harness 桥：子进程 + JSON-RPC + 事件映射
│   ├── HFSearch.swift   在线模型搜索：HuggingFace + 魔搭 GGUF（零依赖 URLSession）
│   ├── MSDownload.swift 分段并发下载：断点续传、校验、批量队列
│   ├── ModelNameDecoder.swift  模型名里的术语解析：参数量/量化/精度/能力后缀
│   ├── ModelNameViews.swift    术语 chip、词典弹层、本机适配徽章与内存条
│   ├── OnlineFit.swift  在线模型的本机适配评估：体积/内存/速度/上下文
│   ├── LabInfo.swift    出品/署名/联系方式的单一数据源（照录官网）
│   ├── Report.swift     导出报告的时间戳与落款（纯格式化）
│   ├── AboutView.swift  关于 / 出品：单位、负责人、联系方式、未验证清单
│   ├── App.swift        状态、并发、Ollama 交互、agent 循环
│   └── Views.swift      十一个页面 + 各页弹层与详情
├── rust/
│   └── crates/{core,probe,backend,cli,server}
├── shells/
│   ├── tauri/           跨平台桌面壳（macOS 可编译，Win/Linux 靠 CI）
│   ├── ui/              共享前端（Vite + 原生 JS，两壳共用）
│   └── browser/         无 GUI 平台的浏览器兜底（mindmodel-serve 本地 HTTP）
├── data/models.toml     模型清单单一数据源（79 条）
├── tools/gen_models_toml.py  从 Catalog.swift 生成 models.toml
├── Tools/IconGen.swift  应用图标生成器（Core Graphics，无外部素材）
├── AppIcon.icns         成品图标（iconset 由 make-icon.sh 现场生成，不入库）
├── docs/                界面截图 + GitHub Pages 主页 + 后端与 dsh 集成说明
├── Integrations/dsh/    dsh 探针（probe.mjs）与覆盖层示例，独立于 App 可单独跑
├── DESIGN.md            跨平台设计与算法说明
├── build.sh             编译 + 打包 .app（含 binary plist / 签名 / 图标）
├── make-dmg.sh          hdiutil 打包可分发 DMG + 卷内核验
└── make-icon.sh         Core Graphics 生成 AppIcon.icns
```

## 已知限制

- **能力分是编辑先验，不是基准测试。** 七维分数按模型家族与参数量推导，用来在"这台机器都跑得动"的候选之间排序，不能拿去跨硬件比较，也不能当成 MMLU 之类的分数。
- **带宽实测受机器负载影响。** 每轮单独计时取峰值，跑之前会先做两轮预热；机器不空闲时最低值会明显偏低，所以界面上同时给出峰值、中位、最低三个数。
- **导入与下载是两条路。** 「导入 GGUF」只做本地文件注册（把已在磁盘上的 `.gguf` 挂进 Ollama），
  不走网络；真正的下载在「在线模型」页——魔搭/HuggingFace 检索、分片并行（默认 8 段）、
  断点续传、下载后按 `sha256` 复核，实测拉过 59.4 GB 的单文件。
- **原始权重（`.safetensors` / `.bin`）不转换。** 选中会明确提示「需先转成 GGUF」，
  应用不代跑转换——转换器版本、张量命名、量化档位都要人来定，装个一键按钮只会产出半成品。
- **删除模型只对 Ollama 托管的生效。** 手工放进目录的 GGUF 只提供"在 Finder 中显示"，不做删除——路径归属无法可靠判断。
- **对话历史落盘，但只在本机。** 会话存在 `~/Library/Application Support/MindModel/chat/`，
  没有云端同步、没有导出。图片以**文件**形式放在 `chat/<会话 id>/img/` 下，会话 JSON 只留引用——
  一条带图消息如果整段 base64 塞进 JSON，几张图就能把文件顶到十几 MB，每轮 save 都要整体重写。
  图片目录的孤儿（有目录、没会话文件）在界面上会提示并提供清理，不靠用户自己去 Finder 里翻。
- **模型能力判定全靠清单与名字，不看运行时。** 实测 Ollama 的 config blob 顶层只有
  `model_format` / `model_family` / `architecture` / `rootfs`，**没有 `capabilities` 字段**
  （`ollama show` 里那个 Capabilities 是运行时算的）。所以"哪些模型能对话"只能靠
  manifest 的投影器层 + 名字线索推断，`/api/tags` 返回的 capabilities 目前没有被用上。
  已知的坑：向量模型若名字不在 `bge-`/`nomic-`/`gte-` 这类提示里，仍可能被当成可对话模型。
- **智能体工具调用依赖模型的 function calling。** 不是所有本地模型都支持；写文件与执行命令默认要用户逐次确认，纯读操作不需要授权。

## 出品与联系

| | |
|---|---|
| 出品单位 | 合肥工业大学（Hefei University of Technology, HFUT） |
| 实验室 | 多模态情感计算与人因工程实验室（Multimodal Affective Computing and Human Factors Engineering Laboratory） |
| 带领者 | 孙晓 教授（[实验室官网](https://sxhfut.github.io/)原文：「由孙晓教授带领」） |
| 邮箱 | [sunx@hfut.edu.cn](mailto:sunx@hfut.edu.cn) |
| 通讯地址 | 安徽省合肥市屯溪路 193 号，合肥工业大学计算机与信息学院 |
| 在线入口 | [实验室主页](https://sxhfut.github.io/) · [加入与合作](https://sxhfut.github.io/contact/) · [教师主页](https://faculty.hfut.edu.cn/sunxiao/zh_CN/index.htm) · [项目主页](https://sxhfut.github.io/MindModel/) |

以上署名与联系方式照录实验室官网及其 `/contact/` 页；官网未提供电话、邮编、微信公众号，故不列。应用内「关于」页也放了同一套信息。注意「出品」用实验室官网写法，而版权行沿用本项目一直使用的团队署名，两处原文不同，按各自来源分列，未擅自统一。

## 许可

代码用 Apache-2.0，含专利授权条款，企业和高校采用时法务阻力最小。

不内置任何模型权重，只提供清单与元数据。各模型自带许可，不随本项目授权。

Copyright 2026 多模态情感计算与人因工程团队
