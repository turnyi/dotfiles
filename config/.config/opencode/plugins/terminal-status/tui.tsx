import { execFile } from "node:child_process"
import { existsSync, readdirSync, readFileSync, statSync, unlinkSync, writeFileSync } from "node:fs"
import os from "node:os"
import path from "node:path"
import { promisify } from "node:util"
import { createEffect, createMemo, createSignal, onCleanup, Show } from "solid-js"
import { Plugin, usePlugin } from "@opencode/plugin/tui"

const execFileAsync = promisify(execFile)

interface VerifySnapshot {
  text: string
  tone: "success" | "error" | "warning"
}

interface StatusSnapshot {
  bookmark: string
  ticket: string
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

async function readTicketAndRoot(cwd: string): Promise<{ root: string; ticket: string }> {
  const [root, branch] = await Promise.all([
    runCmd("git", ["-C", cwd, "rev-parse", "--show-toplevel"]),
    runCmd("git", ["-C", cwd, "symbolic-ref", "--short", "HEAD"]),
  ])
  const match = /en-\d+/i.exec(branch)
  return { root, ticket: match ? match[0].toUpperCase() : "" }
}

function readVerifySnapshot(root: string): VerifySnapshot | undefined {
  if (!root) return undefined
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
        if (existsSync(`${stem}.held`)) return { text: "⏸ held", tone: "warning" }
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
        return { text: `⏳ ${ahead} ahead`, tone: "warning" }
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
      return { text: `✓ ${hhmm}`, tone: "success" }
    }
    const label = failed.length > 0 ? failed.slice(0, 2).join(",") : hhmm
    return { text: `✗ ${label}`, tone: "error" }
  } catch {
    return undefined
  }
}

async function collectStatus(cwd: string, sessionID?: string): Promise<StatusSnapshot> {
  const { root, ticket } = await readTicketAndRoot(cwd)
  return {
    bookmark: readBookmark(sessionID),
    ticket,
    verify: readVerifySnapshot(root),
  }
}

function truncateTitle(title: string, max = 56): string {
  const clean = title.replace(/\s+/g, " ").trim()
  if (clean.length <= max) return clean
  return `${clean.slice(0, max - 1)}…`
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

function notifyFileFor(pane: string): string {
  return path.join(os.tmpdir(), `claude-notify${pane.replace(/%/g, ".")}`)
}

function closeDesktopNotification(pane: string): void {
  const file = notifyFileFor(pane)
  if (!existsSync(file)) return
  try {
    const id = readFileSync(file, "utf8").trim()
    unlinkSync(file)
    if (!id) return
    execFile(
      "gdbus",
      [
        "call",
        "--session",
        "--dest",
        "org.freedesktop.Notifications",
        "--object-path",
        "/org/freedesktop/Notifications",
        "--method",
        "org.freedesktop.Notifications.CloseNotification",
        id,
      ],
      () => {},
    )
  } catch {}
}

function sendDesktopNotification(pane: string, state: "asking" | "blocked"): void {
  closeDesktopNotification(pane)
  execFile(
    "tmux",
    ["display-message", "-p", "-t", pane, "#{session_name}:#{window_index}.#{pane_index}\t#{pane_current_path}"],
    (_err, stdout) => {
      const [loc = "", cwd = ""] = stdout.trim().split("\t")
      const dir = path.basename(cwd) || cwd
      const title = state === "asking" ? `OpenCode is asking · ${loc}` : `OpenCode is blocked · ${loc}`
      const body = state === "asking" ? `${dir} — waiting on your answer` : `${dir} — needs permission`
      execFile(
        "notify-send",
        ["-p", "-u", "critical", "-a", "opencode", "-i", "utilities-terminal", title, body],
        (_nErr, nOut) => {
          const id = nOut?.trim()
          if (!id) return
          try {
            writeFileSync(notifyFileFor(pane), id, "utf8")
          } catch {}
        },
      )
    },
  )
}

function extractLastAssistantLine(messages: readonly unknown[]): string {
  for (let i = messages.length - 1; i >= 0; i--) {
    const msg = messages[i] as { type?: string; content?: Array<{ type?: string; text?: string }> }
    if (msg?.type !== "assistant" || !Array.isArray(msg.content)) continue
    for (let j = msg.content.length - 1; j >= 0; j--) {
      const part = msg.content[j]
      if (part?.type !== "text" || typeof part.text !== "string") continue
      const line = part.text
        .split(/\r?\n/)
        .map((l) => l.trim())
        .find(Boolean)
      if (line) return line.slice(0, 160)
    }
  }
  return ""
}

function StatusStrip(props: { sessionID?: string }) {
  const context = usePlugin()
  const [snap, setSnap] = createSignal<StatusSnapshot>({ bookmark: "", ticket: "" })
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

  const sessionTitle = createMemo(() => {
    const sid = props.sessionID
    if (!sid) return ""
    const raw = context.data.session.get(sid)?.title ?? ""
    return raw ? truncateTitle(raw) : ""
  })

  createEffect(() => {
    const cwd = currentDir()
    const sid = props.sessionID
    tick()
    let cancelled = false
    void collectStatus(cwd, sid).then((next) => {
      if (!cancelled) setSnap(next)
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

  const isRunning = createMemo(() => {
    const sid = props.sessionID
    return sid ? context.data.session.status(sid) === "running" : false
  })

  const hasIdentity = createMemo(() => Boolean(snap().bookmark || snap().ticket || sessionTitle()))
  const sepColor = () => context.theme.text.faint ?? context.theme.text.muted

  return (
    <box flexDirection="row" gap={1} flexGrow={1} flexShrink={1} minWidth={0} height={1}>
      <Show when={isRunning()}>
        <text fg={context.theme.hue.cyan[200]} wrapMode="none" flexShrink={0}>
          󰑮
        </text>
      </Show>

      <Show when={snap().bookmark}>
        <text fg={context.theme.hue.yellow[200]} wrapMode="none" flexShrink={0}>
          {snap().bookmark}
        </text>
      </Show>

      <Show when={snap().ticket}>
        <text fg={context.theme.hue.purple[200]} wrapMode="none" flexShrink={0}>
          {snap().ticket}
        </text>
      </Show>

      <Show when={snap().ticket && sessionTitle()}>
        <text fg={sepColor()} wrapMode="none" flexShrink={0}>
          ·
        </text>
      </Show>

      <Show when={sessionTitle()}>
        <text fg={context.theme.text.base} wrapMode="none" truncate={true} flexShrink={1}>
          {sessionTitle()}
        </text>
      </Show>

      <Show when={snap().verify}>
        {(verify) => (
          <>
            <Show when={hasIdentity()}>
              <text fg={sepColor()} wrapMode="none" flexShrink={0}>
                ·
              </text>
            </Show>
            <text
              wrapMode="none"
              flexShrink={0}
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
    </box>
  )
}

export default Plugin.define({
  id: "dotfiles.terminal-status",
  setup(context) {
    const cleanups: Array<() => void> = []

    const promptSlot = context.ui.slot({
      replace: "prompt.footer.status",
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

      const stampState = (state: string, sessionID?: string, extra?: Record<string, string>) => {
        const unchanged = state === currentState && !extra
        if (unchanged) return
        const prev = currentState
        currentState = state
        const now = String(Math.floor(Date.now() / 1000))
        setTmuxOptions(
          pane,
          {
            "@claude_state": state,
            ...(state !== prev ? { "@claude_state_since": now } : {}),
            ...(sessionID ? { "@claude_session": sessionID } : {}),
            "@claude_started": started,
            "@claude_subs": String(runningSubs.size),
            ...extra,
          },
          true,
        )
        if (state !== prev) {
          if (state === "asking" || state === "blocked") {
            sendDesktopNotification(pane, state)
          } else {
            closeDesktopNotification(pane)
          }
        }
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
          const messages = context.data.session.message.list(sid) ?? []
          const last = extractLastAssistantLine(messages)
          stampState("done", sid, last ? { "@claude_last": last } : undefined)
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
        closeDesktopNotification(pane)
        setTmuxOptions(
          pane,
          {
            "@claude_state": undefined,
            "@claude_state_since": undefined,
            "@claude_session": undefined,
            "@claude_started": undefined,
            "@claude_subs": undefined,
            "@claude_last": undefined,
            "@claude_task": undefined,
            "@claude_task_since": undefined,
            "@claude_tasks": undefined,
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
