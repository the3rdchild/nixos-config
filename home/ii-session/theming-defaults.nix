# ── Icon theme and Konsole stay as they are until asked.
#
# end4-pC's icon theme manager applies its own choice (Tela, or a recoloured
# copy of what it finds) at every shell start and wallpaper change, over the
# icon theme that ../themes.nix sets. Only the automatic runs go: picking an
# icon theme in Settings still applies it.
#
# Its Konsole lock is on by default and stops Konsole following the wallpaper.
# Off by default here. Its script also read "off" as "on", since jq's `//`
# replaces false as well as null.
{ ... }: {
  patch = ''
    substituteInPlace $qs/services/SystemAppearance.qml \
      --replace-fail '        root.refresh()
            root.applyIconScheme()' '        root.refresh()'
    substituteInPlace $qs/scripts/colors/switchwall.sh \
      --replace-fail 'update_icon_scheme() {' 'update_icon_scheme() {
        return 0 # ../themes.nix owns the icon theme' \
      --replace-fail 'apply_icon_override_safety_net() {' 'apply_icon_override_safety_net() {
        return 0' \
      --replace-fail 'lock_konsole="true"' 'lock_konsole="false"' \
      --replace-fail 'lockKonsoleColors // "true"' 'lockKonsoleColors // "false"'
    substituteInPlace $qs/modules/common/Config.qml \
      --replace-fail 'property bool lockKonsoleColors: true' 'property bool lockKonsoleColors: false'
  '';
}
