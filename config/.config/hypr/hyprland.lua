local terminal       = "kitty"
local browser        = "google-chrome-stable"
local fileManager    = "Files"
local discord        = "discord"
local menu           = "vicinae toggle"
local music          = "Spotify"
local clipboard      = "vicinae deeplink vicinae://launch/clipboard/history"
local notificationPending = "vicinae cmd launch @turnyi/notification-history:pending"
local notificationHistory = "vicinae cmd launch @turnyi/notification-history:history"
local postman        = "postman"
local screenRecorder = "wf-recorder-gui"

local chromeCentinel = "Profile 5"
local chromeOptitask = "Profile 1"
local chromePersonal = "Default"

package.path = os.getenv("HOME") .. "/.config/hypr/lua/?.lua;" .. package.path
require("centermaster").setup({})
require("accordion").setup({})

local activeBorder = { colors = { "rgba(4c5bffdd)", "rgba(3cc8ccdd)" }, angle = 45 }

local mainMod = "SUPER"

-- Super+letter, then Super+digit within appChordMs, picks that app's Nth window
-- (Super+S, 2 → second Slack) instead of switching workspace. Each pick re-arms
-- the chord, so Super+S, 2, 3 keeps hopping between that app's windows.
local appChordMs = 1000
local appChord = { query = nil, press = 0 }

local function arm_app_chord(query)
  appChord.query = query
  appChord.press = appChord.press + 1
  local press = appChord.press
  hl.timer(function()
    if press == appChord.press then appChord.query = nil end
  end, { timeout = appChordMs, type = "oneshot" })
end

local function focus_or_launch(query)
  return function()
    hl.exec_cmd(string.format('bash ~/scripts/focus-or-lunch.sh "%s"', query))
    arm_app_chord(query)
  end
end

local function workspace_or_app_window(i)
  return function()
    local query = appChord.query
    if not query then
      hl.dispatch(hl.dsp.focus({ workspace = i }))
      return
    end
    hl.exec_cmd(string.format('bash ~/scripts/focus-or-lunch.sh "%s" "" %d', query, i))
    arm_app_chord(query)
  end
end

local function chrome_profile(profile)
  return hl.dsp.exec_cmd(string.format('bash ~/scripts/chrome-profile-focus.sh "%s"', profile))
end

local function chrome_new_tab(profile)
  return hl.dsp.exec_cmd(string.format('%s --profile-directory="%s" about:blank', browser, profile))
end

------------------
---- MONITORS ----
------------------

for _, out in ipairs({ "DP-1", "DP-2", "DP-3", "DP-4" }) do
  hl.monitor({ output = out, mode = "5120x1440@120", position = "auto", scale = 1 })
end
hl.monitor({ output = "", mode = "preferred", position = "auto", scale = 1 })

local g9 = "desc:Samsung Electric Company LC49G95T H4ZT100019"

-- Pinned: "auto" monitors re-flow around the tablet output, which pushed the
-- G9 out from above it as soon as TAB appeared.
local main = { width = 5120, height = 1440 }
local tab = { width = 2960, height = 1848, scale = 2 }
local tabWidth = math.floor(tab.width / tab.scale)
local tabX = math.floor((main.width - tabWidth) / 2)
local sideX = tabX + tabWidth

hl.monitor({ output = g9, mode = "5120x1440@120", position = "0x0", scale = 1 })
hl.monitor({
  output   = "desc:Audio Processing Technology  Ltd MNN",
  mode     = "preferred",
  position = sideX .. "x" .. main.height,
  scale    = 1,
})
hl.monitor({
  output   = "TAB",
  mode     = tab.width .. "x" .. tab.height .. "@120",
  position = string.format("%dx%d", tabX, main.height),
  scale    = tab.scale,
})
-- Headless output remote-play.sh streams over Tailscale; left of the G9 so it
-- never shifts the pinned layout above.
hl.monitor({ output = "REMOTE", mode = "1920x1080@60", position = "-1920x0", scale = 1 })

local g9Layout = "lua:centermaster"
hl.workspace_rule({
  workspace = "m[" .. g9 .. "]",
  layout    = g9Layout,
})

-- At boot the G9's workspace is laid out before its description is known, and a
-- workspace rule never re-evaluates an existing workspace; only a reload does.
local g9Desc = g9:sub(#"desc:" + 1)
hl.on("monitor.added", function(m)
  if m.description:sub(1, #g9Desc) ~= g9Desc then return end
  hl.timer(function()
    for _, ws in ipairs(hl.get_workspaces()) do
      if ws.monitor and ws.monitor.name == m.name and ws.tiled_layout ~= g9Layout then
        hl.dispatch(hl.dsp.exec_cmd("hyprctl reload"))
        return
      end
    end
  end, { timeout = 500, type = "oneshot" })
end)

-------------------------------
---- ENVIRONMENT VARIABLES ----
-------------------------------

hl.env("QT_STYLE_OVERRIDE", "fusion")
hl.env("XCURSOR_SIZE", "24")
hl.env("HYPRCURSOR_SIZE", "24")
hl.env("WLR_RENDERER_ALLOW_SOFTWARE", "0")
hl.env("QT_QPA_PLATFORMTHEME", "qt6ct")

-----------------------
---- LOOK AND FEEL ----
-----------------------

hl.config({
  cursor = {
    inactive_timeout = 3,
  },

  general = {
    gaps_in     = 5,
    gaps_out    = 5,
    border_size = 1,
    col = {
      active_border   = activeBorder,
      inactive_border = "rgba(3a3a4add)",
    },
    resize_on_border = false,
    allow_tearing    = false,
    layout           = "dwindle",
  },

  decoration = {
    rounding         = 10,
    active_opacity   = 0.97,
    inactive_opacity = 0.93,
    shadow = {
      enabled      = true,
      range        = 4,
      render_power = 3,
      color        = "rgba(1a1a1aee)",
    },
    blur = {
      enabled        = true,
      size           = 8,
      ignore_opacity = true,
      passes         = 3,
      noise          = 0.01,
      vibrancy       = 0.1696,
    },
  },

  animations = {
    enabled = false,
  },

  -- pseudotile was dropped in 0.56 — pseudotiling is dispatcher-only now
  -- (hl.dsp.window.pseudo()).
  dwindle = {
    preserve_split = true,
  },

  master = {
    new_status              = "master",
    new_on_top              = true,
    always_keep_position    = true,
    orientation             = "center",
    slave_count_for_center_master = 0,
    mfact                   = 0.45,
  },

  misc = {
    force_default_wallpaper = 1,
    disable_hyprland_logo   = true,
  },

  input = {
    kb_layout    = "us",
    kb_variant   = "",
    kb_model     = "",
    kb_options   = "",
    kb_rules     = "",
    follow_mouse = 1,
    sensitivity  = 0,
    touchpad = {
      natural_scroll = false,
    },
  },
})

require("vimmode").setup({
  skip   = { "kitty", "alacritty" },
  border = activeBorder,
})

-- Curves are still defined even though animations are disabled, so flipping
-- animations.enabled back on does not land on missing bezier names.
hl.curve("easeOutQuint",   { type = "bezier", points = { { 0.23, 1 },   { 0.32, 1 } } })
hl.curve("easeInOutCubic", { type = "bezier", points = { { 0.65, 0.05 }, { 0.36, 1 } } })
hl.curve("linear",         { type = "bezier", points = { { 0, 0 },      { 1, 1 } } })
hl.curve("almostLinear",   { type = "bezier", points = { { 0.5, 0.5 },  { 0.75, 1.0 } } })
hl.curve("quick",          { type = "bezier", points = { { 0.15, 0 },   { 0.1, 1 } } })

hl.device({ name = "epic-mouse-v1", sensitivity = -0.5 })

---------------------
---- KEYBINDINGS ----
---------------------

hl.bind(mainMod .. " + T",         focus_or_launch(terminal))
hl.bind(mainMod .. " + SHIFT + T", hl.dsp.exec_cmd(terminal))

hl.bind(mainMod .. " + B",         chrome_profile(chromePersonal))
hl.bind(mainMod .. " + SHIFT + B", chrome_new_tab(chromePersonal))
hl.bind(mainMod .. " + N",         chrome_profile(chromeCentinel))
hl.bind(mainMod .. " + SHIFT + N", chrome_new_tab(chromeCentinel))

hl.bind(mainMod .. " + E",         focus_or_launch(fileManager))
hl.bind(mainMod .. " + SHIFT + E", hl.dsp.exec_cmd("gtk-launch yazi"))
hl.bind(mainMod .. " + W",         focus_or_launch("whatsapp"))
hl.bind(mainMod .. " + period",        hl.dsp.exec_cmd(notificationPending))
hl.bind(mainMod .. " + SHIFT + period", hl.dsp.exec_cmd(notificationHistory))
hl.bind(mainMod .. " + D",         focus_or_launch(discord))
hl.bind(mainMod .. " + M",         focus_or_launch(music))
hl.bind(mainMod .. " + P",         focus_or_launch(postman))
hl.bind(mainMod .. " + O",         focus_or_launch("linear"))
hl.bind(mainMod .. " + U",         focus_or_launch("com.anthropic.claude-desktop"))
hl.bind(mainMod .. " + SHIFT + U", hl.dsp.exec_cmd("claude-desktop"))
hl.bind(mainMod .. " + G",         hl.dsp.exec_cmd(screenRecorder))
hl.bind(mainMod .. " + S",         focus_or_launch("slack"))
hl.bind(mainMod .. " + C",         hl.dsp.exec_cmd(clipboard))
hl.bind(mainMod .. " + R",         hl.dsp.exec_cmd(menu))
-- Mac parity: PowerClick's ShortClick (⌃⌥Space) and Showtap (⌥⇧P)
hl.bind("CTRL + ALT + space",      hl.dsp.exec_cmd(menu))
hl.bind(mainMod .. " + SHIFT + P", hl.dsp.exec_cmd("bash ~/scripts/presenter-cursor.sh toggle"))

hl.bind(mainMod .. " + Q", hl.dsp.window.close())
hl.bind(mainMod .. " + V", hl.dsp.window.float({ action = "toggle" }))
hl.bind(mainMod .. " + I", hl.dsp.exec_cmd("killall waybar || waybar"), { release = true })
hl.bind(mainMod .. " + SHIFT + D", hl.dsp.exec_cmd("bash ~/scripts/tablet-screen.sh toggle"))
hl.bind(mainMod .. " + SHIFT + M", hl.dsp.exec_cmd("systemctl suspend & hyprlock"))

local overview = "~/scripts/hypr-overview.sh"
local overviewDelayMs = 400
-- xkb keycodes (evdev + 8), as input.keyboard.key reports them.
local superKeys = { [133] = true, [134] = true }
local heldKeys = {}
local overviewPress = 0
local overviewOpen = false

local function hideOverview()
  overviewPress = overviewPress + 1
  if not overviewOpen then return end
  overviewOpen = false
  hl.exec_cmd(overview .. " hide")
end

local function onlySuperHeld()
  for keycode in pairs(heldKeys) do
    if not superKeys[keycode] then return false end
  end
  return true
end

hl.on("input.keyboard.key", function(keycode, _, state)
  local pressed = state == 1
  heldKeys[keycode] = pressed or nil
  if pressed and superKeys[keycode] and onlySuperHeld() then
    overviewPress = overviewPress + 1
    local press = overviewPress
    hl.timer(function()
      if press ~= overviewPress then return end
      overviewOpen = true
      hl.exec_cmd(overview .. " show")
    end, { timeout = overviewDelayMs, type = "oneshot" })
  elseif pressed or superKeys[keycode] then
    hideOverview()
  end
end)

for _, event in ipairs({ "workspace.active", "window.active", "window.open", "window.close", "window.move_to_workspace" }) do
  hl.on(event, function()
    if overviewOpen then hl.exec_cmd(overview .. " refresh") end
  end)
end

hl.layer_rule({
  name  = "hypr-overview-blur",
  match = { namespace = "^hypr-overview$" },
  blur         = true,
  ignore_alpha = 0.2,
  no_anim      = true,
})

local accordionLayout = "lua:accordion"
local layout_before_accordion = {}

local function set_layout(ws, layout)
  hl.workspace_rule({ workspace = tostring(ws.id), layout = layout })
end

local function toggle_layout()
  local ws = hl.get_active_workspace()
  if not ws or ws.tiled_layout == accordionLayout then return end
  local onG9 = ws.monitor and ws.monitor.description:sub(1, #g9Desc) == g9Desc
  local masterLayout = onG9 and g9Layout or "master"
  set_layout(ws, ws.tiled_layout == "dwindle" and masterLayout or "dwindle")
end
hl.bind(mainMod .. " + SHIFT + Y", toggle_layout)

local function toggle_accordion()
  local ws = hl.get_active_workspace()
  if not ws then return end
  if ws.tiled_layout == accordionLayout then
    set_layout(ws, layout_before_accordion[ws.id] or "dwindle")
    layout_before_accordion[ws.id] = nil
  else
    layout_before_accordion[ws.id] = ws.tiled_layout
    set_layout(ws, accordionLayout)
  end
end
hl.bind(mainMod .. " + comma", toggle_accordion)

local deckStep = { left = "focusprev", up = "focusprev", right = "focusnext", down = "focusnext" }
for key, dir in pairs({ left = "left", right = "right", up = "up", down = "down",
                        h = "left", l = "right", k = "up", j = "down" }) do
  hl.bind(mainMod .. " + " .. key, function()
    local ws = hl.get_active_workspace()
    if ws and ws.tiled_layout == accordionLayout then
      hl.dispatch(hl.dsp.layout(deckStep[dir]))
    else
      hl.dispatch(hl.dsp.focus({ direction = dir }))
    end
  end)
end

local function per_layout(centermaster_msg, fallback)
  return function()
    local ws = hl.get_active_workspace()
    if ws and (ws.tiled_layout == "lua:centermaster" or ws.tiled_layout == accordionLayout) then
      hl.dispatch(hl.dsp.layout(centermaster_msg))
    elseif fallback then
      hl.dispatch(fallback)
    end
  end
end

-- movewindow is a no-op under a custom lua layout (the layout API exposes no
-- hook for it), so moving windows goes through messages centermaster
-- implements itself.
for key, dir in pairs({ H = "left", L = "right", K = "up", J = "down" }) do
  hl.bind(mainMod .. " + SHIFT + " .. key,
    per_layout("move" .. dir, hl.dsp.window.move({ direction = dir })))
end
hl.bind(mainMod .. " + SHIFT + Return", per_layout("swapmaster"))

-- Centermaster accordion: A toggles the column holding the focused window (both columns from
-- the master); the bracket keys target a side directly.
hl.bind(mainMod .. " + A", per_layout("toggleaccordion"))
hl.bind(mainMod .. " + SHIFT + A", per_layout("toggleaccordionboth"))
hl.bind(mainMod .. " + bracketleft",  per_layout("toggleaccordionleft"))
hl.bind(mainMod .. " + bracketright", per_layout("toggleaccordionright"))
hl.bind(mainMod .. " + CTRL + A",     per_layout("sendotherside"))
hl.bind(mainMod .. " + Z",            per_layout("togglefreeze"))
hl.bind(mainMod .. " + CTRL + SHIFT + L",
  per_layout("mfact+", hl.dsp.window.resize({ x = 40, y = 0 })))
hl.bind(mainMod .. " + CTRL + SHIFT + H",
  per_layout("mfact-", hl.dsp.window.resize({ x = -40, y = 0 })))

for key, delta in pairs({ k = { 0, -40 }, j = { 0, 40 } }) do
  hl.bind(mainMod .. " + CTRL + " .. key,
    hl.dsp.window.resize({ x = delta[1], y = delta[2] }), { repeating = true })
end

hl.bind(mainMod .. " + CTRL + H", hl.dsp.workspace.move({ monitor = "l" }))
hl.bind(mainMod .. " + CTRL + L", hl.dsp.workspace.move({ monitor = "r" }))

for i = 1, 10 do
  local key = i % 10
  hl.bind(mainMod .. " + " .. key,             workspace_or_app_window(i))
  hl.bind(mainMod .. " + SHIFT + " .. key,     hl.dsp.window.move({ workspace = i }))
end

hl.bind(mainMod .. " + mouse_down", hl.dsp.focus({ workspace = "e+1" }))
hl.bind(mainMod .. " + mouse_up",   hl.dsp.focus({ workspace = "e-1" }))

hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag(),   { mouse = true })
hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true })

hl.bind("SUPER + X",         hl.dsp.exec_cmd('grim -g "$(slurp)" - | wl-copy'))
hl.bind("SUPER + SHIFT + S", hl.dsp.exec_cmd('grim -g "$(slurp)" - | swappy -f -'))
hl.bind("SUPER + SHIFT + R", hl.dsp.exec_cmd("kooha"))

hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd("wpctl set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+"), { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"),      { locked = true, repeating = true })
hl.bind("XF86AudioMute",        hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"),     { locked = true, repeating = true })
hl.bind("XF86AudioMicMute",     hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle"),   { locked = true, repeating = true })
hl.bind("XF86MonBrightnessDown",hl.dsp.exec_cmd("brightnessctl s 10%-"),                           { locked = true, repeating = true })
hl.bind("XF86MonBrightnessUp",  hl.dsp.exec_cmd("brightnessctl s +10%"),                           { locked = true, repeating = true })

hl.bind("XF86AudioNext",  hl.dsp.exec_cmd("playerctl next"),       { locked = true })
hl.bind("XF86AudioPause", hl.dsp.exec_cmd("playerctl play-pause"), { locked = true })
hl.bind("XF86AudioPlay",  hl.dsp.exec_cmd("playerctl play-pause"), { locked = true })
hl.bind("XF86AudioPrev",  hl.dsp.exec_cmd("playerctl previous"),   { locked = true })

local hintsWindow = nil

local function close_pointer_hints()
  if not hintsWindow then return end
  hintsWindow = nil
  hl.exec_cmd("pkill -x wl-kbptr")
end

hl.on("window.active", function()
  local win = hl.get_active_window()
  if win and win.address ~= hintsWindow then close_pointer_hints() end
end)
hl.on("workspace.active", close_pointer_hints)

local function pointer_hints()
  local win = hl.get_active_window()
  if not win or win.class == "kitty" or not win.monitor then return end
  hintsWindow = win.address
  local area = string.format("%dx%d+%d+%d", win.size.x, win.size.y,
    win.at.x - win.monitor.x, win.at.y - win.monitor.y)
  hl.exec_cmd("pkill -x wl-kbptr; timeout 15 wl-kbptr -O " .. win.monitor.name .. " -r " .. area)
end

local function scroll_mode()
  local win = hl.get_active_window()
  if win then
    hl.dispatch(hl.dsp.cursor.move({
      x = win.at.x + math.floor(win.size.x / 2),
      y = win.at.y + math.floor(win.size.y / 2),
    }))
  end
  hl.dispatch(hl.dsp.submap("scroll"))
end

hl.define_submap("scroll", "reset", function()
  for key, delta in pairs({ j = "5 0", k = "-5 0", d = "30 0", u = "-30 0", h = "0 -5", l = "0 5" }) do
    hl.bind(key, hl.dsp.exec_cmd("wlrctl pointer scroll " .. delta), { repeating = true })
  end
  hl.bind("f", pointer_hints)
  hl.bind("escape", hl.dsp.submap("reset"))
  hl.bind("q", hl.dsp.submap("reset"))
end)

hl.bind(mainMod .. " + F",         pointer_hints)
hl.bind(mainMod .. " + SHIFT + F", scroll_mode)

hl.bind("switch:on:Lid Switch",  hl.dsp.exec_cmd("hyprctl keyword monitor eDP-1, disable"), { locked = true })
hl.bind("switch:off:Lid Switch", hl.dsp.exec_cmd("hyprctl keyword monitor eDP-1,preferred,0x0,1"), { locked = true })

hl.bind(mainMod .. " + SHIFT + O", chrome_profile(chromeOptitask))

--------------------------------
---- WINDOWS AND WORKSPACES ----
--------------------------------

hl.window_rule({
  name  = "suppress-maximize-events",
  match = { class = ".*" },
  suppress_event = "maximize",
})

hl.window_rule({
  name  = "fix-xwayland-drags",
  match = { class = "^$", title = "^$", xwayland = true },
  float      = true,
  fullscreen = false,
  no_focus   = true,
})

hl.window_rule({
  name  = "ulauncher-stay-focused",
  match = { class = "^(ulauncher)$" },
  stay_focused = true,
})

hl.window_rule({
  name  = "pf-menu-float",
  match = { class = "^(pf-menu)$" },
  float  = true,
  center = true,
})

hl.window_rule({
  name  = "file-dialog-float",
  match = { class = "^(xdg-desktop-portal-gtk)$" },
  float  = true,
  center = true,
  size   = "60% 65%",
})

-- Google Meet picture-in-picture. Chrome opens it as a floating window whose
-- title is "Meet - <name>" with no " - Google Chrome" suffix — a normal Chrome
-- window keeps that suffix, so float + the Meet prefix is what tells them apart.
hl.window_rule({
  name  = "meet-pip-corner",
  match = { class = "^(google-chrome)$", float = true, title = "^(Meet - .*)$" },
  size = "640 360",
  move = "100%-650 61",
  pin  = true,
})

-- WhatsApp call popup. The WhatsApp Web PWA opens the call in a second window
-- whose title ends in "WhatsApp call". It shares the main PWA window's class,
-- so the title is the only thing that separates them. Pin keeps it on top and
-- visible on every workspace.
hl.window_rule({
  name  = "whatsapp-call-corner",
  match = { class = "^(chrome-hnpfjngllnobngcgfapefoaidbinmjnm-Default)$", title = "^(.*WhatsApp call)$" },
  float = true,
  size  = "640 360",
  move  = "100%-650 61",
  pin   = true,
})

-------------------
---- AUTOSTART ----
-------------------

hl.on("hyprland.start", function()
  hl.exec_cmd("pidof hyprlock || hyprlock")
  hl.exec_cmd("hyprpaper")
  hl.exec_cmd("dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP")
  hl.exec_cmd("walker --gapplication-service")
  hl.exec_cmd("hypridle")
  hl.exec_cmd("vicinae server")
  hl.exec_cmd("~/scripts/notification-recorder.py")
  hl.exec_cmd("espanso daemon")
  hl.exec_cmd("~/scripts/clipcascade.sh")
  hl.exec_cmd("eww daemon")
  hl.exec_cmd("eww -c ~/.config/eww-overview daemon")
  hl.exec_cmd('gsettings set org.gnome.desktop.interface color-scheme "prefer-dark"')
end)
