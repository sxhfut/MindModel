# 推理后端：MindModel 自立，还是基于 oMLX

> 结论先行，数据在后。所有数字均为本机实测，测量方法与口径写在每个数旁边。

## 一、结论

**这不是一个二选一的问题，因为 oMLX 覆盖不了 MindModel 的主要算力。**

MindModel 的能力由两条完全不同的技术栈组成：

| 能力 | 运行时 | 占算力 | oMLX 能否接管 |
|---|---|---|---|
| 生图 / 改图（MOSS-Image、Qwen-Image） | stable-diffusion.cpp（内置 `sd-cli`） | **约 95% 以上的实际耗时** | **不能** |
| 文本推理（对话、智能体、实测、选型顾问） | LLM 服务器 | 很小 | 能 |

oMLX 的官方定位是 `Production-ready LLM server for Apple Silicon`。核查其 app bundle：
只有 `mlx`（LLM/VLM）、`mlx_audio`（TTS/ASR）、`mlx_vlm`，**没有任何扩散模型管线**
（`grep -riE "diffusion|stable.diffusion|flux|sdxl"` 在 `Resources/` 下只命中
`librosa` 的 `spectral flux` 与 `mlx_audio` 的 TTS diffusion head，与文生图无关）。
Ollama 同样只做 LLM/VLM/embedding。

所以：

- **生图与改图必须自立**，这是 MindModel 的护城河，也是 95% 的等待时间所在。
  换成 oMLX 一点都不会更快——它根本不跑这条线。
- **文本那条线可以插拔**。已经把硬编码的 `127.0.0.1:11434` 抽成协议层，
  Ollama 原生与 OpenAI 兼容两种适配器并存。oMLX 接进来是多一个选项，不是换引擎。

**关于「会不会更快」，实测答案是分尺寸的，而且会反转**：

| 模型 | MLX vs llama.cpp |
|---|---|
| Qwen2.5-3B 稠密 | **快 12%（短生成）～18%（长生成）** |
| Qwen3-30B-A3B（MoE，激活 3B） | **慢 7%**（关缓存后慢 14%） |

也就是说：**对您实际在跑的那个 30B MoE，接 oMLX 不会更快，反而更慢。**

无论哪个方向，这点差异都落在占比最小的那部分上——文本一次 2 秒，生图一次
90–330 秒——所以**不会让 MindModel 变快**。真正决定生图速度的还是采样器、步数、
分辨率，那些已在 `docs/imagegen.md` 里量过（换采样器一项就是 +77%）。

一句话取舍：**oMLX 是文本侧的可选加分项，不是引擎替代品；在大 MoE 上连加分都算不上。**
默认后端仍推荐 Ollama，oMLX 留给「小模型 + 要最低首字延迟」的场景。

## 二、实测数据

### 2.1 同模型严格对照：MLX vs llama.cpp

同一份权重来源、同一台机器、同一提示词、同一温度、同一上限、同为**服务端计时**：

| 后端 | 运行时 | 权重 | 量化 | 提示词 | 生成 token | 解码 tok/s |
|---|---|---|---|---|---|---|
| oMLX 0.8.5 | MLX | Qwen2.5-3B-Instruct-4bit（1.7 GB） | 4bit group-64 | 解释情感计算 | 39 | **220.7** |
| Ollama | llama.cpp | Qwen2.5-3B-Instruct-Q4_K_M（1.9 GB） | Q4_K_M | 同上 | 38 | **196.5** |
| oMLX 0.8.5 | MLX | 同上 | 4bit | 从 1 数到 60 | 171 | **224.2** |
| Ollama | llama.cpp | 同上 | Q4_K_M | 同上 | 170 | **190.6** |

**短生成（~39 token）：MLX 快 12%；长生成（~170 token）：快 18%。**

为什么两个数不一样，以及该信哪个：每次请求有一段与生成长度无关的固定开销
（建连、模板渲染、首 token），短生成里这段被摊到很少的 token 上，把差距稀释了。
**真实对话一般几十到几百 token，所以 18% 是更接近实际的估计**；12% 是下限。

条件：温度 0、上限 128 / 300 token、预热 1 轮丢弃后取 3 轮中位数。
GGUF 侧由 `bartowski/Qwen2.5-3B-Instruct-GGUF` 的 Q4_K_M 经 `ollama create` 注册
（不是 registry 拉的），MLX 侧是 `mlx-community/Qwen2.5-3B-Instruct-4bit`。
两侧实际生成长度差 1 个 token，可比。

**这 12–18% 意味着什么，不意味着什么**：

- 意味着：对于**3B 这个量级的稠密模型**，同一台机器上 MLX 略胜。
- 不意味着：MindModel 会变快。这点收益落在占比最小的文本推理上——生图一次
  90–330 秒，文本一次 2 秒。而且它远小于「换个采样器 +77%」那种量级的收益。
- **更不意味着这个比例能推广到大模型**。实测 30B MoE 时方向直接反转，见 2.2。

### 2.2 大 MoE 上方向反转：MLX 反而更慢 7%

同一组对照搬到 Qwen3-30B-A3B（48 层 / 128 专家 / 每次激活 8 / hidden 2048 /
MoE-FF 768 / ctx 262144，两侧架构参数逐项核对一致）：

| 后端 | 权重 | 量化 | 解码 tok/s | 相对 |
|---|---|---|---|---|
| Ollama（llama.cpp） | mindchan-30b，18.6 GB | Q4_K_M | **156.7** | 基准 |
| oMLX（MLX，默认带缓存） | qwen3-30b-a3b，16.4 GB | 4bit group-64 | **145.4** | **−7%** |
| oMLX（MLX，`--no-cache`） | 同上 | 同上 | **134.3** | **−14%** |

条件同上：从 1 数到 60、温度 0、上限 300、预热 2 轮后取 3 轮中位、两侧服务端计时、
生成 170–171 token。

三点值得记：

1. **不是带宽问题**。MLX 权重 16.4 GB 比 GGUF 18.6 GB 更小，反而更慢。
   差异来自 MoE 那条路径的算子效率，不是「读得少就快」。
2. **缓存是在帮忙，不是在拖后腿**。关掉缓存后 MLX 从 145.4 掉到 134.3，
   差距从 7% 扩大到 14%。所以 −7% 已经是 oMLX 的正常水平，不是配置没调好。
3. **量化粒度确实有差别**：MLX 侧每一层的 `mlp.gate`（router）是 8bit，
   GGUF Q4_K_M 更低。router 张量很小，不足以解释 7%，但说明两组不是逐比特等价，
   结论只能说「这个量级上 MLX 不快」，不能说「MLX 的 MoE 内核较差」——后者需要更细的剖析。

**这条推翻了一个常见的默认假设**：「Apple Silicon 上 MLX 一定比 llama.cpp 快」。
在 Apple 自家硬件上，小稠密模型确实如此；大 MoE 上不成立。

### 2.3 现状基线（你日常在跑的那个模型）

| 后端 | 模型 | 权重 | 解码 tok/s | 口径 |
|---|---|---|---|---|
| Ollama（llama.cpp） | qwen4-35b-a3b Q8_0（55.5B MoE，激活约 3B） | 60.3 GB | **82.7** | 服务端计时 |
| Ollama（llama.cpp） | mindchan-4b Q4_K_M（4B 稠密） | 3.3 GB | **153.5** | 服务端计时 |

这两行不与 2.1 / 2.2 直接比：一个是被内存带宽卡住的 60 GB Q8_0，一个是 4B 稠密。
它们的价值是给出「今天真实用起来是什么速度」的参照。

值得注意的是：同族 30B-A3B（Q4_K_M，18.6 GB）反而跑到 156.7 tok/s，比
qwen4-35b 的 60.3 GB Q8_0 快近一倍——**量化位数对 MoE 的影响比参数量更大**。

### 2.4 一个必须记住的坑：按分片估 tok/s 会错 13 倍

第一次测 oMLX 时得到 **10.9 tok/s**，而服务端自报 `generation_tokens_per_second`
是 **148.77**。原因：oMLX 把整段正文合批成一个 SSE 分片发出，按「分片数 ≈ token 数」
去估完全失真（3 个分片承载了 80 多个 token）。

修法：请求时带 `stream_options: {"include_usage": true}`，读 usage 块里的
`generation_tokens_per_second` / `time_to_first_token` / `prompt_tokens_per_second`。
这样 OpenAI 兼容端点也能给出**服务端口径**的数，和 Ollama 的 `eval_duration` 同源可比。
上面 2.1 那张表能成立，全靠这一条。

服务端不认 `stream_options` 时（少见），自动去掉重试一次，退化为按分片估并把
口径标成「客户端墙钟」——精度降级，但不让请求失败。

### 2.5 一个必须处理的语义：思考型模型

`qwen4-35b` 与 mindchan 系列带 `capabilities: thinking`。实测 num_predict=128 时，
**128 个 token 全部落在 `thinking` 通道，`content` 始终是空串**。

如果只读 `content`，界面表现是「点了没反应」或「模型不回话」，而实际它在正常工作。
现在：

- `StreamAssembler` 单独收集 `thinking`（Ollama 的 `message.thinking`、
  OpenAI 的 `delta.reasoning_content`），不混进正文；
- 对话页在有思考无正文时显示「正在思考」区块，而不是空白；
- 全部思考完仍无正文时，明确提示「只产生了思考内容，没有正文」，
  而不是「没有收到回复」——后者会让人去查网络，方向完全错。

## 三、架构

```
                       ┌──────────────────────────────┐
   对话 / 智能体 / 实测 ─┤  LLMBackend（Sources/Backends.swift） │
                       └──────────────┬───────────────┘
                                      │ 按 kind 分派
                    ┌─────────────────┴─────────────────┐
                    │                                   │
        ┌───────────▼───────────┐         ┌─────────────▼────────────┐
        │   Ollama 原生          │         │   OpenAI 兼容              │
        │   /api/chat            │         │   /v1/chat/completions    │
        │   /api/generate        │         │   /v1/models              │
        │   /api/tags            │         │   （oMLX/vLLM/LM Studio）  │
        └───────────────────────┘         └──────────────────────────┘
```

关键设计决定：**请求体构造与流式解析都是纯函数**（`ollamaBody` / `openAIBody` /
`openAIMessages` / `StreamAssembler.feed` / `parseReply`），不碰网络。这样可以在
没有运行任何服务器的机器上做完整回归测试——`make-test.sh` 里 84 项后端测试全部
是纯函数断言。

### 3.1 三处不能「只改 URL」的协议差异

1. **多模态图片**
   - Ollama：消息上挂 `images: [base64]`（裸 base64，无 `data:` 前缀）
   - OpenAI：`content` 变成数组，图片是 `{type:"image_url", image_url:{url:"data:image/png;base64,..."}}`

2. **工具调用配对**
   - Ollama：`role:"tool"` 用 `name` 与 assistant 的 `tool_calls` 配对
   - OpenAI：必须用 `tool_call_id` 一一对应，缺了第二轮直接 400

   翻译在 `LLMBackend.openAIMessages(fromOllama:)`，id 是本地合成的
   （`call_0`、`call_1`…），只用于配对，不参与推理。

3. **思考通道**：见 2.3。

另外 `/v1` 这一层做了归一化：少写拼成 `/chat/completions`（404）、多写拼成
`/v1/v1/chat/completions`（404），两种都自动吸收。

### 3.2 裸补全为什么要单独留一条路

注册后试跑、实测、长上下文测试原本都用 `/api/generate`。OpenAI 兼容端点没有对应
端点，退化成「一条 user 消息的 chat」。但**不能反过来**：对没有对话模板的基础模型
（base / completion 模型）走 `/api/chat` 会得到空回复，会被误判成「这个模型不能用」。
所以 `complete()` 在 Ollama 侧坚持走 `/api/generate`。

## 四、怎么用 oMLX

### 4.1 启动

```bash
# 端口别用 8000：本机实测 8000 上常坐着别的 python 服务
/Applications/oMLX.app/Contents/MacOS/omlx-cli serve \
  --model-dir ~/.omlx/models --host 127.0.0.1 --port 8099 --headless
```

oMLX 从 `--model-dir` 的**子目录**发现模型：每个子目录里放 `config.json` +
`*.safetensors`。HuggingFace 的 `~/.cache/huggingface/hub` 布局它不认，要单独放一份。

```bash
mkdir -p ~/.omlx/models/qwen2.5-3b
R=https://huggingface.co/mlx-community/Qwen2.5-3B-Instruct-4bit/resolve/main
for f in config.json tokenizer.json tokenizer_config.json special_tokens_map.json \
         added_tokens.json vocab.json merges.txt generation_config.json; do
  curl -sL -o ~/.omlx/models/qwen2.5-3b/$f $R/$f
done
curl -L -C - -o ~/.omlx/models/qwen2.5-3b/model.safetensors $R/model.safetensors
```

注意：`hf download` 在本机实测会卡在 62 KB 不动（进程活着但不写盘），
`curl -C -` 断点续传反而稳定。上面那 8 个小文件 30 秒内下完，主权重 1.7 GB 约 8 分钟。

### 4.2 接进 MindModel

实测页顶部「推理后端」卡片 → 「新增 OpenAI 兼容」→ 自动从
`~/.omlx/settings.json` 读端口与 api key（读不到就用 8080 让你手填）→ 「拉取模型清单」。

api key 校验：`settings.json` 里 `auth.skip_api_key_verification` 为 `"False"`（**字符串**）
时是开启校验，请求要带 `Authorization: Bearer sk-omlx-...`。代码里 `truthy()`
三种写法都认（`true` / `"true"` / `"True"`）。

### 4.3 oMLX 的运行时行为

- **按需加载 + LRU**：首次请求有加载延迟（预热 1.51 s，之后 0.02 s）。
- **内存守卫**：`tier=balanced`，ceiling 91.7 GB。日志会提示 Metal 上限
  （107.5 GB）低于 oMLX 静态上限（120 GB），要放开得
  `sudo sysctl iogpu.wired_limit_mb=122880`。默认不动是安全的。
- **多模型共存**：`/v1/models` 会把 `mlx_audio`（TTS）与 `llm` 一起列出来，
  选模型时注意 `model_type`。

## 五、已知限制

1. **2.2 的 −7% 不是内核级剖析的结论**。它只说明「这个量级上 MLX 不快」，
   不能说明「MLX 的 MoE 内核较差」。要归因得逐个算子测（router / gather / scatter /
   combine），本轮没做。另外两侧量化不是逐比特等价（MLX 的 router gate 是 8bit），
   找不到一份完全等价的配对。
2. **oMLX 没有扩散模型**，永远无法接管生图。这不是版本问题，是定位问题。
3. **`/v1` 之外的 Ollama 私有能力没有等价物**：`keep_alive`（用完卸载）、
   `/api/embed` 的模型维度推断、`/api/show` 的 `capabilities`。跨到 OpenAI 端点时
   这些能力静默降级，代码里已标注。
4. **智能体工具环在 OpenAI 端点上未做端到端实测**（翻译层有单测覆盖，
   但没有跑过一轮完整的多步工具调用）。Ollama 侧是实测过的。
5. **oMLX 的 `/v1/models` 会把 TTS / VAD / embedding 一起列出来**（本机实测 3 个模型里
   2 个不能对话）。已按 `model_type` 与名字双重过滤，但这依赖各服务端的字段规范度，
   换个实现可能要补规则。
6. **ollama registry 极慢，HF 直连快约 4 倍**。实测 `ollama pull qwen2.5:3b`
   40 分钟只下 605 MB；同模型 GGUF 从 HF 用 `curl -C -` 4 分 26 秒下完 1.79 GB。
   以后备模型优先走 HF + `ollama create`。
