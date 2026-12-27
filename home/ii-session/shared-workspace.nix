# ── Workspace 1 is the same on both screens.
#
# WS 1 lives on the laptop panel; while the panel shows it, the external screen
# shows a live copy. Every other workspace behaves as before: it belongs to the
# screen that uses it.
#
#   SUPER+1, from either screen   panel focused on WS 1, external shows the copy
#   external switches workspace   panel stays on WS 1
#   panel leaves WS 1             external gets back what it had
#   lid closed                    WS 1 itself moves to the external screen
#   external unplugged            WS 1 is an ordinary workspace
#
# The copy is view only: click and type on the panel.
#
# A wl-mirror window rather than Hyprland's `mirror =`: that one mirrors a whole
# output whatever it shows, so it would have to be switched on and off with
# every workspace change, and switching it off is what ./output-heal.nix exists
# to clean up after.
{ pkgs, lib, fill, ... }: rec {
  # Without this the copy comes up black: see the patch's header.
  wlMirror = pkgs.wl-mirror.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./files/wl-mirror-first-commit.patch ];
  });

  sharedWorkspaceLua = pkgs.writeText "ii-shared-workspace.lua" (fill ./files/shared-workspace.lua {
    wlMirror = "${wlMirror}/bin/wl-mirror";
  });

  patch = ''
    cp ${sharedWorkspaceLua} $out/.config/hypr/hyprland/shared-workspace.lua

    grep -q '^require("hyprland.keybinds")$' $out/.config/hypr/hyprland.lua
    sed -i '/^require("hyprland.keybinds")$/a require("hyprland.shared-workspace")' \
      $out/.config/hypr/hyprland.lua
    grep -q '^require("hyprland.shared-workspace")$' $out/.config/hypr/hyprland.lua

    # SUPER+number is bound three times over (digit, keycode, keypad).
    plain='hl.dispatch(hl.dsp.focus({ workspace = workspace_in_group(i) }))'
    [ "$(grep -cF "$plain" $out/.config/hypr/hyprland/keybinds.lua)" = "3" ] || {
      echo "keybinds.lua: expected three SUPER+number focus lines" >&2
      exit 1
    }
    sed -i 's|hl.dispatch(hl.dsp.focus({ workspace = workspace_in_group(i) }))|focus_workspace(workspace_in_group(i))|' \
      $out/.config/hypr/hyprland/keybinds.lua
    [ "$(grep -cF 'focus_workspace(workspace_in_group(i))' $out/.config/hypr/hyprland/keybinds.lua)" = "3" ] || exit 1
  '';
}
