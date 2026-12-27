
// Which screen each workspace is on: id -> "laptop" | "external".
// Empty with a single screen, where there is nothing to tell apart.
readonly property var workspaceOwners: {
    const owners = {};
    if (WM.compositor !== "hyprland" || Quickshell.screens.length < 2)
        return owners;
    for (const ws of Hyprland.workspaces.values) {
        const output = ws?.monitor?.name ?? "";
        if (output !== "")
            owners[ws.id] = /^(eDP|LVDS|DSI)-/.test(output) ? "laptop" : "external";
    }
    return owners;
}
function sameOwner(a, b) {
    return root.workspaceOwners[a] === root.workspaceOwners[b];
}
// Both hues come from the accent, the external screen's opposite to the
// laptop's, so they stay apart on any wallpaper (also a grey one, which has
// no hue: -1).
readonly property real ownerHue: Appearance.m3colors.m3primary.hslHue < 0 ? 0.6 : Appearance.m3colors.m3primary.hslHue
readonly property real ownerLightness: Appearance.m3colors.darkmode ? 0.28 : 0.82
function ownerColor(wsId) {
    const owner = root.workspaceOwners[wsId];
    if (owner === undefined)
        return ColorUtils.transparentize(Appearance.m3colors.m3secondaryContainer, 0.4);
    return Qt.hsla(owner === "laptop" ? root.ownerHue : (root.ownerHue + 0.5) % 1, 0.6, root.ownerLightness, 1);
}
