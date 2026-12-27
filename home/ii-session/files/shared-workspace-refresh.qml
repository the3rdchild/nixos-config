
// Quickshell works out each screen's active workspace from events, but
// Hyprland sends none for a screen whose workspace is taken away or set from
// Lua, as sharing WS 1 does: the bar kept pointing at the old number. Ask
// Hyprland once the switch has settled.
Timer {
    id: monitorResync
    interval: 20
    onTriggered: Hyprland.refreshMonitors()
}
Connections {
    target: Hyprland
    enabled: WM.compositor === "hyprland"
    function onRawEvent(event) {
        if (/^(workspace|moveworkspace|destroyworkspace|activespecial|focusedmon)v2$/.test(event.name))
            monitorResync.restart();
    }
}
