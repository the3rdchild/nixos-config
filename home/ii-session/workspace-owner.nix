# ── Which screen owns a workspace, in the bar.
#
# With two screens, the pill under each occupied workspace number is tinted
# by the screen that workspace is on: one colour for the laptop panel, the
# opposite hue for an external one. Neighbours only merge into one pill when
# they are on the same screen. The active workspace keeps the accent circle,
# which is drawn above the pill. With one screen the bar looks as upstream's.
#
# Only the "default" workspace style (Workspaces.qml) is covered, not the
# ones in WorkspacesAlt.qml.
{ pkgs, ... }: let
  props = pkgs.writeText "ii-workspace-owner-props.qml" (builtins.readFile ./files/workspace-owner-props.qml);
  strips = pkgs.writeText "ii-workspace-owner-strips.qml" (builtins.readFile ./files/workspace-owner-strips.qml);
in {
  patch = ''
    W=$qs/modules/ii/bar/Workspaces.qml
    insert_after $W '    property real specialTextSize: workspaceButtonWidth * 0.5' ${props} '    '
    insert_after $W '            id: occupiedIndicatorsBg' ${strips} '            '
    substituteInPlace $W \
      --replace-fail 'import Quickshell
    ' 'import Quickshell
    import Quickshell.Hyprland
    ' \
      --replace-fail 'color: ColorUtils.transparentize(Appearance.m3colors.m3secondaryContainer, 0.4)
                visible: false' 'color: "transparent"
                visible: false' \
      --replace-fail '(wsId - 1) != wsModel.fakeWorkspace' '(wsId - 1) != wsModel.fakeWorkspace && root.sameOwner(wsId, wsId - 1)' \
      --replace-fail '(wsId + 1) != wsModel.fakeWorkspace' '(wsId + 1) != wsModel.fakeWorkspace && root.sameOwner(wsId, wsId + 1)'
  '';
}
