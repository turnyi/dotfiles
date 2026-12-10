import { execFile, spawn } from "node:child_process"
import { existsSync, readdirSync, readFileSync } from "node:fs"
import { appendFile, mkdir, readFile, rename, writeFile } from "node:fs/promises"
import os from "node:os"
import path from "node:path"
import { promisify } from "node:util"
import { Plugin } from "@opencode/plugin"

const execFileAsync = promisify(execFile)
const FLEET_RUN = path.join(process.env.XDG_RUNTIME_DIR || os.tmpdir(), "claude-fleet")

interface RuleDoc {
  name: string
  matchers: RegExp[]
  body: string
}

interface RepoHooks {
  guardBash?: string
  guardMain?: string
  guardProtected?: string
  formatAndLint?: string
  formatTouched?: string
  checkTurn?: string
}

interface RepoEnv {
  dir: string
  repoRoot?: string
  hooks: RepoHooks
  rules: RuleDoc[]
}

interface HookResult {
  code: number
  stdout: string
  stderr: string
}

interface TodoItem {
  content?: string
  status?: string
}

function findNodeBinary(): string {
  const nvmDir = path.join(os.homedir(), ".nvm", "versions", "node")
  if (existsSync(nvmDir)) {
    const versions = readdirSync(nvmDir).sort()
    const latest = versions.at(-1)
    if (latest) {
      const bin = path.join(nvmDir, latest, "bin", "node")
      if (existsSync(bin)) return bin
    }
  }
  return "node"
}

const NODE_BIN = findNodeBinary()

async function resolveRepoRoot(directory: string): Promise<string | undefined> {
  try {
    const { stdout } = await execFileAsync("git", ["-C", directory, "rev-parse", "--show-toplevel"], {
      timeout: 3000,
    })
    const root = stdout.trim()
    return root || undefined
  } catch {
    return undefined
  }
}

function isInsideRepo(repoRoot: string, cwd: string, targetPath: string): boolean {
  const resolved = path.isAbsolute(targetPath) ? targetPath : path.resolve(cwd, targetPath)
  const rel = path.relative(repoRoot, resolved)
  return rel === "" || (!rel.startsWith("..") && !path.isAbsolute(rel))
}

function globToRegex(pattern: string): RegExp {
  const normalized = pattern.replace(/^\/+/, "")
  let out = "^"
  for (let i = 0; i < normalized.length; i++) {
    const ch = normalized[i]
    if (ch === "*") {
      if (normalized[i + 1] === "*") {
        if (normalized[i + 2] === "/") {
          out += "(?:.*/)?"
          i += 2
        } else {
          out += ".*"
          i += 1
        }
      } else {
        out += "[^/]*"
      }
    } else if (ch === "?") {
      out += "[^/]"
    } else if (/[.+^${}()|[\]\\]/.test(ch)) {
      out += `\\${ch}`
    } else {
      out += ch
    }
  }
  return new RegExp(`${out}$`)
}

function parseRuleFile(name: string, raw: string): RuleDoc | undefined {
  const match = /^---\r?\n([\s\S]*?)\r?\n---\r?\n?([\s\S]*)$/.exec(raw)
  if (!match) return undefined
  const [, frontmatter, body] = match
  const paths: string[] = []
  let inPaths = false
  for (const line of frontmatter.split(/\r?\n/)) {
    if (/^paths\s*:/.test(line)) {
      inPaths = true
      continue
    }
    if (inPaths) {
      const item = /^\s*-\s*(.+?)\s*$/.exec(line)
      if (item) {
        paths.push(item[1].replace(/^['"]|['"]$/g, ""))
      } else if (/^\S/.test(line)) {
        inPaths = false
      }
    }
  }
  if (paths.length === 0) return undefined
  const trimmed = body.trim()
  if (!trimmed) return undefined
  return { name, matchers: paths.map(globToRegex), body: trimmed }
}

async function loadClaudeRules(repoRoot: string): Promise<RuleDoc[]> {
  const rulesDir = path.join(repoRoot, ".claude", "rules")
  if (!existsSync(rulesDir)) return []
  const entries = readdirSync(rulesDir).filter((file) => file.endsWith(".md"))
  const docs = await Promise.all(
    entries.map(async (file) => {
      try {
        const raw = await readFile(path.join(rulesDir, file), "utf8")
        return parseRuleFile(file.replace(/\.md$/, ""), raw)
      } catch {
        return undefined
      }
    }),
  )
  return docs.filter((doc): doc is RuleDoc => doc !== undefined)
}

function runNodeHook(scriptPath: string, payload: unknown, cwd: string, timeoutMs = 15_000): Promise<HookResult> {
  return new Promise((resolve) => {
    const child = spawn(NODE_BIN, [scriptPath], { cwd, stdio: ["pipe", "pipe", "pipe"] })
    let stdout = ""
    let stderr = ""
    let settled = false
    const timer = setTimeout(() => {
      if (settled) return
      settled = true
      child.kill("SIGKILL")
      resolve({ code: 0, stdout, stderr })
    }, timeoutMs)

    child.stdout.on("data", (chunk: Buffer) => {
      stdout += chunk.toString("utf8")
    })
    child.stderr.on("data", (chunk: Buffer) => {
      stderr += chunk.toString("utf8")
    })
    child.on("error", () => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      resolve({ code: 0, stdout, stderr })
    })
    child.on("close", (code) => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      resolve({ code: code ?? 0, stdout, stderr })
    })

    child.stdin.end(JSON.stringify(payload))
  })
}

function parseHookAsk(stdout: string): { decision?: string; reason?: string } | undefined {
  const trimmed = stdout.trim()
  if (!trimmed.startsWith("{")) return undefined
  try {
    const parsed = JSON.parse(trimmed) as {
      hookSpecificOutput?: { permissionDecision?: string; permissionDecisionReason?: string }
    }
    const out = parsed.hookSpecificOutput
    if (!out) return undefined
    return { decision: out.permissionDecision, reason: out.permissionDecisionReason }
  } catch {
    return undefined
  }
}

function parseStopDecision(stdout: string): { decision?: string; reason?: string } | undefined {
  const trimmed = stdout.trim()
  if (!trimmed.startsWith("{")) return undefined
  try {
    return JSON.parse(trimmed) as { decision?: string; reason?: string }
  } catch {
    return undefined
  }
}

function resolveLinearKey(directory: string): string | undefined {
  if (process.env.LINEAR_API_KEY) return process.env.LINEAR_API_KEY.trim()
  const slot = directory.toLowerCase().includes("opti") ? "optitask" : "centinel"
  const candidates = slot === "centinel" ? ["centinel"] : [slot, "centinel"]
  for (const name of candidates) {
    const keyFile = path.join(os.homedir(), ".config", "linear", name)
    if (!existsSync(keyFile)) continue
    try {
      const value = readFileSync(keyFile, "utf8").trim()
      if (value) return value
    } catch {}
  }
  return undefined
}

function extractFilePath(input: unknown): string | undefined {
  if (!input || typeof input !== "object") return undefined
  const record = input as Record<string, unknown>
  for (const key of ["path", "filePath", "file_path"]) {
    if (typeof record[key] === "string" && record[key].length > 0) return record[key]
  }
  return undefined
}

function summarizeToolInput(input: unknown): string {
  if (!input || typeof input !== "object") return ""
  const record = input as Record<string, unknown>
  for (const key of ["path", "filePath", "file_path", "command", "pattern", "description", "prompt", "url", "query"]) {
    const val = record[key]
    if (typeof val === "string" && val.length > 0) {
      return val.replace(/\s+/g, " ").trim().slice(0, 100)
    }
  }
  return ""
}

async function logFleetAction(sessionID: string, tool: string, input: unknown): Promise<void> {
  try {
    const actionsDir = path.join(FLEET_RUN, "actions")
    await mkdir(actionsDir, { recursive: true })
    const file = path.join(actionsDir, `${sessionID}.log`)
    const now = Math.floor(Date.now() / 1000)
    const detail = summarizeToolInput(input)
    await appendFile(file, `${now}\t${tool}\t${detail}\n`, "utf8")
    const raw = await readFile(file, "utf8")
    const lines = raw.split("\n").filter(Boolean)
    if (lines.length > 80) {
      const tmp = `${file}.tmp`
      await writeFile(tmp, `${lines.slice(-60).join("\n")}\n`, "utf8")
      await rename(tmp, file)
    }
  } catch {}
}

async function stampTmuxTasks(sessionID: string, summary: string, current: string): Promise<void> {
  try {
    const { stdout } = await execFileAsync("tmux", ["list-panes", "-a", "-F", "#{pane_id}\t#{@claude_session}"], {
      timeout: 2000,
    })
    const pane = stdout
      .split("\n")
      .map((line) => line.split("\t"))
      .find(([, sid]) => sid === sessionID)?.[0]
    if (!pane) return
    const now = String(Math.floor(Date.now() / 1000))
    const args = ["set-option", "-p", "-t", pane, "@claude_tasks", summary]
    if (current) {
      args.push(";", "set-option", "-p", "-t", pane, "@claude_task", current)
      args.push(";", "set-option", "-p", "-t", pane, "@claude_task_since", now)
    }
    args.push(";", "refresh-client", "-S")
    await execFileAsync("tmux", args, { timeout: 2000 })
  } catch {}
}

async function recordFleetTodos(sessionID: string, todos: TodoItem[]): Promise<void> {
  try {
    const tasksDir = path.join(FLEET_RUN, "tasks")
    await mkdir(tasksDir, { recursive: true })
    const mapped: Record<string, { subject: string; status: string }> = {}
    let done = 0
    let current = ""
    todos.forEach((item, idx) => {
      const subject = (item.content ?? "").replace(/\s+/g, " ").trim().slice(0, 160)
      const status = item.status ?? "pending"
      mapped[`todo-${idx}`] = { subject, status }
      if (status === "completed") done++
      if (!current && status === "in_progress") current = subject
    })
    const file = path.join(tasksDir, `${sessionID}.json`)
    const tmp = `${file}.tmp`
    await writeFile(tmp, JSON.stringify(mapped), "utf8")
    await rename(tmp, file)
    await stampTmuxTasks(sessionID, `${done}/${todos.length}`, current)
  } catch {}
}

function ruleEntryKey(name: string): string {
  const slug = name
    .toLowerCase()
    .replace(/[^a-z0-9._-]+/g, "-")
    .replace(/^-+|-+$/g, "")
  return `claude-rule.${slug || "rule"}`
}

function existingHook(hooksDir: string, name: string): string | undefined {
  const full = path.join(hooksDir, name)
  return existsSync(full) ? full : undefined
}

async function loadRepoEnv(dir: string): Promise<RepoEnv> {
  const repoRoot = await resolveRepoRoot(dir)
  if (!repoRoot) return { dir, hooks: {}, rules: [] }
  const hooksDir = path.join(repoRoot, ".claude", "hooks")
  return {
    dir,
    repoRoot,
    hooks: {
      guardBash: existingHook(hooksDir, "guard-bash.mjs"),
      guardMain: existingHook(hooksDir, "guard-main-checkout.mjs"),
      guardProtected: existingHook(hooksDir, "guard-protected-files.mjs"),
      formatAndLint: existingHook(hooksDir, "format-and-lint.mjs"),
      formatTouched: existingHook(hooksDir, "format-touched.mjs"),
      checkTurn: existingHook(hooksDir, "check-turn.mjs"),
    },
    rules: await loadClaudeRules(repoRoot),
  }
}

export default Plugin.define({
  id: "dotfiles.claude-compat",
  async setup(ctx) {
    const defaultDir = ctx.location.directory
    const linearKey = resolveLinearKey(defaultDir)
    const disposers: Array<() => Promise<void> | void> = []

    const mcpReg = await ctx.mcp.transform((editor) => {
      if (editor.get("linear")) return
      editor.set(
        "linear",
        linearKey
          ? {
              type: "remote",
              url: "https://mcp.linear.app/mcp",
              headers: { Authorization: `Bearer ${linearKey}` },
            }
          : {
              type: "remote",
              url: "https://mcp.linear.app/mcp",
            },
      )
    })
    disposers.push(() => mcpReg.dispose())

    const repoEnvByDir = new Map<string, Promise<RepoEnv>>()
    const injectedBySession = new Map<string, Set<string>>()
    const dirtySessions = new Set<string>()
    const stopHookActive = new Set<string>()

    function getRepoEnv(dir: string): Promise<RepoEnv> {
      const cached = repoEnvByDir.get(dir)
      if (cached) return cached
      const loading = loadRepoEnv(dir)
      repoEnvByDir.set(dir, loading)
      return loading
    }

    async function resolveSessionEnv(sessionID: string): Promise<RepoEnv> {
      const info = await ctx.session.get({ sessionID }).catch(() => undefined)
      const dir = info?.location?.directory || defaultDir
      return getRepoEnv(dir)
    }

    void getRepoEnv(defaultDir)

    async function injectMatchingRules(sessionID: string, targetPath: string, env: RepoEnv): Promise<void> {
      if (!env.repoRoot || env.rules.length === 0) return
      const resolved = path.isAbsolute(targetPath) ? targetPath : path.resolve(env.dir, targetPath)
      const rel = path.relative(env.repoRoot, resolved).split(path.sep).join("/")
      if (rel.startsWith("..")) return

      let seen = injectedBySession.get(sessionID)
      if (!seen) {
        seen = new Set()
        injectedBySession.set(sessionID, seen)
      }

      for (const rule of env.rules) {
        const seenKey = `${env.repoRoot}:${rule.name}`
        if (seen.has(seenKey)) continue
        if (!rule.matchers.some((rx) => rx.test(rel))) continue
        try {
          await ctx.session.instructions.entry.put({
            sessionID,
            key: ruleEntryKey(rule.name),
            value: `# Rule: ${rule.name}\n\n${rule.body}`,
          })
          seen.add(seenKey)
        } catch (err) {
          console.error("[claude-compat] failed to inject rule", rule.name, err)
        }
      }
    }

    const permReg = await ctx.permission.hook("evaluate", async (event) => {
      if (event.effect === "deny") return
      const env = await resolveSessionEnv(event.sessionID)
      if (!env.repoRoot) return

      if (event.action === "shell" && env.hooks.guardBash) {
        for (const command of event.resources) {
          const res = await runNodeHook(env.hooks.guardBash, { tool_input: { command }, cwd: env.dir }, env.repoRoot)
          if (res.code === 2) {
            event.effect = "deny"
            event.message = res.stderr.trim() || "Blocked by .claude/hooks/guard-bash.mjs"
            return
          }
          const ask = parseHookAsk(res.stdout)
          if (ask?.decision === "ask") {
            event.effect = "ask"
            event.message = ask.reason
            return
          }
        }
      }

      if (event.action === "edit" && (env.hooks.guardMain || env.hooks.guardProtected)) {
        for (const filePath of event.resources) {
          if (!isInsideRepo(env.repoRoot, env.dir, filePath)) continue
          if (env.hooks.guardMain) {
            const res = await runNodeHook(
              env.hooks.guardMain,
              { tool_input: { file_path: filePath }, cwd: env.dir },
              env.repoRoot,
            )
            if (res.code === 2) {
              event.effect = "deny"
              event.message = res.stderr.trim() || "Blocked by .claude/hooks/guard-main-checkout.mjs"
              return
            }
          }
          if (env.hooks.guardProtected) {
            const res = await runNodeHook(
              env.hooks.guardProtected,
              { tool_input: { file_path: filePath }, cwd: env.dir },
              env.repoRoot,
            )
            if (res.code === 2) {
              event.effect = "deny"
              event.message = res.stderr.trim() || "Blocked by .claude/hooks/guard-protected-files.mjs"
              return
            }
          }
        }
      }
    })
    disposers.push(() => permReg.dispose())

    const beforeReg = await ctx.tool.hook("execute.before", async (event) => {
      void logFleetAction(event.sessionID, event.tool, event.input)

      if (event.tool === "todowrite" && event.input && typeof event.input === "object") {
        const todos = (event.input as { todos?: TodoItem[] }).todos
        if (Array.isArray(todos)) void recordFleetTodos(event.sessionID, todos)
      }

      const filePath = extractFilePath(event.input)
      const isFileOp = filePath && (event.tool === "read" || event.tool === "edit" || event.tool === "write")
      if (!isFileOp) return

      const env = await resolveSessionEnv(event.sessionID)
      await injectMatchingRules(event.sessionID, filePath, env)

      if (
        env.repoRoot &&
        env.hooks.guardProtected &&
        isInsideRepo(env.repoRoot, env.dir, filePath) &&
        (event.tool === "edit" || event.tool === "write")
      ) {
        const record = event.input as Record<string, unknown>
        const payload = {
          cwd: env.dir,
          tool_input: {
            file_path: filePath,
            content: typeof record.content === "string" ? record.content : undefined,
            new_string: typeof record.newString === "string" ? record.newString : undefined,
          },
        }
        const res = await runNodeHook(env.hooks.guardProtected, payload, env.repoRoot)
        if (res.code === 2) {
          throw new Error(res.stderr.trim() || "Blocked by .claude/hooks/guard-protected-files.mjs")
        }
      }
    })
    disposers.push(() => beforeReg.dispose())

    const afterReg = await ctx.tool.hook("execute.after", async (event) => {
      if (event.status !== "completed") return
      if (event.tool === "edit" || event.tool === "write") {
        const filePath = extractFilePath(event.input)
        if (!filePath) return
        const env = await resolveSessionEnv(event.sessionID)
        if (env.repoRoot && isInsideRepo(env.repoRoot, env.dir, filePath)) {
          dirtySessions.add(event.sessionID)
          if (env.hooks.formatAndLint) {
            await runNodeHook(
              env.hooks.formatAndLint,
              { tool_input: { file_path: filePath }, cwd: env.dir },
              env.repoRoot,
              60_000,
            )
          }
        }
        return
      }
      if (event.tool === "shell") {
        const env = await resolveSessionEnv(event.sessionID)
        if (!env.repoRoot) return
        dirtySessions.add(event.sessionID)
        if (env.hooks.formatTouched) {
          await runNodeHook(env.hooks.formatTouched, { cwd: env.dir }, env.repoRoot, 60_000)
        }
      }
    })
    disposers.push(() => afterReg.dispose())

    const promptReg = await ctx.session.hook("prompt", (event) => {
      if (!event.metadata || event.metadata.source !== "claude-compat:check-turn") {
        stopHookActive.delete(event.sessionID)
      }
    })
    disposers.push(() => promptReg.dispose())

    const controller = new AbortController()
    disposers.push(() => controller.abort())

    void (async () => {
      try {
        for await (const event of ctx.event.subscribe({
          types: ["session.execution.succeeded"],
          signal: controller.signal,
        })) {
          const sessionID = event.data.sessionID
          if (!dirtySessions.has(sessionID)) continue
          dirtySessions.delete(sessionID)
          if (stopHookActive.has(sessionID)) {
            stopHookActive.delete(sessionID)
            continue
          }
          const info = await ctx.session.get({ sessionID }).catch(() => undefined)
          if (!info || info.parentID) continue
          const env = await getRepoEnv(info.location?.directory || defaultDir)
          if (!env.repoRoot || !env.hooks.checkTurn) continue
          const res = await runNodeHook(env.hooks.checkTurn, { cwd: env.dir, stop_hook_active: false }, env.repoRoot, 300_000)
          const verdict = parseStopDecision(res.stdout)
          if (verdict?.decision === "block" && verdict.reason) {
            stopHookActive.add(sessionID)
            await ctx.session
              .prompt({
                sessionID,
                text: verdict.reason,
                delivery: "queue",
                metadata: { source: "claude-compat:check-turn" },
              })
              .catch(() => {})
          }
        }
      } catch {}
    })()

    return () => {
      void Promise.all(disposers.map((fn) => fn()))
    }
  },
})
