# Agent Deck: one deck for every AI agent session (Claude RND, Claude LAB, agy).
#
# The browser UI is http://127.0.0.1:8420, served by the user unit below. Run
# `swarm-link` once to get the sign-in link; the browser then keeps a 30-day
# cookie and the plain address is enough. `agent-deck` opens the same sessions
# as a terminal UI.
#
# WHY THE RELEASE BINARY
#   Not in nixpkgs. The upstream release is a single Go binary, so pinning its
#   published checksum costs one download instead of the whole Go module tree.
#   To bump: change `version`, and take the hash from that release's
#   checksums.txt (`nix hash convert --hash-algo sha256 --to sri <hex>`).
#
# WHY config.toml IS SEEDED, NOT LINKED
#   Agent Deck writes to it from its own settings screen, so a store symlink
#   would break saving. Same reasoning as mutablePaths in
#   ./ii-session/default.nix: delete the file to pick up a changed seed.
{ config, pkgs, lib, ... }:
let
  home = config.home.homeDirectory;

  # One Claude config folder per account. Each is logged in separately, and
  # credentials never leave their own folder.
  #
  # RND is Claude's default folder (~/.claude) and must NOT be named anywhere
  # below: naming it makes Agent Deck export CLAUDE_CONFIG_DIR, and Claude Code
  # then reads ~/.claude/.claude.json instead of ~/.claude.json, so it asks for
  # setup, login and folder trust all over again.
  labDir = "${home}/.claude-lab";

  agent-deck = pkgs.stdenvNoCC.mkDerivation rec {
    pname = "agent-deck";
    version = "1.16.48";

    src = pkgs.fetchurl {
      url = "https://github.com/asheshgoplani/agent-deck/releases/download/v${version}/agent-deck_${version}_linux_amd64.tar.gz";
      hash = "sha256-fhBKURdcorLe2JDh1x4+xQdhe/iLP5O/wEfen3swgb4=";
    };
    sourceRoot = ".";

    nativeBuildInputs = [ pkgs.makeWrapper ];

    installPhase = ''
      runHook preInstall
      install -Dm755 agent-deck $out/bin/agent-deck
      wrapProgram $out/bin/agent-deck \
        --prefix PATH : ${lib.makeBinPath [ pkgs.tmux pkgs.git ]}
      runHook postInstall
    '';

    meta = {
      description = "Terminal and web UI for running many AI agent sessions";
      homepage = "https://github.com/asheshgoplani/agent-deck";
      license = lib.licenses.mit;
      platforms = [ "x86_64-linux" ];
      mainProgram = "agent-deck";
    };
  };

  # Every safety switch is spelled out rather than left to upstream's defaults,
  # which differ between new and existing installs.
  seed = (pkgs.formats.toml { }).generate "agent-deck-config.toml" {
    claude = {
      dangerous_mode = false; # permission prompts stay on
      statusline_feed = false; # leave Claude's own status line alone
    };

    # Account slot: `agent-deck launch --account lab`.
    profiles.lab.claude.config_dir = labDir;

    # The same split by group: a session in "lab" or any subgroup of it always
    # runs on the LAB account. The groups themselves come from swarmGroups.
    groups.lab.claude.config_dir = labDir;

    # No self-update inside deck sessions. npm swaps the package in place, and
    # stopping a session mid-update leaves no `claude` command at all (seen
    # 2027-01-02). Update by hand with `claude update` while the deck is idle.
    groups.rnd.claude.env.DISABLE_AUTOUPDATER = "1";
    groups.lab.claude.env.DISABLE_AUTOUPDATER = "1";
    groups.super.claude.env.DISABLE_AUTOUPDATER = "1";

    # Upstream's default is 1 running session per group, which would leave every
    # worker queued behind its orchestrator. Each session spends its account's
    # quota, so this is a cap rather than unlimited.
    group_defaults.max_concurrent = 4;

    antigravity.command = "agy";

    security.auto_trust_folders = false;

    web = {
      mutations_enabled = true; # create and stop sessions from the browser
      chat_send = true; # message box in the Chat tab
    };

    # The web UI's Chat tab reads this local index of Claude transcripts. agy is
    # not a supported source, so its sessions only have the Terminal tab.
    recall = {
      enabled = true;
      harnesses = [ "claude" ];
    };

    # Nix owns the binary, so nothing may replace it or install a timer.
    updates = {
      check_enabled = false;
      auto_install = false;
      auto_update = false;
      auto_update_remotes = false;
      manage_timer = false;
    };
  };

  # Account first, project second: every account gets the same three project
  # subgroups, and new sessions in one start in its folder.
  #
  # Created by command, not with `create = true` in config.toml: 1.16.48 only
  # acts on that when the first session is added, and the group that session
  # lands in then gets no concurrency cap. Existing groups are left as they are.
  swarmGroups = pkgs.writeShellScript "swarm-groups" ''
    add() { ${agent-deck}/bin/agent-deck group create "$@" --max-concurrent 4 >/dev/null 2>&1 || true; }
    add super --default-path "${home}/swarm"
    for account in rnd lab agy; do
      add "$account"
      add reacteev --parent "$account" --default-path /mnt/shared/Reacteev
      add personal --parent "$account" --default-path /mnt/shared/linux-local
      add nixos --parent "$account" --default-path /mnt/shared/nixos-config
    done
  '';

  # agy cannot run its own `agy update` from the read-only store, and the pinned
  # nixpkgs is behind. Version, URL and hash are nixos-unstable's (sources.json
  # of pkgs/by-name/an/antigravity-cli). Drop this once the flake catches up.
  antigravity-cli = pkgs.antigravity-cli.overrideAttrs (_: {
    version = "1.6.2";
    src = pkgs.fetchurl {
      url = "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.2-5778170989903872/linux-x64/cli_linux_x64.tar.gz";
      hash = "sha512-Yzxo1ZkePdD/1buTilJTl5nIXHCKsW9jq3TY2mWY8ZBAJL79SSpW6Ixe/0LfNt8b22otgLSI5qKgfW6htpkGYw==";
    };
  });

  claude-lab = pkgs.writeShellScriptBin "claude-lab" ''
    export CLAUDE_CONFIG_DIR="${labDir}"
    exec claude "$@"
  '';

  # The unit's stdout is discarded because it contains the token; this prints
  # the link on request instead.
  swarm-link = pkgs.writeShellScriptBin "swarm-link" ''
    token_file="''${XDG_DATA_HOME:-$HOME/.local/share}/agent-deck/web-default-token"
    if [ ! -r "$token_file" ]; then
      echo "No token yet. Is the web UI running? systemctl --user status agent-deck-web" >&2
      exit 1
    fi
    echo "http://127.0.0.1:8420/?token=$(cat "$token_file")"
  '';
in
{
  home.packages = [
    agent-deck
    claude-lab
    swarm-link
    pkgs.tmux
    antigravity-cli # agy
  ];

  # The hierarchy: super-orkestrator (RND account, group "super") over one
  # orkestrator-* per account, over their workers. These are their standing
  # instructions, passed with `--instructions-file` and re-read at every start.
  # Agent Deck's own "conductor" does the same job but installs timers and a
  # notify daemon outside Nix, and spends quota on a heartbeat every 15 minutes.
  #
  # ~/swarm/PAPAN.md, the shared task board, is written by super-orkestrator and
  # is deliberately not managed here.
  home.file."swarm/super.md".source = ./swarm/super.md;
  home.file."swarm/orkestrator.md".source = ./swarm/orkestrator.md;

  # Both config roots (see ./vscode.nix) share one file: the terminal runs with
  # XDG_CONFIG_HOME=~/.config-ii, the unit below with ~/.config.
  home.activation.agentDeckConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [ ! -e "${home}/.config/agent-deck/config.toml" ]; then
      run install -d -m 700 "${home}/.config/agent-deck"
      run install -m 600 ${seed} "${home}/.config/agent-deck/config.toml"
    fi
    if [ -d "${home}/.config-ii" ] && [ ! -e "${home}/.config-ii/agent-deck" ]; then
      run ln -s "${home}/.config/agent-deck" "${home}/.config-ii/agent-deck"
    fi
  '';

  # Loopback only (the default listen address). Sessions live in tmux servers
  # that Agent Deck starts in their own user scope, outside this unit.
  systemd.user.services.agent-deck-web = {
    Unit.Description = "Agent Deck web UI (http://127.0.0.1:8420)";
    Service = {
      ExecStartPre = "${swarmGroups}";
      ExecStart = "${agent-deck}/bin/agent-deck web --no-tui --listen 127.0.0.1:8420";
      # claude is installed with npm, outside every Nix profile.
      Environment = [
        "PATH=${home}/.npm-global/bin:/etc/profiles/per-user/${config.home.username}/bin:${home}/.nix-profile/bin:/run/wrappers/bin:/run/current-system/sw/bin"
        "XDG_CONFIG_HOME=${home}/.config"
      ];
      StandardOutput = "null"; # contains the sign-in token
      Restart = "on-failure";
      RestartSec = 5;
    };
    Install.WantedBy = [ "default.target" ];
  };
}
