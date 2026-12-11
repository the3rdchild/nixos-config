{ inputs, pkgs, ... }:
{
  programs.fish.enable = true;
  programs.hyprland = {
    enable = true;
    package = pkgs.hyprland;

    # Off since the caelestia session was dropped: that session was the only
    # thing that needed graphical-session.target, and the illogical-impulse
    # session deliberately does not run under UWSM (./ii-session.nix says
    # why). All this turns off is programs.uwsm — the uwsm binary and its user
    # units.
    #
    # It does NOT remove the "Hyprland (uwsm-managed)" entry from the greeter,
    # which is the thing worth knowing here: that entry ships inside the
    # Hyprland package and its TryExec is an absolute store path, so it stays
    # listed and resolvable regardless. ./ii-session.nix filters it out of
    # services.displayManager.sessionPackages instead — see the comment there.
    #
    # What this costs, stated plainly: the `uwsm app` transient scopes are
    # gone, so the VS Code memory cap in ../home/app-limits.nix has nothing to
    # attach to. That cap was already inert in this session for the same
    # reason, so nothing that worked today stops working — but putting the
    # session under UWSM is what would bring it back. See docs/uwsm-migration.md.
    withUWSM = false;
  };

  # Feral GameMode — used by Heroic Games Launcher and ProtonPlus (e.g. STRINOVA)
  # via `gamemoderun %command%`. Provides CPU/governor optimizations, GPU
  # performance mode, and D-Bus notifications while a game is running.
  programs.gamemode.enable = true;
  programs.steam.enable = true;
  programs.kdeconnect.enable = true;

  environment.systemPackages = with pkgs; [
    kitty
    git
    fastfetch
    microsoft-edge
    nodejs_22
    obsidian
    # wireguard-ui removed — was a server-side peer manager (overkill for one
    # client tunnel) and its db/ under /etc/wireguard conflicted with wg-quick.
    # The tunnel is now a plain NetworkManager connection, brought up with
    # `nmcli connection up wg0` (this used to name the Plasma network applet
    # as the other option — that plasmoid never ran under Hyprland, and
    # plasma6 is gone from ./service.nix now anyway).
    wireguard-tools # keeps the `wg` CLI for inspecting NM-managed tunnels
    qdirstat

    # Kept deliberately after plasma6 was removed from ./service.nix — this is
    # the file manager the session opens for SUPER+E and for every "show in
    # folder" action that goes through org.freedesktop.FileManager1.
    # It stands alone fine: its own closure already carries breeze-icons,
    # kiconthemes, kio-extras and qtsvg, so no Plasma session is involved.
    kdePackages.dolphin
    obs-studio
    # VS Code's agent host runs the bundled Copilot runtime
    # (resources/app/node_modules.asar.unpacked/@github/copilot-sdk-*/…/
    # copilot-runtime). nixpkgs patchelf's it onto the Nix glibc with a fixed
    # RUNPATH, so nix-ld (and with it NIX_LD_LIBRARY_PATH) never applies, and
    # NixOS has no /etc/ld.so.cache. The tiny copilot-runtime executable
    # dlopen()s ./runtime.node, and *runtime.node* dlopen()s libssl.so.3 to
    # parse proxy TLS configuration. glibc resolves that against the RUNPATH of
    # the calling object (runtime.node), not the executable's. Without openssl
    # there, every request fails ("native OpenSSL certificate parsing
    # unavailable ... install libssl.so.3" / "Unable to load your
    # organization's managed settings"), which breaks the BYOK chat and model
    # listing (the localhost:4322 adapter models).
    #
    # appendRunpaths, not runtimeDependencies: autoPatchelf adds
    # runtimeDependencies to dynamic *executables* only, so runtime.node (a
    # shared object) never got it; appendRunpaths goes on every patched ELF,
    # .so/.node included (nixpkgs already uses it for webkitgtk the same way).
    # Not LD_LIBRARY_PATH: that would leak into every child process (git, ssh,
    # terminal tools) and override their own openssl.
    #
    # `openssl.out`, not plain `openssl`: its outputs are [ bin dev out ... ],
    # so the bare attribute resolves to the `bin` output, which has no lib/ —
    # the RUNPATH would gain an entry that holds nothing.
    (vscode.overrideAttrs (old: {
      appendRunpaths = (old.appendRunpaths or [ ]) ++ [ "${openssl.out}/lib" ];
    }))
    # onboard
    dbeaver-bin
    flashprint

    # Disk / EFI tooling kept around after the Windows dual-boot GPT repair
    # (docs recovery guide, commit f2c9cf6).
    efibootmgr
    gparted
    gptfdisk

    # Windows-apps-in-a-container front end (Electron based — see
    # nixpkgs.config.permittedInsecurePackages in modules/setting.nix).
    # winboat
    gcc
    gnumake
    cmake
    ccache # optional; speeds up rebuilds
    pkg-config
    python3
    ethtool
    bun
    pnpm
    uv
    nmap
    picocom
    screen
    openssl
    mission-center
    zip # Flutter prerequisite on Linux
    ugs # Universal Gcode Sender, CNC/GRBL controller
    qbittorrent
  ];

  # LibreOffice picks its VCL backend from XDG_CURRENT_DESKTOP, and that is
  # "Hyprland" here — not a name it recognises as KDE, so its own fallback
  # order lands on gtk3 even with the kf6 plugin present. This forces it.
  #
  # The variable is LibreOffice-specific, so session-wide scope costs nothing.
  # It must stay in step with the package above: point it at kf6 with a build
  # that lacks the plugin and LibreOffice drops to the bare `gen` backend.
  environment.sessionVariables.SAL_USE_VCLPLUGIN = "kf6";

  programs.nix-ld.enable = true;

  # Flutter / Android builds. Flutter SDK comes from the VS Code extension and
  # the Android SDK lives writable in ~/Android/Sdk (Gradle downloads NDK and
  # build-tools into it); both run through nix-ld above. Only the JDK is from
  # nixpkgs — this also exports JAVA_HOME. zip is on Flutter's Linux
  # prerequisite list; curl and unzip are already present.
  programs.java = {
    enable = true;
    package = pkgs.jdk17;
  };

  # The SDK is the stable release tarball unpacked to ~/flutter-sdk — one of
  # the paths the Dart-Code extension probes on its own. Its `git clone` of
  # the full history kept dropping mid-fetch. PATH makes flutter/dart usable
  # from a terminal too; ANDROID_HOME points Gradle and `flutter doctor` at
  # the writable SDK.
  environment.sessionVariables.ANDROID_HOME = "$HOME/Android/Sdk";
  # No Chrome on this machine; Flutter's web target drives any Chromium, and
  # Edge (above) is one.
  environment.sessionVariables.CHROME_EXECUTABLE = "${pkgs.microsoft-edge}/bin/microsoft-edge";
  environment.extraInit = ''
    export PATH="$HOME/flutter-sdk/bin:$PATH"
  '';
}
