#!/usr/bin/env node
// DSH SDK 握手探针：验证 MindModel 侧要实现的那条链路真的能走通。
//
// 用法：
//   DEEPSEEK_BASE_URL=http://127.0.0.1:8099/v1 DEEPSEEK_API_KEY=<key> \
//   node probe.mjs "任务文本" [model]
//
// 它做的事和 MindModel 的 Swift 客户端将要做的一模一样：
//   spawn dsh --profile mindmodel-sdk  →  newline-delimited JSON-RPC over stdio
//   1) initialize { cwd, provider, model }
//   2) session/prompt { sessionId, contentBlocks }
//   3) 收集 session.event / session.status 通知，直到 status=idle
//
// 刻意不引第三方依赖，因为 Swift 侧也不会有：协议就是「一行一个 JSON」。

import { spawn } from 'node:child_process'
import { createInterface } from 'node:readline'
import { appendFileSync } from 'node:fs'

const BIN = process.env.DSH_BIN ||
  '/Users/sxhfut/.npm/_npx/1e7f6d9597241db0/node_modules/@deepseek-ai/dsh/lib/bin.js'
const PROFILE = process.env.DSH_PROFILE || 'mindmodel-sdk'
const TASK = process.argv[2] || '只回答两个字：在线'
const MODEL = process.argv[3] || process.env.DSH_MODEL || 'qwen3-30b-a3b'
const PROVIDER = process.env.DSH_PROVIDER || 'deepseek-official'
const CWD = process.env.DSH_CWD || process.cwd()

// --patch 指向只覆盖「默认模型 + 会话落盘根」的覆盖层；不给则跑 dsh 打包时的默认值
const PATCH = process.env.DSH_PATCH || new URL('./local-omlx.patch.yml', import.meta.url).pathname
const args = [BIN, '--profile', PROFILE]
if (PATCH) args.push('--patch', PATCH)

const child = spawn(process.execPath, args, {
  cwd: CWD,
  env: { ...process.env },
  stdio: ['pipe', 'pipe', 'pipe'],
})

const rl = createInterface({ input: child.stdout })
let nextId = 1
let settled = false

function send(method, params) {
  const id = nextId++
  child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n')
  return id
}

// 事件流按「出现过什么事件类型」做频次统计，比刷全量日志有用
const kinds = new Map()
function note(kind) { kinds.set(kind, (kinds.get(kind) ?? 0) + 1) }

const timer = setTimeout(() => {
  console.error(`\n[probe] 超时（90s）未收到 idle，当前事件统计：`)
  for (const [k, n] of kinds) console.error(`  ${k} × ${n}`)
  child.kill('SIGTERM')
  process.exit(2)
}, 90_000)

function finish(msg) {
  if (settled) return
  settled = true
  clearTimeout(timer)
  console.error(`\n[probe] ${msg}`)
  for (const [k, n] of [...kinds].sort((a, b) => b[1] - a[1])) {
    console.error(`  ${k} × ${n}`)
  }
  try { child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: nextId++, method: 'shutdown', params: {} }) + '\n') } catch {}
  setTimeout(() => { child.kill('SIGTERM'); process.exit(0) }, 300)
}

rl.on('line', (line) => {
  if (!line.trim()) return
  // DSH_DUMP=<路径> 时把每条原始帧落盘，用来核对 Swift 侧解析要吃的真实形状
  if (process.env.DSH_DUMP) {
    try { appendFileSync(process.env.DSH_DUMP, line + '\n') } catch {}
  }
  let msg
  try { msg = JSON.parse(line) } catch { return }

  // 响应
  if (msg.id !== undefined && msg.method === undefined) {
    if (msg.error) {
      console.error(`[probe] 请求 ${msg.id} 失败：`, JSON.stringify(msg.error))
      finish('响应错误')
      return
    }
    if (msg.result?.serverInfo) {
      console.error(`[probe] 握手成功：${msg.result.serverInfo.name} ${msg.result.serverInfo.version}`)
      // sessionId 是持久化的：同一个 id 再 prompt 会报 `session "x" already exists`，
      // 所以每轮探针默认用新 id；要测「续聊」就用 DSH_SESSION 钉住。
      send('session/prompt', {
        sessionId: process.env.DSH_SESSION || `mm-${Date.now()}`,
        contentBlocks: [{ type: 'text', text: TASK }],
      })
      return
    }
    console.error(`[probe] 请求 ${msg.id} 返回：`, JSON.stringify(msg.result).slice(0, 200))
    return
  }

  // 通知
  if (msg.method === 'session.event') {
    const ev = msg.params?.event ?? {}
    const kind = ev.kind ?? ev.type ?? 'unknown'
    note(`event:${kind}`)
    const text = JSON.stringify(ev)
    if (kind.includes('assistant') || kind.includes('message')) {
      console.error(`[event ${kind}] ${text.slice(0, 260)}`)
    }
    return
  }
  if (msg.method === 'session.status') {
    note(`status:${msg.params?.status}`)
    console.error(`[probe] 状态 → ${msg.params?.status}`)
    if (msg.params?.status === 'idle') finish('任务结束')
    return
  }
  if (msg.method === 'subagent.started' || msg.method === 'subagent.finished') {
    note(msg.method)
    return
  }
  note(`other:${msg.method}`)
})

child.stderr.on('data', (d) => {
  const s = d.toString()
  // 推理流会走 stderr，只挑关键字，免得把探针输出淹掉
  if (/error|Error|失败|not found|401|400/i.test(s)) process.stderr.write(`[child] ${s}`)
})

child.on('exit', (code) => {
  if (!settled) { console.error(`\n[probe] 子进程退出 code=${code}`); finish('异常退出') }
})

// 握手
send('initialize', { cwd: CWD, provider: PROVIDER, model: MODEL })
console.error(`[probe] initialize cwd=${CWD} provider=${PROVIDER} model=${MODEL}`)
