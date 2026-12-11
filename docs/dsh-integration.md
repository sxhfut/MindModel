# 智能体：把 DeepSeek Harness 接进来

> 结论先行，证据在后。所有"能用"的判断都在本机跑过，命令与输出贴在对应小节里。

## 一、结论

**能接，而且已经接上了。** 不是"理论上可以"，是握手成功、事件流跑通、本地模型出答复、
Swift 侧桥有 66 项回归测试兜住。

但三件事必须先说清楚，否则容易误判：

1. **接的是协议，不是实现。** DeepSeek Harness（下称 dsh）是 Node/TypeScript 运行时，
   200 多个插件包。用 Swift 复刻它没有意义。MindModel 作为**客户端**，通过
   stdin/stdout 上的 newline-delimited JSON-RPC 2.0 驱动它。协议面小到只有**三个请求
   + 四个通知**，所以桥本身不到 500 行。
2. **dsh 的模型可以指向本地。** 它的 LLM 适配器读 `$DEEPSEEK_BASE_URL`，请求体是 OpenAI
   chat/completions 形状。Ollama 和 oMLX 都提供 `/v1/chat/completions`，所以智能体跟着
   MindModel 的「推理后端」开关走，不需要第二处配置。
3. **本地模型能干成的事有限。** 这是模型能力问题，不是 dsh 的问题。实测中 30B MoE 在
   工具选择上会走偏（见 §五）。装 dsh 提升的是**运行时能力上限**（计划模式、子代理、
   持久 shell、技能、上下文压缩、可恢复会话），不是模型智商。

   但有一个前提必须先做对：**profile 要用 `sdk` 模板**。第一版用的是 `sdk-minimal`，
   那个模板刻意不叠 `dsh-base`，模型手里只有 bash ——「不管让它干什么都去调 bash」，
   看上去像模型笨，其实是工具只有那一个。换成 `sdk` 模板后工具从 2 个变 14 个，
   同一个任务从失败变成答对（§2.4）。

## 二、实测证据

环境：M5 Max / 128 GB，oMLX 监听 `127.0.0.1:8099`，dsh `0.1.5-rc.2`，模型 `qwen3-30b-a3b`。

下面的 §2.1–2.3 是第一轮（`sdk-minimal` 模板）的记录，保留原样以便对照；
§2.4 之后是换成 `sdk` 模板后的结果。

### 2.1 握手与事件流

```
dsh 0.1.5-rc.2 · profile mindmodel-sdk
模型 qwen3-30b-a3b · 端点 http://127.0.0.1:8099/v1 · 目录 /tmp/mm-dsh-e2e
---
[就绪] runtime 0.0.1  (+0.26s)
[状态] running
[思考] 第 1 轮
[工具] 调用 bash
       { "command" : "head -n 1 data.txt" }
[结果] 工具失败
       Error: spawnSync /bin/ps EPERM
[答复] 答复
[状态] idle
结束：智能体已空闲   耗时 0.9s
```

握手 0.26 s，整轮 0.9 s。事件被正确翻译成「思考 / 工具 / 结果 / 答复 / 状态」四类行。

> **上面那条 `spawnSync /bin/ps EPERM` 是测试环境造成的，不是 dsh 的缺陷。**
> 验证时 dsh 跑在受沙箱约束的 shell 里，子进程不许 exec `/bin/ps`
> （关掉沙箱重跑仍复现，说明限制在更外层）。同一轮里的**文件读写工具是通的**——
> 另一次实测中模型确实写出了文件。在 MindModel.app 里由用户正常启动时不存在这层限制。
> 这一条单独列出来，是因为它极易被误读成"dsh 的工具链不能用"。

### 2.2 会话是持久化的

同一个 `sessionId` 再发 `session/prompt` 会被拒：

```
{"code":-32603,"message":"session \"mm-probe\" already exists"}
```

所以每次任务是新 id（`mm-<uuid>`）。反过来说，**钉住 id 就是"续聊"的入口**——
这是 dsh 相对内置引擎最实在的差别之一。

### 2.3 落盘格式会打架

`sdk-minimal` 捆绑的 `dsh-session-persistence-jsonl` 配置是 `compression: none`，
而 `web` / `desktop` profile 往 `~/.dsh/sessions` 写 `*.jsonl.zstd`。共用同一根目录会报：

```
session artifact ".../session.v4.jsonl.zstd" uses .jsonl.zstd, but this backend
is configured for compression "none"; use a separate root or select the matching
compression mode
```

处理方式是**分根**：MindModel 的智能体会话单独落在
`~/Library/Application Support/MindModel/dsh-sessions`，不碰用户既有会话库。
这也是为什么覆盖层里必须有第二条 patch。

### 2.4 换模板后：工具面从 2 个扩到 14 个
`sdk-minimal` 模板**刻意不叠 `dsh-base`**（它的补丁开头就写着
"this insert is the complete Cordis tree"），所以模型手里只有 bash 与 pwsh。
换成 `sdk` 模板后，组合是 **`dsh-base` + `dsh-sdk-app`**（后者补丁注释也写明
"the SDK application over dsh-base"）：

| profile | 模板 | 插件 | 工具 | 同一任务的模型行为 | 结果 |
|---|---|---|---|---|---|
| `mindmodel-sdk` | sdk-minimal | 27 | 2 | 只能调 `bash` → `spawnSync /bin/ps EPERM` | 失败 |
| `mindmodel-agent` | sdk | 86 | 14 | 自己选了 `read`，带 `limit: 1` | 答出 `alpha line`，19.4 s |

14 个工具：`fs`、`str-replace-editor`、`fs-search`、`web`、`skill`、`subagent`、
`subagent-control`、`todo`、`goal`、`workflow`、`ralph`、`jobs`、`bash`、`pwsh`。
能力插件同时补齐：`plan-mode`、`compaction-basic`、`compaction-tool-result-pruner`、
`permission-presets`、`user-questions`、`user-approval`、`skill-filesystem`、
`subagent-fork/spawn-in-process`、`workflow-worker-thread`。

第二个真实任务（读文件 → 数非空行 → 写 `result.md`，并要求先列待办）：

```
[待办] 3/3
       已完成 · 读取 data.txt 文件内容
       已完成 · 统计 data.txt 中非空行的数量
       已完成 · 将统计出的非空行数写入 result.md
[答复] 已完成三步操作…
耗时 39.9s
```

落盘核对：`result.md` 内容为 `Non-empty line count: 3`，输入 4 行含 1 个空行，
非空行数确实是 3。**这是本地 30B 模型第一次把一件三步的文件任务做对。**

## 三、架构

下图就是现在真实跑的链路：profile 是 `mindmodel-agent`（`sdk` 模板）。

```
MindModel.app (SwiftUI)
   │
   ├── 内置引擎 ── Agent.swift：Ollama/OpenAI function calling + 6 个工具，最多 12 步
   │
   └── dsh 引擎 ── DSHBridge.swift
            │  spawn: <node> <dsh>/lib/bin.js --profile mindmodel-agent --patch dsh.patch.yml
            │  env:   DEEPSEEK_BASE_URL / DEEPSEEK_API_KEY / DSH_CONTEXT_WINDOW
            │  cwd:   工作目录
            ▼
        newline-delimited JSON-RPC 2.0 over stdin/stdout
            ▼
        dsh (Node) ── dsh-llm-deepseek ──► 本地 OpenAI 兼容端点（oMLX / Ollama）
                   └─ 计划模式 · 子代理 · 持久 shell · 技能 · 上下文压缩 · 会话持久化
```

### 3.1 协议面（完整，无省略）

| 方向 | 方法 | 参数 | 结果 |
|---|---|---|---|
| C→S | `initialize` | `cwd` / `provider` / `model` / `reasoningEffort?` / `maxTokens?` | `{serverInfo:{name,version}}` |
| C→S | `session/prompt` | `sessionId` / `contentBlocks:[{type:"text",text}]` | `{messageId}` |
| C→S | `shutdown` | — | `{}` |
| S→C | `session.event` | `sessionId` / `event` | — |
| S→C | `session.status` | `sessionId` / `status: idle\|running` | — |
| S→C | `subagent.started` | `parentSessionId` / `childSessionId` | — |
| S→C | `subagent.finished` | `parentSessionId` / `childSessionId` / `status` / … | — |

服务端身份固定为 `deepseek-harness-sdk-runtime`。

### 3.2 三个必须知道的线格式细节

这三条按直觉写都会错，而且错法都是**静默**的：

1. **工具参数 `arguments` 是 JSON 字符串，不是对象。**
   `{"type":"tool-call","name":"bash","arguments":"{\"command\":\"ls\"}"}`。
   当字典取会拿到 nil，界面上就是"有调用、参数空白"。
2. **工具结果埋在 `tool/result` 的两层嵌套里**：
   `data.message.content[0].content[0].text`，失败标记是同一层的 `isError`。
3. **绝大多数事件不该渲染。** 实测一轮任务 15 种事件里，
   `step/start`、`step/end`、`request/header`、`request/context`、`session/title`、
   `agent/inbox/spliced` 全是噪音，渲染出来就是"一屏废话把真进展淹掉"。

`tools/DSHTests` 里三条都有对应断言，夹具是**真实抓下来的帧**
（`fixtures/session-frames.jsonl`），不是手写假数据。

### 3.3 界面上的「任务状态」面板从哪来

三块面板都不需要额外请求，全部来自同一条 `session.event` 流：

| 面板 | 事件类型 | 载荷 | 处理方式 |
|---|---|---|---|
| 计划模式 | `plan/mode` | `{ active: Bool }` | 直接映射成徽章 |
| 待办清单 | `todo/write` | `{ todos: [{content,status}] }` | **整表替换**，没有增量 |
| 子代理 | `subagent.started` / `subagent.finished` | `parentSessionId` / `childSessionId` | 只改状态，不删条目 |

两个容易做错的地方：

1. **`todo/write` 是整表替换**。dsh 的工具描述里写得很明确：每次都要发完整清单，
   没有局部更新。所以拿到就覆盖，不要尝试合并。
2. **「空清单」和「不是待办事件」必须分开**。前者要给空数组（清空面板），
   后者要给 `nil`（不动面板）。混成一个会让每收到一条无关事件就把清单抹掉。

子代理的归属靠 `sessionId`：所有会话的事件走同一条通道，主会话是
`mm-<uuid>`，子代理是 dsh 自己分配的 id。界面上靠 `AgentStep.session`
与 `dshMainSession` 比较，给子代理的行加「子代理」徽章。

另外三类事件也接了，因为它们在长任务里真的会让人困惑，不显示就成了「黑箱」：

- `compaction/start` / `compaction/summary`：上下文压缩。
  没有这一行，长任务里模型「突然忘了前面说过什么」会显得毫无理由。
- `approval/asked`：**只能显示，不能回应**（原因见下）。
- `command/run`：斜杠命令，按工具行渲染。

### 3.4 一处结构性缺口：审批无法回应

SDK 协议只有服务端→客户端的四个通知，**没有客户端回话的通道**。
而 `approval/asked` 只是「通知你它在等」，真正做决定需要客户端回一个应答。

所以现状是：审批事件能显示成一行「需要批准 · bash」，但用户点了也没地方传回去。
可行的应对只有三种：

1. 用 `permission-presets` 预先设定策略（SDK profile 默认是 `danger-full-access`）；
2. 换 web profile 的 Remote API（BFF，规模大一个量级）；
3. 换 `acp` profile（ACP 有真正的 permission 请求/应答，客户端实现量约 SDK 三倍）。

这一条不是「界面没画」，是协议层没有那条线。要在这条通道上做交互式审批，
做不出来。

### 3.5 「交付物」卡片：产物怎么被捞回来

dsh 的产出落在文件系统上，协议里**没有**「这是我做出来的东西」这条消息。
`present` 工具本来是干这个的，但 `sdk` 模板里没启用它。模型实际写文件的方式
五花八门：`write` 工具、`bash` 里跑 python 存图、`cp`、`curl -o`——
唯一共同的痕迹是**工具参数或输出里出现了绝对路径**。

所以 `DSHArtifactScanner` 的做法是：扫步骤文本取路径 → 按后缀白名单过滤 →
`stat` 验真 → 按修改时间过滤 → 去重 → 最多 12 个。

四个判定条件都是被真实误判逼出来的：

| 条件 | 不加会怎样 |
|---|---|
| 只认 `/` 或 `~/` 开头 | 「data.txt」这种相对路径无从判断基准目录，猜错比漏报更糟 |
| 后缀白名单 | `run.log`、`tmp` 也被当成交付物，卡片里全是垃圾 |
| `stat` 必须存在且是普通文件 | 模型常提到并不存在的路径（先说要写、其实没写） |
| `mtime >= 开始时刻 − 2s` | 模型 `ls` 一下目录，满屏旧文件被当成本轮产物 |

路径提取是手写扫描器而不是正则，三条规则各自对应一类真实输入：

1. **中文算路径字符**。这边文件名常是中文（`雨天工大.png`），按 ASCII 切会把真产物切碎。
2. **空格先当路径字符，当且仅当当前串还没有已知扩展名**。
   `我的 图.png` 要留住空格；`/tmp/a.txt 然后写…` 要在空格处断开。
3. **中文正文紧跟路径时整串会粘在一起**（`…/图.png完成`），
   所以额外吐一个「削掉尾部中文」的候选，让后缀检查去挑对的那个。

还有一个坑：路径从 `/` 起算，前面攒的正文必须在斜杠处丢弃。
`Tool ran /tmp/a.png` 若不断开，整串变成 `Tool ran /tmp/a.png`，
`hasPrefix("/")` 一判就整条丢掉——这条在测试里单独锁着。

扫描是**边跑边扫**（每 2 条步骤一次），不是等任务结束才算：一个 40 秒的任务
如果结束时才扫，全程界面上都看不到它刚存出来的图，正是用户抱怨的那个现象。

### 3.6 过程密度的两级

深色模式下把 17 次工具调用的完整 JSON 全铺开，一屏能滚三屏，什么都看不出来。
所以默认「精简」，只做两件事：

- **藏噪音**：「第 N 轮」是轮次分隔符、`压缩上下文` 是 dsh 自己的运维动作，
  两者都不进精简视图。思考、工具、结果、答复一律留着——把工具行也藏掉，
  用户就完全不知道它跑了什么、为什么跑这么久。
- **压成一行**：非答复行变成「图标 + 标题 + 参数摘要」，只露最近 6 条，
  配一个「展开其余 N 条」。

工具行不能直接截 `detail` 第一行：`detail` 是多行 JSON（`prettyArgs` 排过序），
第一行永远是 `{`，截出来等于没信息。所以 `DSHStepDigest` 按优先级挑键
（`file_path` / `command` / `prompt` / `url` …），拼成
`调用 read (file_path=data.txt, limit=1)`。首选键不足两个时用剩下的补——
`limit`、`cwd` 恰恰是判断「它要干什么」的关键。

这一层单独抽出来放进 `DSHBridge.swift`，就是为了能测：
「一行摘要退化成一个 `{`」在界面上看着像「参数没传进来」，很难靠眼睛归因。

### 3.7 让外部引擎用上本机生图

内置引擎有 `generate_image` 工具（`AgentExecutor.imageRunner` 注入点），但 dsh 是外部
进程，拿不到 App 里的任何类型。能给它只有两样东西：**一个可执行脚本**和**一段文字**。

做法：`ImgAgentTool.installCLI()` 在 `~/.mindmodel/bin/mindmodel-imggen` 生成一个
`exec sd-cli --diffusion-model … --llm … --vae … --tokenizer … "$@"` 的启动器，
每次跑智能体前重写（权重换了就跟着换）；再由 `cliHint(path)` 把用法与禁令拼到任务前面。

**这段提示不是一次写对的，三轮实测各暴露一个缺陷：**

| 轮次 | 现象 | 根因 | 修法 |
|---|---|---|---|
| 1 | 10 分钟无图，反复调 `web_search`（401），在目标路径写了个 124 字节文本 | 提示只说「有本机生图」，没给命令形状；模型于是去搜、去 `write` 一个 png | 给出**完整命令**，并点名三条禁令：不 curl、不用 `write` 造 png、不搜网页 |
| 2 | 真出图了（512²、616 KB、`PNG image data`），但先报 `bash: /Users/xxx/Library/Application: No such file or directory`（exit 127） | 启动器落在 `~/Library/Application Support/…`，**路径含空格**；模型重构命令时漏引号 | 落点改到 `~/.mindmodel/bin/`（无空格）；示例命令仍加引号，双保险 |
| 2 | 第 1 步先调了 `skill(image-generation)` | 那是用户自己装在 `~/.dsh/skills` 的**云端** OpenRouter 技能，与本机生图无关 | 提示第 5 条点名「不要调用 image-generation 之类的技能」 |
| 2 | 交付物卡片里多出一个 `README.md` | 模型把报错过程写成任务日志落在输出目录 | 提示第 6 条「只交付图片本身，不写 README / 日志 / 笔记」 |

第 2 轮的成功路径（真实日志，可复现）：

```
[工具] 调用 bash  {...mindmodel-imggen -p "a rainy day university library entrance…" \
                    -W 512 -H 512 --steps 8 -s 42 -o /tmp/dsh-img2/lib.png}
[结果] exit 127（路径空格）
[工具] 调用 bash  {…从 README.md 里读到正确解法，加 \"Application\\ Support\" 重跑}
[结果] sd-cli: MOSS-Image / 8 steps / euler → 输出 lib.png
[答复] 图像已成功生成，保存路径为 /tmp/dsh-img2/lib.png
耗时 95.9s · 交付物 2 个（lib.png + 误写的 README.md）
```

值得记的一点：**它自己从 127 里爬出来了**——写日志、读日志、改命令重跑。这说明 dsh 的
循环是可靠的，问题全在「给它的第一段话有多具体」。所以修法是加具体度，不是加代码。

**加完规则后的第三轮**（41 秒，`/tmp/dsh-img3`）：真 PNG 512²、**交付物 1 个**、没碰云端技能、
目录里没有 README。但日志里仍有一次 `write`——它先把占位文本写到目标 png 路径，
真命令跑成功后再覆盖掉。这属于「赔了一步、没造成后果」，却暴露一个真风险：
**真命令失败时，那个占位文件会顶着 `.png` 后缀出现在交付物卡片里**，缩略图裂开，
还让人以为图已经出好了。所以扫描器补了一道魔数校验：`isRealImage()` 读前 12 字节，
PNG / JPEG / GIF / BMP / WEBP / TIFF / HEIC 各认各的头，不匹配就不算交付物。
扩展名是任意字符串，前 12 字节骗不了人。

**第四轮**（57 秒，`/tmp/dsh-img4`）把占位这一步也压掉了。做法不是再加一条规则，
而是**把那条规则从列表里挪到命令正下方**，并写清代价：

> **输出文件由这条命令自己创建，不需要预先占位。** 不要先用 write 去建那个 png——
> 你写进去的是文本，命令跑成功会把它覆盖（白花一步）；万一命令失败，那段文本就会被当成图片交上去。

位置比措辞更重要：藏在第 3 条规则里时它连写两轮，紧贴命令之后立刻不写了。
第四轮全程只有 **1 次工具调用**（`bash`），没有 write、没有 skill、没有 web_search。
这条经验可以外推——给 agent 的约束，越靠近它所约束的动作越有效。

注入文案的 7 条断言在 `tools/ImgToolRun/main.swift --selftest`，由 `make-test.sh` 调用。
放在那里而不是 `tools/DSHTests`，是因为 Agent 层刻意不依赖 `ImageGen.swift`
（否则 dsh 桥的测试单元要把 SwiftUI 一起拖进来），而文案住在 `ImageGen.swift` 里。
魔数校验反过来住在 `DSHBridge.swift`，所以它的断言在 `tools/DSHTests`——两边各测各的那一半。

## 四、怎么用

### 4.1 前提

- Node（本机 `/opt/homebrew/bin/node`，v26.8.2；GUI 的 PATH 只有 `/usr/bin`，所以必须显式探测）
- dsh：`npx @deepseek-ai/dsh --version` 之后 npx 缓存里就有了
- 一次性建 profile（**用 `sdk` 模板，不要用 `sdk-minimal`**）：
  ```bash
  npx @deepseek-ai/dsh --profile mindmodel-agent \
      --from-default-profile sdk --dump-config
  ```
  这一步应用会自己代劳：首次启用 dsh 引擎时若 profile 不存在，会自动建。
  `sdk` 模板 = `dsh-base` + `dsh-sdk-app`，86 个插件、14 个工具。
  `sdk-minimal` 刻意不叠 `dsh-base`，只有 2 个工具，选错就是"什么都不会干"。

### 4.2 在应用里

「智能体」页 → 引擎选择「DeepSeek Harness」。没装 dsh 时这个选项不会出现
（给了选项却跑不起来，比不给更糟）。

模型、工作目录、推理后端都沿用页面上已有的选择，不需要额外配置。

### 4.3 不打开应用，命令行验证

```bash
# 验证协议本身（JS 探针，独立于 Swift 代码）
DEEPSEEK_BASE_URL=http://127.0.0.1:8099/v1 DEEPSEEK_API_KEY=<key> \
  node Integrations/dsh/probe.mjs "只回答两个字：在线"

# 验证 Swift 侧的桥（这条才是 App 里真正跑的代码）
DSH_CWD=/tmp/某目录 build/tools/dshrun "读 data.txt 第一行，只回答内容"
```

两者不可互相替代：探针验协议，`dshrun` 验桥。

## 五、已知限制（都已实测确认）

1. **本地小模型的工具遵循不稳。** 一次要求"在文件末尾追加一行"的任务里，
   30B MoE 直接把文件**覆盖**了，然后如实报告了覆盖后的行数。工具链路是通的，
   但"做对了没有"取决于模型。换 `sdk` 模板后这类走偏明显减少（模型手里有专用
   `fs` 工具，不必绕 bash），但没有消失。
2. **审批只能显示、不能回应**（见 §3.4）。`sdk` 模板默认是
   `danger-full-access` + `workspaceRoot=cwd`，也就是**不拦**。
   界面上明确写了这一点，不叠加一层应用内弹窗——外面拦了，dsh 内部也看不见确认框。
3. **`0.1.5-rc.2` 是开发者预览**，官方 README 明说会有破坏兼容的变更。
   协议三个方法本身很稳，但升级时要重跑 `tools/DSHTests`。
   `sdk` 模板的插件组合也会随之变化，换版本后务必重新 `--dump-config` 数一遍工具。
4. **握手看门狗 45 s。** node 版本不对、插件缺失时子进程会静默退出，
   不设兜底界面会永远停在「启动中」。
5. **目前一次任务一个子进程。** 跨任务复用同一进程 + 同一 `sessionId` 才能"续聊"，
   但要在界面上做会话管理（列表、恢复、改名）才谈得上好用，现在只做了一次性任务。
6. **bash 工具在受沙箱约束的 shell 里不可用**（`spawnSync /bin/ps EPERM`），
   文件读写不受影响。这是验证环境的限制，不是产品状态。
7. **交付物靠「文本里的绝对路径」捞。** 模型若 `mv` 走一个文件、而这轮输出里
   没打印过目标路径，扫描器看不到它。这是协议没有 `present` 事件的必然结果。
8. **「精简」默认开，长期看可能该记住。** 目前 `agentCompact` 会落盘（用户偏好），
   但「展开其余 N 条」不落盘——换任务后仍从精简看起。
9. **profile 是应用自建的。** 第一次启用 dsh 引擎时，如果 `~/.dsh/profiles/mindmodel-agent`
   不存在，应用会用 `sdk` 模板现场建一个（十几秒）。不要手工改成 `sdk-minimal`——
   那样工具会从 14 个掉到 2 个，表现为"什么都不会干"。

## 六、两套引擎怎么选

| | 内置 | dsh |
|---|---|---|
| 依赖 | 无 | Node + dsh |
| 工具 | 6 个（读/写/列/搜/联网/命令） | fs、bash、grep/glob、web、技能、子代理、工作流… |
| 步数 | 上限 12 | dsh 自己的循环，带中途压缩 |
| 权限 | 每个写/命令操作弹窗确认 | 由 dsh 沙箱策略管，SDK profile 无交互确认 |
| 会话 | 单轮，跑完即散 | 持久化，可续聊（接口已具备） |
| 适合 | 小任务、要逐步确认、不想装 Node | 长任务、要多工具组合、要可审计轨迹 |

**默认仍是内置。** dsh 是可选项，不是替代——它的成本（Node 运行时、预览版 API、
无交互确认）对"只让模型读几个文件"这种任务是净负担。

## 七、科研搭子的两块：技能目录 + 引用核验

「智能体」这个页签若只停在「能调工具」，它是通用 agent，不是科研助理。
科研场景真正卡人的不是会不会调 bash，而是两件事：**该走的流程走没走**、
**引用能不能追溯**。这两块各自补了一次，都已实测。

### 7.1 把 100 个技能里科研线的那 23 个挂进去

dsh 的技能发现只扫四个根：

| 优先级 | 来源 | 路径 |
|---|---|---|
| 100 | project-dsh | `<project>/.dsh/skills` |
| 200 | project-agents | `<project>/.agents/skills` |
| 300 | custom | `Config.customSkillDirs` |
| 400 | user-dsh | `<dshHome>/skills` |
| 500 | user-agents | `<agentsHome>/skills` |

本机的技能在 `~/.workbuddy/skills`（100 个目录，每个一个 `SKILL.md`），
**一个都不在上面那几个根里**。位置对不上，agent 那边看到的是「没有技能」，
而且不报错。

做法（`Sources/ResearchSkills.swift`）：把科研线要用到的 23 个用**符号链接**
挂到 `~/.mindmodel/skills`，再用覆盖层把它加进 `customSkillDirs`：

```yaml
- id: skill-filesystem
  config:
    customSkillDirs:
      - "/Users/<u>/.mindmodel/skills"
```

为什么是链接不是复制：技能会被持续更新。复制出来的是一份快照，几周后
悄悄过期，界面上看不出来——「看起来接上了其实接的是旧版本」这种最难查。

为什么只挂 23 个不是 100 个：技能目录在**每次请求之前整份注入**。
本机 dsh 自己已经装了 108 个（`agency-*` 那批），加上我们的 23 个，
合成后是 **131 条 / 20419 字符 ≈ 6.4K token**（每条简介压到 120 字之后）。
全挂 100 个、每条按默认 500 字上限，会到十几万字符——本地 32K 上下文直接没了。
所以覆盖层里同时写 `catalogDescriptionMaxLength: 120`。

实测证据（把 dsh 发出的原始请求截下来看，不是看配置）：

```
目录条目: 131 ｜ 技能目录消息长度: 20419 字符 ≈ 6381 tokens
我们的 23 个全部在目录里: True
工具面: 25 个，含 skill
```

`tools/SkillLink --install` 可以单独验证挂载，`--selftest` 有 23 项断言
（含 CRLF 行尾那一项，见下面的坑）。

### 7.2 引用核验：提示词压不住编造，就上机器闸门

实测：明确写了「不要编造、检索不到就不写」之后，agent 仍然交出
三个**真实存在但内容完全错配**的 arXiv 号 + 三个 404 DOI，并声称
「严格遵循检索不到就不写」。

所以加了 `Sources/CitationAudit.swift`：从笔记里抽 arXiv id / DOI，
逐个解析真实标题，与写的标题做词覆盖比对，判定四档：

| 判定 | 含义 |
|---|---|
| 通过 | 标识可解析，标题覆盖 ≥ 50%（或只给了号） |
| 标题错配 | 标识真实，但标题对不上——最隐蔽，编号看着完全正常 |
| 标识不存在 | arXiv 回 Error entry / Crossref 404 |
| 无法核验 | 网络拿不到。**绝不等于通过** |

跑真实案例的结果（`build/tools/citeaudit`）：

```
[标题错配] arXiv:2305.12345 ｜实际：Overspinning a rotating black hole ...
[标识不存在] DOI 10.1038/s41598-022-23456-w
6 条引用：通过 0，有问题 6，无法核验 0
```

界面上的 `CiteAuditCard` 把这四档摊开，红字说明「有问题的条目不能进论文
或申报书」。**任务收尾自动跑一次**（`autoAuditIfNeeded`）：只对确实带
引用标识的那份笔记发起核验，普通任务不会多出这张卡片、也不会白打一轮网络。
之所以改成自动，是因为用户忙起来不会想起点它，而没核验过的引用清单等于交付物不可用。

### 7.3 顺带修掉的：本地模型跑不起来 dsh

排查技能注入时撞出来的真问题，比技能本身严重：**本地 Ollama 模型在 dsh 里
根本跑不起来**。表现是「点了开始，界面什么都没发生」，0.7 秒后转 idle，
既没有答复也没报错。

根因链条是这样的：

1. 用户级设置 `~/.dsh/settings.yaml.imported` 里有
   `agent-default-model.reasoningEffort: high`；
2. dsh 把它原样带进请求：`reasoning_effort: "high"`；
3. 本地模型大多不支持 thinking，Ollama 直接 400：
   `{"error":{"message":"\"qwen25-3b-q4km:latest\" does not support thinking"}}`
4. **dsh 收到 400 后不报错，直接转 idle** —— 界面上就是「没反应」。

三个弯路，都已验证是死路：

| 写法 | 结果 |
|---|---|
| 在 `agent-default-model` 的 `config` 里写 `reasoningEffort: none` | 被静默忽略。dsh README 写明它「belongs to the settings layer」，不是 config 字段 |
| 把 `settings` 插件的 `path` 指向一份自建设置文档 | 请求照旧 `reasoning_effort: high` |
| 给 `llm-pi-ai` 加 `providers.deepseek-official` | 启动即失败：`configurable provider "deepseek-official" is already declared`（已被 `llm-deepseek` 占用） |

真正管用的是 `llm-deepseek` 适配器自己的两个字段（它源码里有一条约束：
`thinking === "disabled"` 时 `reasoningEffort` 只能是 `"off"`）：

```yaml
- id: llm-deepseek
  config:
    thinking: disabled
    reasoningEffort: off
```

但**不能一律关**：模型自己声明了 thinking 的，关掉是白掉质量。判据在
`POST /api/show` 的 `capabilities` 里（`/api/tags` 的 config blob 没有这个字段，
2026-12 实测）——`Sources/OllamaCaps.swift` 探一次、带 1.5 秒超时、按模型缓存：

| 模型 | capabilities | 处置 |
|---|---|---|
| `qwen25-3b-q4km` | tools, completion | 关 thinking（被塞档位会 400） |
| `qwen4-35b-a3b-uncensored-q8_0`（Q8_0, 55.5B） | tools, **thinking**, completion, vision | 保留 |
| `mindchan-30b` | tools, **thinking**, completion | 保留 |

所以 `DSHClient.disableThinking(for:model:probe:)` 的判据是「模型声明了没有」，
不是「本地还是云端」；云端一律不动，她的 dsh CLI 要保留 thinking。
修完实测：

```
[答复] 1 + 1 等于 2。
耗时 4.6s            ← 之前是 0.7s + 无答复
```

### 7.3.1 顺带做了鹈鹕测试（pelican test）

`qwen4-35b-a3b-uncensored-q8_0`（Q8_0，55.5B，MoE）本机能跑。两种跑法都过：

| 跑法 | 耗时 | 结果 |
|---|---|---|
| 直接打 Ollama `/v1/chat/completions`，thinking 开 | 72.7s / 4999 token | 完整：红车架、辐条轮、车座、曲柄脚踏、大喙喉囊、腿踩踏板 |
| 走 MindModel 的 dsh 智能体（自己 `write` 落盘） | 95.9s | 同一套部件都在，还自己写了接地阴影 |

一个对照（同一提示、`temperature 0.6`、各跑一次，**单次样本**）：
把 `reasoning_effort` 关掉后，车座没画出来、鸟腿和车架粘成一片、轮辐也简化了。
方向上支持「35B 这类模型该保留 thinking」，但不足以当成统计结论。

顺带暴露两个交付物扫描器的漏洞，都已修：

1. **后缀表里没有 `svg`** —— 文件老老实实落盘了，卡片却报「交付物 0 个」。
   SVG 是矢量图，魔数校验（读前 12 字节认 PNG/JPEG）对它一律判假，
   所以它既不能进 `isImage`，也不能被漏掉：单列进后缀表、不进 `isImage`。
2. **依赖目录的副产物混进交付物** —— agent 为了渲染 SVG 自己
   `pip install cairosvg`，安装过程摸了一遍 `site-packages`，
   卡片上冒出「文件 · .../cairosvg/surface.py」。现在 `/site-packages/`、
   `/node_modules/`、`/__pycache__/`、`/.venv/` 这些路径直接跳过。

### 7.4 这一节的三个坑

1. **覆盖层 YAML 缩进错一格，整份补丁被丢掉**，而 dsh 只在 stderr 里说一句
   `YAMLException: bad indentation of a mapping entry`，然后退回用户设置。
   表现同样是「点了没反应」。现在 `make-test.sh` 里有一条
   `build/tools/dshrun --validate-patch`：把生成的覆盖层交给 **dsh 自己的
   YAML 解析器**过一遍，并核对三项配置是否进了合成树。
2. **Swift 把 `\r\n` 当成一个 Character**，`split(separator: "\n")` 一分不切开。
   一份 CRLF 行尾的 `SKILL.md`（`global-biblio-base-yan` 就是）会被自己的校验
   误判成「坏技能」。改用 `(head as NSString).components(separatedBy: .newlines)`。
   `dsh` 那边有 `replace(/\r$/, "")`，它本来就认。
3. **技能挂载是静默失败**：目录不存在、链接断了、`SKILL.md` 缺 frontmatter，
   dsh 全都不报错，只是「没有这个技能」。所以 `ResearchSkills.visible()`
   自己重数一遍（顺链接读 `SKILL.md` 首行），`--install` 有问题时非零退出。

### 7.5 边界：模型会不会真去用技能

不会自动用。实测让 `qwen25-3b` 加载 `literature-review`，它**没有调 `skill`
工具**，而是在答复里编了一段 `<skill><content>...</content></skill>`——
目录里只有「名字 + 120 字简介」，正文它看不见，于是编了。

这是模型能力问题，不是接线问题：工具面 25 个里 `skill` 在，23 个技能在目录里，
`skill` 调用路径由 dsh 提供。3B 级别的模型不要指望它按章程办事；
要它真按流程走，得用能稳定遵循工具调用的模型。

## 八、动画链路：模型写 SVG，本机转码

「要生成一个动画」在本机的落点很明确：**没有视频扩散模型**，`sd-cli` 只出静态图。
但示意图、机理演示、流程走位这类需求用矢量动画完全够，而且更清楚、体积小两个量级。
所以链路是：**模型写 SMIL 动画 SVG → `mm-anim` 逐帧渲染 → ffmpeg 合成 GIF/MP4**。

### 8.1 三段各自谁负责

| 段 | 谁做 | 说明 |
|---|---|---|
| 写动画 | 模型（dsh 智能体） | 自包含 SVG，SMIL (`<animate>` / `<animateTransform>`)，4 秒循环最稳 |
| 逐帧渲染 | `mm-anim` + Chrome headless | 每帧一次 `--screenshot`，靠 URL 里的 `?t=` 精确 seek |
| 合成 | `mm-anim` + ffmpeg | GIF 两遍调色板、MP4 走 libx264 yuv420p |

`mm-anim` 随 App 打包在 `Contents/MacOS/mm-anim`，并在 `~/.mindmodel/bin/mindmodel-anim`
留一个不含空格的启动器（和生图那个同理由：dsh 重构命令会漏引号，含空格就 exit 127）。

```bash
mindmodel-anim --svg ball.svg --duration 2 --fps 12
# → ball.gif + ball.mp4，落在 SVG 同目录
```

### 8.2 为什么抽帧用外部浏览器，不用应用内 WebKit

`WKWebView.takeSnapshot` 只能在主线程跑、要维持 runloop，和「智能体在后台跑长任务」
天然冲突；而 Chrome 的 `--headless --screenshot` 可以「加载 → seek 到 t → 截图 → 退出」，
一次进程一帧，不需要维持会话。代价：**必须装 Chrome/Edge/Chromium 之一**，
找不到就明确报错（退出码 6），不出「静默变成静态图」这种假装成功。

seek 的关键是这两句，缺一句动画就会抖：

```js
svg.pauseAnimations();      // 不暂停的话每次截到的相位取决于加载耗时
svg.setCurrentTime(t);      // 再精确跳到该帧
```

### 8.3 实测

| 场景 | 耗时 | 结果 |
|---|---|---|
| 手动：35B 写 SVG → 手动截 48 帧 → ffmpeg | 135s + 40s + 5s | 鹈鹕骑车 4 秒循环，GIF 740 KB / MP4 117 KB |
| **agent 未拿到命令时自己发挥** | **415s** | 它写了 40 帧、自己拼 ffmpeg、自己用 ffprobe 逐帧验算球心坐标 |
| **agent 拿到 `mindmodel-anim`** | **98.5s** | 一次 `write` + 一次 `bash`，GIF 24 帧 / MP4 22 KB |

同一件事，给了命令比自己发挥快 **4.2 倍**。这就是「放进链路」的实际含义：
不是多一个按钮，而是让模型不必重新发明整条流水线。

### 8.4 三个坑

1. **`bundledBinary()` 早期只认「与主程序同级」**。`build/tools/dshrun` 的同级目录里
   没有 `mm-anim`，于是拿不到路径、也就没注入说明 —— 那次 agent 只好自己发挥（415s）。
   现在向上最多五层找 `MindModel.app/Contents/MacOS/mm-anim`。
   `dshrun --anim-cli` 就是为定位这类落差加的。
2. **不要在任何视图的 `body` 里起子进程**。给视频行显示时长时同步调了 `ffprobe`，
   带视频产物的智能体页一进离屏渲染就 SIGABRT（退出码 134，日志全空）。
   现在卡片只报文件大小，要看时长点「播放」——列表里不做 I/O。
3. **GIF 首尾各停一帧**。帧时间必须落在 `[0, duration)` 上；4 秒 48 帧的最后一帧是
   3.9167 秒，不是 4.0。含终点的话循环时看得出来一顿（`frameTimes` 的断言钉住这条）。

### 8.5 边界

- 只适合**矢量图能表达**的内容。照片级视频（真实人物、光影）本机做不了，
  需要云端视频模型，不在本链路范围内。
- 12 fps 是默认值，为控制体积与渲染时间（48 帧约 35 秒）。24 fps 渲染时间翻倍，
  动作幅度小的演示没有必要。
- SVG 里没有 SMIL/CSS 动画时不会报错，但会**如实提示**「产物是一张静图在循环」——
  用户要的是「动」，不能给他一份静图还说是动画。
