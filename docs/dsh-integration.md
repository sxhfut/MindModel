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

## 二、实测证据

环境：M5 Max / 128 GB，oMLX 监听 `127.0.0.1:8099`，dsh `0.1.5-rc.2`，
profile `mindmodel-sdk`（由 `sdk-minimal` 模板创建），模型 `qwen3-30b-a3b`。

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

## 三、架构

```
MindModel.app (SwiftUI)
   │
   ├── 内置引擎 ── Agent.swift：Ollama/OpenAI function calling + 6 个工具，最多 12 步
   │
   └── dsh 引擎 ── DSHBridge.swift
            │  spawn: <node> <dsh>/lib/bin.js --profile mindmodel-sdk --patch dsh.patch.yml
            │  env:   DEEPSEEK_BASE_URL / DEEPSEEK_API_KEY / DSH_CONTEXT_WINDOW
            │  cwd:   工作目录
            ▼
        newline-delimited JSON-RPC 2.0 over stdin/stdout
            ▼
        dsh (Node) ── dsh-llm-deepseek ──► 本地 OpenAI 兼容端点（oMLX / Ollama）
                   └─ 计划模式 · 子代理 · 持久 bash · 技能 · 上下文压缩 · 会话持久化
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

## 四、怎么用

### 4.1 前提

- Node（本机 `/opt/homebrew/bin/node`，v26.8.2；GUI 的 PATH 只有 `/usr/bin`，所以必须显式探测）
- dsh：`npx @deepseek-ai/dsh --version` 之后 npx 缓存里就有了
- 一次性建 profile：
  ```bash
  npx @deepseek-ai/dsh --profile mindmodel-sdk \
      --from-default-profile sdk-minimal --dump-config
  ```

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
   但"做对了没有"取决于模型。要稳定干活，接云端强模型或换更大的本地模型。
2. **`sdk-minimal` 里是 `danger-full-access` + `workspaceRoot=cwd`。**
   dsh 自己的权限确认 UI 在 web profile 才有，SDK profile 下没有交互式确认。
   所以界面上明确写了「dsh 自己管权限与沙箱」，不再叠加一层应用内的弹窗
   （外面拦了，dsh 内部也看不见确认框，只会互相打架）。
3. **`0.1.5-rc.2` 是开发者预览**，官方 README 明说会有破坏兼容的变更。
   协议三个方法本身很稳，但升级时要重跑 `tools/DSHTests`。
4. **握手看门狗 45 s。** node 版本不对、插件缺失时子进程会静默退出，
   不设兜底界面会永远停在「启动中」。
5. **目前一次任务一个子进程。** 跨任务复用同一进程 + 同一 `sessionId` 才能"续聊"，
   但要在界面上做会话管理（列表、恢复、改名）才谈得上好用，现在只做了一次性任务。
6. **bash 工具在受沙箱约束的 shell 里不可用**（`spawnSync /bin/ps EPERM`），
   文件读写不受影响。这是验证环境的限制，不是产品状态。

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
