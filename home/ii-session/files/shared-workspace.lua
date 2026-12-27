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
        external:set_special_workspace(hl.get_workspace(SPECIAL))
    end
    hl.dispatch(hl.dsp.window.fullscreen({ mode = "fullscreen", action = "set", window = WINDOW }))
end

-- Acts on changes only: an external screen that has switched away from the copy
-- stays away until the panel comes back to WS 1 or SUPER+1 is pressed.
local function sync()
    local wanted = copy_wanted()
    if not wanted then
        remove_copy()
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

-- SUPER+number (global: keybinds.lua calls it).
function focus_workspace(id)
    local panel, external = screens()
    if id ~= SOURCE_WS or not (panel and external) then
        hl.dispatch(hl.dsp.focus({ workspace = id }))
        return
    end
    if lid_closed then
        bring(external)
        return
    end
    bring(panel)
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
})

hl.on("window.open", function(w)
    if w.title ~= TITLE then return end
    starting = false
    if copy_wanted() then put_up_copy() else remove_copy() end
end)

hl.on("workspace.active", function() sync_after(50) end)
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
    sync()
end, { timeout = 1000, type = "oneshot" })
