# ── Keybinds changed or added on top of upstream's keybinds.lua.
#
# Hyprland fires every bind that matches, so a changed key is always a
# replacement of upstream's line, never an extra bind beside it.
{ pkgs, lib, fill, ... }: rec {
  # SUPER+SHIFT+B → pwvucontrol, as a show/hide toggle.
  #
  # pwvucontrol is GTK4 without single-instance handling, so a plain
  # `exec_cmd pwvucontrol` bind stacks a fresh window on every press. This
  # does the three-state toggle instead: launch if absent, focus if open but
  # unfocused, close if it is the active window.
  #
  # The class is matched case-insensitively on the substring rather than
  # pinned to the literal `com.saivert.pwvucontrol` app-id, so the bind keeps
  # working if upstream renames it.
  volumeControlToggle = pkgs.writeShellScriptBin "volume-control-toggle" ''
    jq=${pkgs.jq}/bin/jq
    addr=$(hyprctl clients -j | $jq -r 'first(.[] | select(.class | test("pwvucontrol"; "i")) | .address) // empty')

    if [ -z "$addr" ]; then
      exec ${pkgs.pwvucontrol}/bin/pwvucontrol
    elif [ "$addr" = "$(hyprctl activewindow -j | $jq -r '.address // empty')" ]; then
      hyprctl dispatch closewindow "address:$addr"
    else
      hyprctl dispatch focuswindow "address:$addr"
    fi
  '';

  # SUPER+SHIFT+Q (hold): close every window, one at a time.
  #
  # Current workspace first, then 1, 2, 3, … and the special workspaces last,
  # switching to each so both the workspace slide and each window's popin-out
  # animation are visible. Releasing Q (with SUPER+SHIFT still down) or SUPER
  # stops it where it is; letting go of SHIFT alone does not.
  #
  # Press and release are two separate exec_cmds, so nothing orders them: on a
  # quick tap the release can land before this script has even started. The
  # keybind therefore hands both halves the same per-press token, and "stop"
  # just drops a file named after it — whichever side runs first, the start
  # side sees it. The 300ms grace before the first close is what makes a tap a
  # no-op rather than "closes one window".
  #
  # Each window gets the same polite close as SUPER+Q; one that is still there
  # 1.5s later (an unsaved-changes prompt, a hung app) is force-killed —
  # Hyprland's kill dispatcher first, then SIGKILL on its pid as a backstop.
  closeSequential = pkgs.writeShellScript "ii-close-sequential" (fill ./files/close-sequential.sh {
    path = lib.makeBinPath [ pkgs.hyprland pkgs.jq pkgs.libnotify pkgs.coreutils pkgs.findutils pkgs.util-linux ];
  });

  patch = ''
    # A SUPER tap opens the search through the shell's global shortcut, not
    # through upstream's `qs ipc call search toggle` on release: only the
    # shortcut can be cancelled by the interrupt at the end of this patch,
    # which also covers SUPER+scroll, SUPER+buttons and unbound keys.
    substituteInPlace $out/.config/hypr/hyprland/keybinds.lua \
      --replace-fail 'local searchToggle = hl.dsp.exec_cmd(qsIpcCall .. " search toggle || pkill fuzzel || fuzzel")
    hl.bind("SUPER + SUPER_L", searchToggle,
        { release = true, description = "Shell: Toggle search" })
    hl.bind("SUPER + SUPER_R", searchToggle, { release = true })' \
    'hl.bind("SUPER + SUPER_L", hl.dsp.global("quickshell:searchToggleRelease"), { description = "Shell: Toggle search" })
    hl.bind("SUPER + SUPER_R", hl.dsp.global("quickshell:searchToggleRelease"))
    hl.bind("SUPER + SUPER_L", hl.dsp.exec_cmd(qsIsAlive .. " || pkill fuzzel || fuzzel"))
    hl.bind("SUPER + SUPER_R", hl.dsp.exec_cmd(qsIsAlive .. " || pkill fuzzel || fuzzel"))'

    # ── SUPER+I opens Settings in whichever shell is running.
    #
    # end4-pC's Settings is an overlay panel reached over IPC
    # (modules/ii/settings/Settings.qml:170); its README asks for SUPER+Escape.
    # SUPER+I is used instead because ii already binds it to "App: Settings
    # app" (keybinds.lua:354) and that binding is dead under end4-pC — its
    # first candidate is `qs -p .../$qsConfig/settings.qml`, a file end4-pC
    # doesn't have, so it falls through to systemsettings.
    #
    # Both lines are needed and both have to be inert in the other shell: the
    # global is a no-op under ii (no such IPC handler there), and the exec is
    # guarded on the settings.qml that only ii ships. Exactly one thing
    # happens either way.
    #
    # SUPER+ALT+S was the first idea and is not free — keybinds.lua:241 uses it
    # for "Window: Send to scratchpad".
    sed -i 's|^hl.bind("SUPER + I", hl.dsp.exec_cmd(settingsApp), { description = "App: Settings app" })$|hl.bind("SUPER + I", hl.dsp.global("quickshell:settingsToggle"), { description = "App: Settings" })\nhl.bind("SUPER + I", hl.dsp.exec_cmd("[ -f $HOME/.config/quickshell/$qsConfig/settings.qml ] \&\& " .. settingsApp))|' \
      $out/.config/hypr/hyprland/keybinds.lua
    grep -q 'quickshell:settingsToggle' $out/.config/hypr/hyprland/keybinds.lua

    # ── SUPER+W is unbound.
    #
    # Upstream opens the browser on it; asked to have it removed outright
    # rather than moved. Checked before and after so an upstream rewording
    # fails the build instead of leaving the bind silently in place.
    grep -q '^hl.bind("SUPER + W", hl.dsp.exec_cmd(browser),' $out/.config/hypr/hyprland/keybinds.lua
    sed -i '/^hl.bind("SUPER + W", hl.dsp.exec_cmd(browser),/d' \
      $out/.config/hypr/hyprland/keybinds.lua
    [ "$(grep -c '"SUPER + W"' $out/.config/hypr/hyprland/keybinds.lua)" = "0" ] || exit 1

    # ── SUPER+SHIFT+B: the volume window (see volumeControlToggle).
    #
    # Not SUPER+B, which is upstream's second key for the left sidebar.
    # SUPER+SHIFT+B was upstream's "Media: Previous track"
    # (keybinds.lua:135-136), and that is the one thing this costs:
    # previous-track keeps XF86AudioPrev (:132, the media key on the external
    # keyboard, which presents a Consumer Control device) and
    # SUPER+SHIFT+ALT+mouse:275 (:133). Next/play-pause are untouched.
    #
    # sed with N rather than --replace-fail, because this bind spans two lines
    # and a multi-line anchor would need its continuation line's indentation
    # spelled exactly. N pulls the options line into the pattern space and
    # both become one line. Counted before and after: the anchor is unique,
    # and so is the description it carries.
    before=$(grep -c 'hl.bind("SUPER + SHIFT + B", hl.dsp.exec_cmd("playerctl previous"),' \
      $out/.config/hypr/hyprland/keybinds.lua)
    [ "$before" = "1" ] || { echo "SUPER+SHIFT+B: expected 1 anchor, found $before" >&2; exit 1; }
    sed -i '/^hl.bind("SUPER + SHIFT + B", hl.dsp.exec_cmd("playerctl previous"),$/{N;s|.*|hl.bind("SUPER + SHIFT + B", hl.dsp.exec_cmd("volume-control-toggle"), { description = "App: Volume control" })|}' \
      $out/.config/hypr/hyprland/keybinds.lua
    grep -q 'hl.bind("SUPER + SHIFT + B", hl.dsp.exec_cmd("volume-control-toggle")' \
      $out/.config/hypr/hyprland/keybinds.lua
    [ "$(grep -c 'Media: Previous track' $out/.config/hypr/hyprland/keybinds.lua)" = "0" ] || exit 1
    # The left sidebar keeps all three of upstream's keys (SUPER+A, +B, +O);
    # nothing here touches them.
    [ "$(grep -c 'quickshell:sidebarLeftToggle"' $out/.config/hypr/hyprland/keybinds.lua)" = "3" ] || exit 1

    # ── SUPER+A and SUPER+C are unbound; SUPER+P opens nwg-displays.
    #
    # SUPER+A was one of the left sidebar's three keys (+B and +O remain);
    # SUPER+C was "App: Code editor"; SUPER+P was "Window: Pin", now replaced
    # by the display settings arranger (nwg-displays, from ../packages.nix).
    # SUPER+ALT+A (detached sidebar), SUPER+SHIFT+A and SUPER+SHIFT+C are
    # different chords and are untouched. Each anchor is checked before and
    # after so an upstream rewording fails the build.
    for anchor in \
      'hl.bind("SUPER + A", hl.dsp.global("quickshell:sidebarLeftToggle"),' \
      'hl.bind("SUPER + C", hl.dsp.exec_cmd(codeEditor),' \
      'hl.bind("SUPER + P", hl.dsp.window.pin(),'; do
      [ "$(grep -cF "$anchor" $out/.config/hypr/hyprland/keybinds.lua)" = "1" ] || { echo "missing anchor: $anchor" >&2; exit 1; }
    done
    sed -i '/^hl.bind("SUPER + A", hl.dsp.global("quickshell:sidebarLeftToggle"),/d' \
      $out/.config/hypr/hyprland/keybinds.lua
    sed -i '/^hl.bind("SUPER + C", hl.dsp.exec_cmd(codeEditor),/d' \
      $out/.config/hypr/hyprland/keybinds.lua
    sed -i 's|^hl.bind("SUPER + P", hl.dsp.window.pin(), { description = "Window: Pin" })$|hl.bind("SUPER + P", hl.dsp.exec_cmd("nwg-displays"), { description = "App: Display settings" })|' \
      $out/.config/hypr/hyprland/keybinds.lua
    [ "$(grep -c '"SUPER + A"' $out/.config/hypr/hyprland/keybinds.lua)" = "0" ] || exit 1
    [ "$(grep -c '"SUPER + C"' $out/.config/hypr/hyprland/keybinds.lua)" = "0" ] || exit 1
    [ "$(grep -c 'hl.bind("SUPER + P", hl.dsp.exec_cmd("nwg-displays")' $out/.config/hypr/hyprland/keybinds.lua)" = "1" ] || exit 1
    [ "$(grep -c 'quickshell:sidebarLeftToggle"' $out/.config/hypr/hyprland/keybinds.lua)" = "2" ] || exit 1

    # ── New binds: apps on SUPER+SHIFT+Z/V/O, and SUPER+SHIFT+Q held.
    #
    # Appended rather than substituted: these replace nothing, and
    # keybinds.lua is a flat list of top-level statements, so the end of the
    # file is as good a place as any and reads as ours rather than upstream's.
    #
    # `code`, not `uwsm app -- code`: this session is deliberately not uwsm
    # (../../modules/ii-session.nix says why), so there is no uwsm session for
    # `uwsm app` to attach to. The cost is real and worth naming:
    # ../app-limits.nix caps VS Code through the app-Hyprland-code-<hex>.scope
    # that `uwsm app` creates, so VS Code runs uncapped here. Zen is
    # unaffected — flatpak makes its own transient scope, which is what that
    # file's drop-in actually targets.
    cat >> $out/.config/hypr/hyprland/keybinds.lua <<'IIBINDS'

    --# Apps, aligned with the caelestia session
    hl.bind("SUPER + SHIFT + Z", hl.dsp.exec_cmd("flatpak run app.zen_browser.zen"), { description = "App: Zen browser" })
    hl.bind("SUPER + SHIFT + V", hl.dsp.exec_cmd("code"), { description = "App: VS Code" })
    hl.bind("SUPER + SHIFT + O", hl.dsp.exec_cmd("obsidian"), { description = "App: Obsidian" })

    --# Sonora (local-web-player) transport, from anywhere: CTRL+ALT+ [ ] \
    --# back / play-pause / next.
    --#
    --# `-p sonora` names Sonora's own MPRIS player (lib/mpris/mpris.js in that
    --# project) instead of whichever player playerctl considers current. Zen
    --# exposes a single MPRIS player for all its tabs, and a video tab (Miruro)
    --# can hold it - a bare `playerctl previous` would then skip the anime, not
    --# the song. Nothing happens when Sonora isn't on the bus (no tab with a
    --# track loaded). The plain XF86Audio* media keys are untouched and keep
    --# going to the most recently active player.
    --#
    --# Free on CTRL+ALT: upstream's bracket/backslash binds all sit on SUPER
    --# or SUPER+CTRL (keybinds.lua:163, :299).
    hl.bind("CTRL + ALT + BracketLeft", hl.dsp.exec_cmd("playerctl -p sonora previous"), { description = "Sonora: Previous track" })
    hl.bind("CTRL + ALT + BracketRight", hl.dsp.exec_cmd("playerctl -p sonora play-pause"), { description = "Sonora: Play/pause" })
    hl.bind("CTRL + ALT + Backslash", hl.dsp.exec_cmd("playerctl -p sonora next"), { description = "Sonora: Next track" })

    --# Close every window one by one while held; letting go of any key stops it
    local closeSeqToken = nil
    local function closeSeqStop()
        if closeSeqToken then
            hl.dispatch(hl.dsp.exec_cmd("${closeSequential} stop " .. closeSeqToken))
            closeSeqToken = nil
        end
    end
    hl.bind("SUPER + SHIFT + Q", function()
        closeSeqStop()
        closeSeqToken = os.time() .. "-" .. math.random(1, 1000000000)
        hl.dispatch(hl.dsp.exec_cmd("${closeSequential} start " .. closeSeqToken))
    end, { description = "Window: Close all, one by one (hold)" })
    hl.bind("SUPER + SHIFT + Q", closeSeqStop, { release = true })
    --# Not bare Q or SHIFT_*: a release bind on a plain key swallows its press
    --# even with transparent, so q stopped typing. SUPER_* already carry the same
    --# kind of bind upstream (workspaceNumber, top of this file) without harm.
    for _, key in ipairs({ "SUPER_L", "SUPER_R" }) do
        hl.bind(key, closeSeqStop, { release = true, ignore_mods = true, transparent = true })
    end

    --# SUPER as a chord must not also count as a SUPER tap.
    --#
    --# searchToggleRelease (top of this file) toggles the search/overview when
    --# SUPER is released, but quickshell's GlobalShortcut.onReleased fires
    --# whatever else was pressed in between, so SUPER+2 switched workspace and
    --# then opened the overview on release. Upstream used to stop that with a
    --# `catchall` bind in a submap that sent searchToggleReleaseInterrupt, and
    --# lost it in the port to Lua (its commented-out attempt says it could not
    --# get catchall to work with SUPER). Same interrupt here, sent from the key
    --# event stream instead: any key pressed while SUPER_L/SUPER_R is down
    --# cancels the pending tap, and the shell's own onReleased then swallows it.
    --# A listener, not a bind, so it consumes nothing and shadows nothing.
    --#
    --# 133/134 are xkb keycodes (evdev 125/126 + 8) for Super_L/Super_R; the
    --# event is (keycode, time_ms, state) with state 1 = down, 0 = up.
    --# Ctrl pressed before SUPER needs nothing: "SUPER + SUPER_L" wants SUPER as
    --# the exact modifier set, so that chord never matched the tap bind.
    local superKeys = { [133] = true, [134] = true }
    local superHeld = {}
    hl.on("input.keyboard.key", function(keycode, _, state)
        if superKeys[keycode] then
            superHeld[keycode] = (state == 1) or nil
        elseif state == 1 and next(superHeld) then
            hl.dispatch(hl.dsp.global("quickshell:searchToggleReleaseInterrupt"))
        end
    end)

    --# The same for the mouse, which the key event does not see: SUPER+scroll
    --# (workspace switch) and SUPER+buttons. non_consuming so the existing
    --# SUPER+mouse drag/resize/scratchpad/scroll binds still get the event.
    for _, button in ipairs({ "mouse:272", "mouse:273", "mouse:274", "mouse:275",
                              "mouse:276", "mouse:277", "mouse_up", "mouse_down" }) do
        hl.bind("SUPER + " .. button, hl.dsp.global("quickshell:searchToggleReleaseInterrupt"),
            { non_consuming = true })
    end
    IIBINDS
  '';
}
