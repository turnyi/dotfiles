import { execFile } from "node:child_process"
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs"
import { mkdir, rename, writeFile } from "node:fs/promises"
import os from "node:os"
import path from "node:path"
import { promisify } from "node:util"
import { createEffect, createMemo, createSignal, onCleanup, Show } from "solid-js"
import { Plugin, usePlugin } from "@opencode/plugin/tui"

const execFileAsync = promisify(execFile)

interface GitSnapshot {
  root: string
  branch: string
  worktree: string
  ticket: string
  ins: number
  del: number
}

interface PrSnapshot {
  text: string
  state: "open" | "merged" | "closed"
}

interface VerifySnapshot {
  text: string
  tone: "success" | "error" | "warning"
}

interface EnvSnapshot {
  dirLabel: string
  bookmark: string
  git?: GitSnapshot
  pr?: PrSnapshot
  slot?: string
  verify?: VerifySnapshot
}

async function runCmd(cmd: string, args: string[], cwd?: string, timeout = 3000): Promise<string> {
  try {
    const { stdout } = await execFileAsync(cmd, args, { cwd, timeout, maxBuffer: 1024 * 1024 })
    return stdout.trim()
  } catch {
    return ""
  }
}

function abbreviateHome(dir: string): string {
  const home = os.homedir()
  if (dir === home) return "~"
  if (dir.startsWith(`${home}/`)) return `~/${dir.slice(home.length + 1)}`
  return dir
}

function shortDir(dir: string): string {
  const rel = abbreviateHome(dir)
  const parts = rel.split("/").filter(Boolean)
  if (parts.length <= 2) return rel
  return `${parts[0] === "~" ? "~/" : ""}${parts.slice(-2).join("/")}`
}

function formatTokens(n: number): string {
  if (n >= 1_000_000) return `${(n / 1_000_000).toFixed(1)}m`
  if (n >= 1_000) return `${(n / 1_000).toFixed(1)}k`
  return String(n)
}

function readBookmark(sessionID?: string): string {
  if (!sessionID) return ""
  const file = path.join(os.homedir(), ".claude", "bookmarks.tsv")
  if (!existsSync(file)) return ""
  try {
    const lines = readFileSync(file, "utf8").split(/\r?\n/)
    for (const line of lines) {
      if (!line.startsWith(`${sessionID}\t`)) continue
      const label = line.split("\t")[1]?.trim() ?? ""
      return label ? `★ [${label}]` : "★"
    }
  } catch {}
  return ""
}

function parseShortstat(stat: string): { ins: number; del: number } {
  const insMatch = /(\d+)\s+insertion/.exec(stat)
  const delMatch = /(\d+)\s+deletion/.exec(stat)
  return {
    ins: insMatch ? Number(insMatch[1]) : 0,
    del: delMatch ? Number(delMatch[1]) : 0,
  }
}

async function readGitSnapshot(cwd: string): Promise<GitSnapshot | undefined> {
  const gitDir = await runCmd("git", ["-C", cwd, "rev-parse", "--git-dir"])
  if (!gitDir) return undefined
  const [root, branchRaw, unstaged, staged] = await Promise.all([
    runCmd("git", ["-C", cwd, "rev-parse", "--show-toplevel"]),
    runCmd("git", ["-C", cwd, "symbolic-ref", "--short", "HEAD"]),
    runCmd("git", ["-C", cwd, "diff", "--shortstat"]),
    runCmd("git", ["-C", cwd, "diff", "--cached", "--shortstat"]),
  ])
  const worktreeMarker = "/worktrees/"
  const wtIdx = gitDir.lastIndexOf(worktreeMarker)
  const worktree = wtIdx >= 0 ? gitDir.slice(wtIdx + worktreeMarker.length) : "main"
  const branch = branchRaw || "(detached)"
  const ticketMatch = /en-\d+/i.exec(branch)
  const a = parseShortstat(unstaged)
  const b = parseShortstat(staged)
  return {
    root: root || cwd,
    branch,
    worktree,
    ticket: ticketMatch ? ticketMatch[0].toUpperCase() : "",
    ins: a.ins + b.ins,
    del: a.del + b.del,
  }
}

const prRefreshing = new Set<string>()

function prCacheKey(root: string, branch: string): string {
  let hash = 2166136261
  const text = `${root}\n${branch}`
  for (let i = 0; i < text.length; i++) {
    hash ^= text.charCodeAt(i)
    hash = Math.imul(hash, 16777619)
  }
  return (hash >>> 0).toString(16)
}

function parsePrCache(value: string): PrSnapshot | undefined {
  const trimmed = value.trim()
  if (!trimmed || trimmed === "none") return undefined
  const [num, state] = trimmed.split(/\s+/)
  if (!num) return undefined
  if (state === "MERGED") return { text: `󰓂 #${num} merged`, state: "merged" }
  if (state === "CLOSED") return { text: `󰓂 #${num} closed`, state: "closed" }
  return { text: `󰓂 #${num}`, state: "open" }
}

async function readPrSnapshot(root: string, branch: string): Promise<PrSnapshot | undefined> {
  if (!branch || branch === "(detached)") return undefined
  if (["main", "master", "staging", "develop"].includes(branch)) return undefined

  const cacheDir = path.join(os.tmpdir(), "opencode-statusline-pr")
  const key = prCacheKey(root, branch)
  const cacheFile = path.join(cacheDir, key)
  const ttlMs = 120_000

  const refresh = async () => {
    if (prRefreshing.has(key)) return
    prRefreshing.add(key)
    try {
      await mkdir(cacheDir, { recursive: true })
      const out = await runCmd(
        "gh",
        ["pr", "list", "--head", branch, "--state", "all", "--limit", "1", "--json", "number,state"],
        root,
        6000,
      )
      let value = "none"
      if (out) {
        const parsed = JSON.parse(out) as Array<{ number?: number; state?: string }>
        const first = parsed[0]
        if (first?.number) value = `${first.number} ${first.state ?? "OPEN"}`
      }
      const tmp = `${cacheFile}.tmp`
      await writeFile(tmp, value, "utf8")
      await rename(tmp, cacheFile)
    } catch {} finally {
      prRefreshing.delete(key)
    }
  }

  if (existsSync(cacheFile)) {
    try {
      const age = Date.now() - statSync(cacheFile).mtimeMs
      if (age > ttlMs) void refresh()
      return parsePrCache(readFileSync(cacheFile, "utf8"))
    } catch {
      return undefined
    }
  }

  void refresh()
  return undefined
}

async function readCentinelSlot(cwd: string): Promise<string | undefined> {
  const slotsDir = path.join(os.homedir(), ".centinel-v2-slots")
  if (!existsSync(slotsDir)) return undefined
  try {
    const locks = readdirSync(slotsDir).filter((file) => file.startsWith("slot-") && file.endsWith(".lock"))
    for (const file of locks) {
      const content = readFileSync(path.join(slotsDir, file), "utf8")
      const fields = Object.fromEntries(
        content
          .split(/\r?\n/)
          .filter((line) => line.includes("="))
          .map((line) => {
            const idx = line.indexOf("=")
            return [line.slice(0, idx), line.slice(idx + 1)]
          }),
      )
      const worktree = fields.worktree
      if (!worktree || !cwd.startsWith(worktree)) continue
      const slot = fields.slot
      if (!slot) continue
      const runningOut = await runCmd("docker", ["ps", "--format", "{{.Names}}"], undefined, 2500)
      const running = new Set(runningOut.split(/\r?\n/).filter(Boolean))
      const parts = [`⧉ s${slot}`]
      for (const svc of ["web", "api"]) {
        const port = fields[`${svc}Port`]
        if (!port) continue
        const up = running.has(`centinel-${svc}-slot${slot}`)
        parts.push(up ? `:${port}` : `:${port}↓`)
      }
      return parts.join(" ")
    }
  } catch {}
  return undefined
}

function readVerifySnapshot(root: string): VerifySnapshot | undefined {
  const jobsDir = path.join(os.homedir(), ".centinel-v2-slots", "verify-jobs")
  if (existsSync(jobsDir)) {
    try {
      const jobFiles = readdirSync(jobsDir)
        .filter((f) => f.endsWith(".job"))
        .sort()
      const laneRank = (file: string) => {
        const raw = readFileSync(path.join(jobsDir, file), "utf8")
        const lane = /^lane=(.*)$/m.exec(raw)?.[1]
        return lane === "now" ? 0 : lane === "urgent" ? 1 : 2
      }
      let mine: string | undefined
      for (const file of jobFiles) {
        const stem = path.join(jobsDir, file.slice(0, -4))
        if (existsSync(`${stem}.done`)) continue
        const raw = readFileSync(path.join(jobsDir, file), "utf8")
        const wt = /^worktree=(.*)$/m.exec(raw)?.[1]
        if (wt !== root) continue
        if (existsSync(`${stem}.held`)) return { text: "⏸ verify held", tone: "warning" }
        if (!existsSync(`${stem}.running`)) mine = file
        break
      }
      if (mine) {
        let ahead = 0
        let before = true
        const myRank = laneRank(mine)
        for (const file of jobFiles) {
          if (file === mine) {
            before = false
            continue
          }
          const stem = path.join(jobsDir, file.slice(0, -4))
          if (existsSync(`${stem}.done`) || existsSync(`${stem}.running`)) continue
          const rank = laneRank(file)
          if (rank < myRank || (before && rank === myRank)) ahead++
        }
        return { text: `⏳ verify · ${ahead} ahead`, tone: "warning" }
      }
    } catch {}
  }

  const progressFile = path.join(root, ".verify-progress.json")
  if (!existsSync(progressFile)) return undefined
  try {
    const mtimeAgeMs = Date.now() - statSync(progressFile).mtimeMs
    if (mtimeAgeMs > 3 * 3600 * 1000) return undefined
    const data = JSON.parse(readFileSync(progressFile, "utf8")) as {
      startedAt?: number
      endedAt?: number
      exitCode?: number | string
      done?: number
      total?: number
      steps?: Array<{ name?: string; status?: string }>
    }
    if (!data.startedAt) return undefined
    const failed = (data.steps ?? [])
      .filter((step) => step.status === "failed" || step.status === "killed")
      .map((step) => step.name)
      .filter(Boolean)
    if (!data.endedAt) {
      const suffix = failed.length > 0 ? ` ✗${failed.length}` : ""
      return { text: `⚙ ${data.done ?? 0}/${data.total ?? 0}${suffix}`, tone: "warning" }
    }
    const nowSec = Math.floor(Date.now() / 1000)
    if (nowSec - data.endedAt > 10_800) return undefined
    const dt = new Date(data.endedAt * 1000)
    const hhmm = `${String(dt.getHours()).padStart(2, "0")}:${String(dt.getMinutes()).padStart(2, "0")}`
    if (data.exitCode === 0 || data.exitCode === "0") {
      return { text: `✓ verify ${hhmm}`, tone: "success" }
    }
    const label = failed.length > 0 ? failed.slice(0, 2).join(", ") : hhmm
    return { text: `✗ verify ${label}`, tone: "error" }
  } catch {
    return undefined
  }
}

async function collectEnv(cwd: string, sessionID?: string): Promise<EnvSnapshot> {
  const [git, slot] = await Promise.all([readGitSnapshot(cwd), readCentinelSlot(cwd)])
  const pr = git ? await readPrSnapshot(git.root, git.branch) : undefined
  const verify = git ? readVerifySnapshot(git.root) : undefined
  return {
    dirLabel: shortDir(cwd),
    bookmark: readBookmark(sessionID),
    git,
    pr,
    slot,
    verify,
  }
}

function setTmuxOptions(pane: string, opts: Record<string, string | undefined>, refresh = false): void {
  const args: string[] = []
  for (const [key, val] of Object.entries(opts)) {
    if (args.length > 0) args.push(";")
    if (val === undefined) {
      args.push("set-option", "-pu", "-t", pane, key)
    } else {
      args.push("set-option", "-p", "-t", pane, key, val)
    }
  }
  if (refresh) {
    if (args.length > 0) args.push(";")
    args.push("refresh-client", "-S")
  }
  if (args.length === 0) return
  execFile("tmux", args, () => {})
}

function StatusStrip(props: { sessionID?: string }) {
  const context = usePlugin()
  const [env, setEnv] = createSignal<EnvSnapshot>({ dirLabel: "" , bookmark: "" })
  const [tick, setTick] = createSignal(0)

  const currentLocation = createMemo(() => {
    const sid = props.sessionID
    if (sid) {
      const session = context.data.session.get(sid)
      if (session?.location) return session.location
    }
    return context.location ?? context.data.location.default()
  })

  const currentDir = createMemo(() => currentLocation()?.directory ?? process.cwd())

  createEffect(() => {
    const cwd = currentDir()
    const sid = props.sessionID
    tick()
    let cancelled = false
    void collectEnv(cwd, sid).then((snap) => {
      if (!cancelled) setEnv(snap)
    })
    onCleanup(() => {
      cancelled = true
    })
  })

  const timer = setInterval(() => setTick((n) => n + 1), 8000)
  const stopDone = context.data.on("session.execution.succeeded", () => setTick((n) => n + 1))
  const stopInt = context.data.on("session.execution.interrupted", () => setTick((n) => n + 1))
  onCleanup(() => {
    clearInterval(timer)
    stopDone()
    stopInt()
  })

  const contextUsage = createMemo(() => {
    const sid = props.sessionID
    if (!sid) return undefined
    const messages = context.data.session.message.list(sid) ?? []
    const last = [...messages].reverse().find((m) => m.type === "assistant" && m.tokens)
    if (!last || last.type !== "assistant" || !last.tokens) return undefined
    const t = last.tokens
    const total = (t.input ?? 0) + (t.output ?? 0) + (t.reasoning ?? 0) + (t.cache?.read ?? 0) + (t.cache?.write ?? 0)
    if (total <= 0) return undefined
    const models = context.data.location.model.list(currentLocation()) ?? []
    const info = models.find((m) => m.providerID === last.model?.providerID && m.id === last.model?.id)
    const percent = info?.limit?.context ? Math.round((total / info.limit.context) * 100) : undefined
    return { total, percent }
  })

  const activeSubs = createMemo(() => {
    const sid = props.sessionID
    if (!sid) return 0
    const family = context.data.session.family(sid) ?? []
    let running = 0
    for (const id of family) {
      if (id === sid) continue
      const status = context.data.session.status(id)
      if (status === "running") running++
    }
    return running
  })

  const branchLabel = createMemo(() => {
    const git = env().git
    if (!git) return ""
    const base = git.ticket || git.branch.replace(/^[^/]+\//, "")
    if (git.worktree !== "main" && !git.branch.toLowerCase().includes(git.worktree.toLowerCase())) {
      return `${base}@${git.worktree}`
    }
    return base
  })

  const sepColor = () => context.theme.text.faint ?? context.theme.text.muted
  const ctxColor = () => {
    const pct = contextUsage()?.percent ?? 0
    if (pct >= 85) return context.theme.text.feedback.error.base
    if (pct >= 60) return context.theme.text.feedback.warning.base
    return context.theme.text.muted
  }

  return (
    <box flexDirection="row" gap={1} flexShrink={1}>
      <Show when={env().bookmark}>
        <text fg={context.theme.hue.yellow[200]}>{env().bookmark}</text>
      </Show>

      <Show
        when={env().git}
        fallback={<text fg={context.theme.hue.cyan[200]}>󰷏 {env().dirLabel}</text>}
      >
        {(git) => (
          <>
            <Show when={!git().ticket}>
              <text fg={context.theme.hue.cyan[200]}>󰷏 {env().dirLabel}</text>
              <text fg={sepColor()}>·</text>
            </Show>
            <text fg={context.theme.hue.purple[200]}>󰘬 {branchLabel()}</text>
            <Show when={git().ins > 0 || git().del > 0}>
              <text fg={sepColor()}>·</text>
              <box flexDirection="row" gap={0}>
                <text fg={context.theme.hue.green[200]}>+{git().ins}</text>
                <text fg={sepColor()}>/</text>
                <text fg={context.theme.hue.red[200]}>-{git().del}</text>
              </box>
            </Show>
          </>
        )}
      </Show>

      <Show when={env().pr}>
        {(pr) => (
          <>
            <text fg={sepColor()}>·</text>
            <text
              fg={
                pr().state === "merged"
                  ? context.theme.hue.purple[200]
                  : pr().state === "closed"
                    ? context.theme.text.muted
                    : context.theme.hue.cyan[200]
              }
            >
              {pr().text}
            </text>
          </>
        )}
      </Show>

      <Show when={env().slot}>
        {(slot) => (
          <>
            <text fg={sepColor()}>·</text>
            <text fg={context.theme.hue.green[200]}>{slot()}</text>
          </>
        )}
      </Show>

      <Show when={env().verify}>
        {(verify) => (
          <>
            <text fg={sepColor()}>·</text>
            <text
              fg={
                verify().tone === "success"
                  ? context.theme.text.feedback.success.base
                  : verify().tone === "error"
                    ? context.theme.text.feedback.error.base
                    : context.theme.text.feedback.warning.base
              }
            >
              {verify().text}
            </text>
          </>
        )}
      </Show>

      <Show when={contextUsage()}>
        {(usage) => (
          <>
            <text fg={sepColor()}>·</text>
            <text fg={ctxColor()}>
              {formatTokens(usage().total)}
              {usage().percent !== undefined ? ` ${usage().percent}%` : ""}
            </text>
          </>
        )}
      </Show>

      <Show when={activeSubs() > 0}>
        <text fg={sepColor()}>·</text>
        <text fg={context.theme.hue.orange[200]}>↳ {activeSubs()}</text>
      </Show>
    </box>
  )
}

export default Plugin.define({
  id: "dotfiles.terminal-status",
  setup(context) {
    const cleanups: Array<() => void> = []

    const promptSlot = context.ui.slot({
      append: "prompt.footer.status",
      render: (input) => <StatusStrip sessionID={input.sessionID} />,
    })
    if (typeof promptSlot === "function") cleanups.push(promptSlot)

    const homeSlot = context.ui.slot({
      append: "home.footer.status",
      render: () => <StatusStrip />,
    })
    if (typeof homeSlot === "function") cleanups.push(homeSlot)

    const pane = process.env.TMUX_PANE
    if (pane) {
      const started = String(Math.floor(Date.now() / 1000))
      const runningSubs = new Set<string>()
      let currentState = ""

      const stampState = (state: string, sessionID?: string) => {
        if (state === currentState) return
        currentState = state
        const now = String(Math.floor(Date.now() / 1000))
        setTmuxOptions(
          pane,
          {
            "@claude_state": state,
            "@claude_state_since": now,
            ...(sessionID ? { "@claude_session": sessionID } : {}),
            "@claude_started": started,
            "@claude_subs": String(runningSubs.size),
          },
          true,
        )
      }

      const isSubagent = (sessionID: string) => Boolean(context.data.session.get(sessionID)?.parentID)

      const route = context.ui.router.current()
      if (route?.type === "session" && route.sessionID) {
        const status = context.data.session.status(route.sessionID)
        stampState(status === "running" ? "working" : "done", route.sessionID)
      } else {
        stampState("done")
      }

      cleanups.push(
        context.data.on("session.execution.started", (event) => {
          const sid = event.data.sessionID
          if (isSubagent(sid)) {
            runningSubs.add(sid)
            setTmuxOptions(pane, { "@claude_subs": String(runningSubs.size) }, true)
            return
          }
          stampState("working", sid)
        }),
        context.data.on("session.execution.succeeded", (event) => {
          const sid = event.data.sessionID
          if (isSubagent(sid)) {
            runningSubs.delete(sid)
            setTmuxOptions(pane, { "@claude_subs": String(runningSubs.size) }, true)
            return
          }
          stampState("done", sid)
        }),
        context.data.on("session.execution.interrupted", (event) => {
          const sid = event.data.sessionID
          if (isSubagent(sid)) {
            runningSubs.delete(sid)
            setTmuxOptions(pane, { "@claude_subs": String(runningSubs.size) }, true)
            return
          }
          stampState("done", sid)
        }),
        context.data.on("session.execution.failed", (event) => {
          const sid = event.data.sessionID
          if (isSubagent(sid)) {
            runningSubs.delete(sid)
            setTmuxOptions(pane, { "@claude_subs": String(runningSubs.size) }, true)
            return
          }
          stampState("done", sid)
        }),
        context.data.on("form.created", (event) => {
          stampState("asking", event.data.form.sessionID)
        }),
        context.data.on("form.replied", () => {
          stampState("working")
        }),
        context.data.on("form.cancelled", () => {
          stampState("working")
        }),
        context.data.on("permission.asked", (event) => {
          stampState("blocked", event.data.sessionID)
        }),
        context.data.on("permission.replied", () => {
          stampState("working")
        }),
      )

      cleanups.push(() => {
        setTmuxOptions(
          pane,
          {
            "@claude_state": undefined,
            "@claude_state_since": undefined,
            "@claude_session": undefined,
            "@claude_started": undefined,
            "@claude_subs": undefined,
          },
          true,
        )
      })
    }

    return () => {
      for (const fn of cleanups.reverse()) fn()
    }
  },
})
