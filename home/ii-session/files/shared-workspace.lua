-- Workspace 1 on both screens. What it does and why: ../shared-workspace.nix.

local SOURCE_WS = 1
local PANEL = "eDP-1"
local TITLE = "ii-shared-workspace"
local WINDOW = "title:^" .. TITLE .. "$"
local SPECIAL = "special:sharedws"

local function read_lid()
    local f = io.open("/proc/acpi/button/lid/LID0/state", "r")
    if not f then return false end
    local state = f:read("*a")
    f:close()
    return state:find("closed") ~= nil
end

local lid_closed = read_lid()
local shared = false   -- the copy was called for at the last look
local starting = false -- wl-mirror launched, its window not open yet
local lent = false     -- a lid close moved WS 1 to the external screen
local under = nil      -- what the external screen had when it was handed WS 1

local function screens()
    local panel, external
    for _, m in ipairs(hl.get_monitors()) do
        if m.name == PANEL then
            panel = m
        elseif not external and not m.is_mirror then
            external = m
        end
    end
    return panel, external
end

local function showing(m, id)
    return m.active_workspace ~= nil and m.active_workspace.id == id
end

local function copy_is_up(m)
    local special = m.active_special_workspace
    return special ~= nil and special.name == SPECIAL
end

-- ── WS 1 changes screens without animation.
--
-- The picture on the external screen is the same before and after, so anything
-- that slides or fades there only shows the seam. The panel leaving WS 1 keeps
-- its slide.
-- animations.enabled is no use: it is read on every frame, so switching it off
-- would cut the panel's slide short as well.
local function animation_with(leaf, changes)
    local spec = animation_specs[leaf] -- recorded in hyprland.lua
    if not spec then return end
    local new = {}
    for k, v in pairs(spec) do new[k] = v end
    for k, v in pairs(changes) do new[k] = v end
    set_animation(new)
end

-- The slide's distance is worked out at the switch itself.
local function without_slide(fn)
    animation_with("workspaces", { style = "slide 0%" })
    fn()
    animation_with("workspaces", {})
end

local SIGCONT, SIGSTOP = 18, 19
local function signal_copy(signal)
    if hl.get_window(WINDOW) then
        hl.dispatch(hl.dsp.window.signal({ signal = signal, window = WINDOW }))
    end
end

-- The special workspace's fade is not, so its leaf stays off for a few frames.
local function set_copy_up(external, up)
    local leaves = { "specialWorkspaceIn", "specialWorkspaceOut" }
    for _, leaf in ipairs(leaves) do animation_with(leaf, { enabled = false }) end
    -- Stopped while it goes, or it draws one more frame, of the workspace the
    -- panel went to, and that is what would show first the next time.
    if up then
        signal_copy(SIGCONT)
    else
        signal_copy(SIGSTOP)
        hl.timer(function() signal_copy(SIGCONT) end, { timeout = 150, type = "oneshot" })
    end
    external:set_special_workspace(up and hl.get_workspace(SPECIAL) or nil)
    hl.timer(function()
        for _, leaf in ipairs(leaves) do animation_with(leaf, {}) end
    end, { timeout = 60, type = "oneshot" })
end

-- Windows would fly from one screen to the other.
local function hold_windows_still()
    if not hl.get_workspace(SOURCE_WS) then return end
    for _, w in ipairs(hl.get_workspace_windows(SOURCE_WS)) do
        local window = "address:" .. w.address
        hl.dispatch(hl.dsp.window.set_prop({ prop = "no_anim", value = "1", window = window }))
        hl.timer(function()
            if hl.get_window(window) then
                hl.dispatch(hl.dsp.window.set_prop({ prop = "no_anim", value = "unset", window = window }))
            end
        end, { timeout = 100, type = "oneshot" })
    end
end

local function copy_wanted()
    local panel, external = screens()
    return panel ~= nil and external ~= nil and not lid_closed and showing(panel, SOURCE_WS)
end

local function remove_copy()
    if hl.get_window(WINDOW) then
        hl.dispatch(hl.dsp.window.close({ window = WINDOW }))
    end
end

local function put_up_copy()
    local panel, external = screens()
    if not (panel and external) then return end
    if not hl.get_window(WINDOW) then
        if starting then return end
        starting = true
        -- If wl-mirror dies before opening a window, the next try must run it again.
        hl.timer(function() starting = false end, { timeout = 3000, type = "oneshot" })
        hl.exec_cmd("@wlMirror@ --title " .. TITLE .. " " .. panel.name)
        return -- window.open comes back here
    end
    if not copy_is_up(external) then
        set_copy_up(external, true)
    end
    hl.dispatch(hl.dsp.window.fullscreen({ mode = "fullscreen", action = "set", window = WINDOW }))
end

-- Acts on changes only: an external screen that has switched away from the copy
-- stays away until the panel comes back to WS 1 or SUPER+1 is pressed.
local function sync()
    local wanted = copy_wanted()
    if shared and not wanted and not lid_closed then
        -- The panel left WS 1 with the copy up: the external screen keeps WS 1,
        -- now the real one. set_workspace creates WS 1 again if it was empty and
        -- went away.
        local panel, external = screens()
        if panel and external and (starting or copy_is_up(external)) then
            under = external.active_workspace and external.active_workspace.id
            hold_windows_still()
            without_slide(function() external:set_workspace(SOURCE_WS) end)
        end
    end
    if not wanted then
        -- Hidden, not closed: it captures nothing meanwhile, and the next SUPER+1
        -- has a picture to show at once.
        local panel, external = screens()
        if lid_closed or not (panel and external) then
            remove_copy()
        elseif copy_is_up(external) then
            set_copy_up(external, false)
        end
    elseif not shared then
        put_up_copy()
    end
    shared = wanted
end

local function sync_after(ms)
    hl.timer(sync, { timeout = ms, type = "oneshot" })
end

-- Shows WS 1 itself on `target`, wherever it was.
local function bring(target)
    hl.dispatch(hl.dsp.focus({ monitor = target.name }))
    hl.dispatch(hl.dsp.focus({ workspace = SOURCE_WS }))
    local ws = hl.get_workspace(SOURCE_WS)
    if ws and ws.monitor and ws.monitor.name ~= target.name then
        hl.dispatch(hl.dsp.workspace.move({ workspace = SOURCE_WS, monitor = target.name }))
        hl.dispatch(hl.dsp.focus({ workspace = SOURCE_WS }))
    end
end

-- Taking WS 1 off the external screen makes Hyprland pick some workspace for it,
-- often a new empty one, whose number the panel could then no longer open. Give
-- it back the one it had, unless the panel has taken that since.
local function restore_under()
    local _, external = screens()
    local ws = under and hl.get_workspace(under)
    if under and external and (not ws or (ws.monitor and ws.monitor.name == external.name)) then
        external:set_workspace(under)
    end
    under = nil
end

-- SUPER+number (global: keybinds.lua calls it).
function focus_workspace(id)
    local panel, external = screens()
    if id ~= SOURCE_WS or not (panel and external) then
        hl.dispatch(hl.dsp.focus({ workspace = id }))
        sync() -- now rather than on the event, so the copy never shows `id`
        return
    end
    if lid_closed then
        bring(external)
        return
    end
    local taken = showing(external, SOURCE_WS)
    if taken then
        hold_windows_still()
        hl.dispatch(hl.dsp.focus({ monitor = panel.name }))
        -- The panel too: its slide would show on the copy, on a screen that had
        -- WS 1 already.
        without_slide(function()
            panel:set_workspace(SOURCE_WS)
            restore_under()
        end)
    else
        bring(panel)
    end
    put_up_copy()
    shared = true
end

hl.workspace_rule({ workspace = tostring(SOURCE_WS), monitor = PANEL, default = true })

hl.window_rule({
    name = "shared-workspace-copy",
    match = { title = "^" .. TITLE .. "$" },
    workspace = SPECIAL .. " silent",
    no_initial_focus = true,
    no_focus = true, -- typing keeps going to WS 1 with the pointer over the copy
    no_dim = true,   -- never focused, so dim_inactive would always apply
    no_anim = true,
})

hl.on("window.open", function(w)
    if w.title ~= TITLE then return end
    starting = false
    if copy_wanted() then put_up_copy() end
end)

-- Closing the copy makes Hyprland focus the screen it was on. Put the focus, and
-- the pointer that follows it, back where they were.
local focused_before
hl.on("window.close", function(w)
    if w.title ~= TITLE then return end
    local m = hl.get_active_monitor()
    focused_before = m and m.name
end)
hl.on("window.destroy", function(w)
    if w.title ~= TITLE or not focused_before then return end
    local now = hl.get_active_monitor()
    if now and now.name ~= focused_before and hl.get_monitor(focused_before) then
        local cursor = hl.get_cursor_pos()
        hl.dispatch(hl.dsp.focus({ monitor = focused_before }))
        if cursor then
            hl.dispatch(hl.dsp.cursor.move({ x = cursor.x, y = cursor.y }))
        end
    end
    focused_before = nil
end)

hl.on("workspace.active", function() sync_after(1) sync_after(50) end)
hl.on("workspace.move_to_monitor", function() sync_after(50) end)
hl.on("monitor.added", function() sync_after(1000) end)

-- At once, not deferred: the copy would otherwise land on the panel and mirror
-- itself.
hl.on("monitor.removed", function()
    remove_copy()
    shared = false
    sync_after(1000)
end)

-- A closed lid turns the panel off (../display-power.nix), and a copy of a dark
-- panel is no use: WS 1 itself goes to the screen that was showing the copy.
hl.bind("switch:on:Lid Switch", function()
    lid_closed = true
    local panel, external = screens()
    local lend = panel and external and showing(panel, SOURCE_WS) and copy_is_up(external)
    remove_copy()
    shared = false
    if lend then
        bring(external)
        lent = true
    end
end, { locked = true })

hl.bind("switch:off:Lid Switch", function()
    lid_closed = false
    local panel, external = screens()
    if lent and panel and external and showing(external, SOURCE_WS) then
        bring(panel)
    end
    lent = false
    sync_after(50)
end, { locked = true })

-- A config reload rebuilds this state; a copy already running is left alone.
hl.timer(function()
    if hl.get_window(WINDOW) then shared = true end
    signal_copy(SIGCONT) -- in case the reload swallowed the timer that does it
    sync()
end, { timeout = 1000, type = "oneshot" })
