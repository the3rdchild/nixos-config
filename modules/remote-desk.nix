{ config, lib, pkgs, ... }:

# Remote Desk — kontrol desktop Hyprland dari browser (Android) lewat noVNC.
#
#   browser ─► (opsional) cloudflared ─► gateway :4330 ─► wayvnc (socket Unix) ─► Hyprland
#
# * wayvnc TIDAK membuka port TCP: ia listen di socket Unix mode 0700 di
#   $XDG_RUNTIME_DIR/remote-desk/, satu instance per output (monitor + laptop).
# * Gateway (Bun, ~/linux-local/remote-desk) menjaga login password ala local-wiki,
#   menyajikan noVNC dan menjembatani WebSocket -> socket Unix. Ia hanya mau listen di
#   loopback (main.ts menolak host lain).
# * Semua unit adalah unit USER dan hidup selama sesi grafis login. PC mati / belum
#   login = tidak bisa diakses.
# * Rahasia & setelan publik ada di ~/.config/remote-desk/env, BUKAN di sini:
#     RD_PASSWORD_HASH  (dibuat oleh `bun run scripts/set-password.ts`)
#     RD_ORIGIN         https://rd.noouoops.my.id   (wajib saat lewat tunnel)
#     RD_TRUST_PROXY    1                           (hanya saat lewat cloudflared)
#
# Cara mengaktifkan akses publik ada di remote-desk/README.md (langkah tunnel).
let
  cfg = config.services.remoteDesk;
  runtime = "%t/remote-desk";
  envFile = "%h/.config/remote-desk/env";

  # Saklar tunnel dari panel acer-ec-web. Kontraknya sengaja sederhana:
  #   <controlDir>/tunnel.enabled ada  = tunnel DIINGINKAN menyala (persisten, selamat dari reboot)
  # Panel (DynamicUser, grup video) hanya membuat/menghapus file itu; isinya tidak pernah dibaca.
  # Sebuah watcher user yang menerjemahkannya ke start/stop, jadi panel tidak perlu hak apa pun
  # atas systemd. Setiap perubahan isi controlDir (termasuk file sementara `.poke` yang dibuat
  # panel di tiap permintaan) memicu rekonsiliasi, jadi permintaan OFF tetap berefek walau flag
  # sudah tidak ada (mis. tunnel dinyalakan manual dari terminal).
  #
  # Watcher berjalan terus (inotifywait -m), BUKAN unit .path + oneshot. Itu disengaja, sudah
  # dicoba: unit .path bisa kehilangan event yang tiba saat service-nya sedang berjalan, dan
  # service oneshot kena batas start (5 per 10 dtk) bila saklar ditekan beruntun, sehingga
  # keadaan akhir bisa tidak sama dengan flag. Pipa inotifywait tidak kehilangan event, dan
  # rekonsiliasi bersifat idempoten.
  controlDir = cfg.tunnel.controlDir;
  flag = "${controlDir}/tunnel.enabled";
  systemctl = "${pkgs.systemd}/bin/systemctl";
  watchScript = pkgs.writeShellScript "remote-desk-tunnel-watch" ''
    set -eu -o pipefail
    reconcile() {
      if [ -e ${flag} ]; then
        ${systemctl} --user start remote-desk-tunnel.service
      else
        ${systemctl} --user stop remote-desk-tunnel.service
      fi
    }
    # Gagal sekali tidak boleh mematikan watcher; rekonsiliasi berikutnya mencoba lagi.
    safe() { reconcile || echo "remote-desk-tunnel-watch: rekonsiliasi gagal, akan dicoba lagi" >&2; }

    safe   # saat login: terapkan keadaan yang tersimpan
    ${pkgs.inotify-tools}/bin/inotifywait -m -q \
      -e create -e delete -e close_write -e moved_to -e moved_from \
      --format x ${controlDir} | while read -r _; do safe; done
  '';

  wayvncUnit = d: {
    description = "wayvnc untuk ${d.output} (${d.label})";
    wantedBy = [ "graphical-session.target" ];
    partOf = [ "graphical-session.target" ];
    after = [ "graphical-session.target" ];
    serviceConfig = {
      # Dibagi dengan unit wayvnc lain dan gateway: jangan dihapus saat satu unit berhenti.
      RuntimeDirectory = "remote-desk";
      RuntimeDirectoryMode = "0700";
      RuntimeDirectoryPreserve = "yes";
      UMask = "0077";
      # wayvnc tidak menghapus socket VNC lama; tanpa ini restart gagal "Address in use".
      ExecStartPre = "${pkgs.coreutils}/bin/rm -f ${runtime}/${d.id}.sock";
      ExecStart = lib.concatStringsSep " " [
        "${pkgs.wayvnc}/bin/wayvnc"
        "-o ${d.output}"
        "-f ${toString cfg.maxFps}"
        "-r" # gambar kursor ke frame: layar sentuh tidak punya kursor lokal
        "-S ${runtime}/${d.id}.ctl"
        "unix:${runtime}/${d.id}.sock"
      ];
      ExecStopPost = "${pkgs.coreutils}/bin/rm -f ${runtime}/${d.id}.sock";
      # Output bisa tidak ada (monitor dicabut): coba lagi pelan-pelan.
      Restart = "on-failure";
      RestartSec = 10;
    };
  };

  displaysJson = builtins.toJSON (map (d: { inherit (d) id label; socket = "${d.id}.sock"; }) cfg.displays);
in
{
  options.services.remoteDesk = {
    enable = lib.mkEnableOption "Remote Desk (wayvnc + noVNC gateway)";

    projectDir = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/shared/linux-local/remote-desk";
      description = "Folder proyek gateway (server/, web/, scripts/). Dijalankan langsung dari sana, bukan disalin ke store.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 4330;
      description = "Port gateway di 127.0.0.1.";
    };

    maxFps = lib.mkOption {
      type = lib.types.ints.between 5 60;
      default = 30;
      description = "Batas frame per detik wayvnc.";
    };

    displays = lib.mkOption {
      description = "Satu entri per output yang bisa dikontrol; tampil sebagai tab di web.";
      default = [
        { id = "monitor"; label = "Monitor"; output = "HDMI-A-1"; }
        { id = "laptop"; label = "Laptop"; output = "eDP-1"; }
      ];
      type = lib.types.listOf (lib.types.submodule {
        options = {
          id = lib.mkOption { type = lib.types.strMatching "[a-z0-9-]{1,24}"; description = "ID pendek (huruf kecil/angka/-), dipakai di URL dan nama socket."; };
          label = lib.mkOption { type = lib.types.str; description = "Nama di tab."; };
          output = lib.mkOption { type = lib.types.str; description = "Nama output Hyprland (hyprctl monitors)."; };
        };
      });
    };

    tunnel.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Kunci tunnel Cloudflare (config di ~/.config/remote-desk/cloudflared.yml) MENYALA
        setiap login, tanpa bisa dimatikan dari panel acer-ec-web.

        Default mati, dan itu yang disarankan: akses publik diatur dengan saklar "Remote Desk"
        di panel acer-ec-web (http://127.0.0.1:8077), yang persisten tanpa rebuild. Saat opsi
        ini true, saklar itu hanya menampilkan status (terkunci).
      '';
    };

    tunnel.controlDir = lib.mkOption {
      type = lib.types.strMatching "/.+";
      default = "/var/lib/remote-desk";
      description = "Folder saklar tunnel (root:video, setgid, 2775). Ditulis panel acer-ec-web, diamati unit user.";
    };

    tunnel.metricsPort = lib.mkOption {
      type = lib.types.port;
      default = 20250;
      description = "Port metrics cloudflared di 127.0.0.1; panel memakai /ready untuk tahu tunnel benar-benar terhubung ke Cloudflare.";
    };

    publicHostname = lib.mkOption {
      type = lib.types.str;
      default = "rd.noouoops.my.id";
      description = "Hostname publik, hanya untuk tampilan di panel. Routing sebenarnya ada di cloudflared.yml.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = lib.allUnique (map (d: d.id) cfg.displays) && lib.allUnique (map (d: d.output) cfg.displays);
      message = "services.remoteDesk.displays: id dan output harus unik.";
    }];

    systemd.tmpfiles.rules = [ "d ${controlDir} 2775 root video -" ];

    systemd.user.services =
      (lib.listToAttrs (map (d: lib.nameValuePair "remote-desk-wayvnc-${d.id}" (wayvncUnit d)) cfg.displays))
      // {
        remote-desk-gateway = {
          description = "Remote Desk gateway (login + noVNC, hanya loopback)";
          wantedBy = [ "graphical-session.target" ];
          partOf = [ "graphical-session.target" ];
          after = [ "graphical-session.target" ];
          unitConfig.RequiresMountsFor = cfg.projectDir;
          environment = {
            RD_HOST = "127.0.0.1";
            RD_PORT = toString cfg.port;
            RD_DISPLAYS = displaysJson;
            RD_NOVNC_DIR = "${pkgs.novnc}/share/webapps/novnc";
          };
          serviceConfig = {
            # Berisi RD_PASSWORD_HASH (wajib; gateway menolak start tanpanya).
            EnvironmentFile = envFile;
            WorkingDirectory = cfg.projectDir;
            ExecStart = "${pkgs.bun}/bin/bun run ${cfg.projectDir}/server/main.ts";
            Restart = "on-failure";
            RestartSec = 5;
            # Gateway adalah satu-satunya bagian yang terlihat dari internet: kunci serapat mungkin.
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectSystem = "strict";
            ProtectHome = "read-only";
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectControlGroups = true;
            RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" ];
            RestrictNamespaces = true;
            LockPersonality = true;
            SystemCallArchitectures = "native";
            UMask = "0077";
          };
        };

        remote-desk-tunnel-sync = lib.mkIf (!cfg.tunnel.enable) {
          description = "Terapkan saklar tunnel Remote Desk dari panel (start/stop remote-desk-tunnel)";
          wantedBy = [ "graphical-session.target" ];
          partOf = [ "graphical-session.target" ];
          after = [ "graphical-session.target" ];
          serviceConfig = {
            ExecStart = watchScript;
            Restart = "always";
            RestartSec = 5;
            NoNewPrivileges = true;
            PrivateTmp = true;
          };
        };

        remote-desk-tunnel = {
          description = "Cloudflare Tunnel untuk Remote Desk";
          wantedBy = lib.optional cfg.tunnel.enable "graphical-session.target";
          partOf = [ "graphical-session.target" ];
          after = [ "remote-desk-gateway.service" ];
          wants = [ "remote-desk-gateway.service" ];
          unitConfig = {
            ConditionPathExists = "%h/.config/remote-desk/cloudflared.yml";
            # Saklar panel bisa ditekan beruntun; batas bawaan (5 start / 10 dtk) akan membuat
            # start berikutnya ditolak. Crash loop tetap dibatasi oleh RestartSec di bawah.
            StartLimitIntervalSec = 0;
          };
          serviceConfig = {
            ExecStart = "${pkgs.cloudflared}/bin/cloudflared tunnel --no-autoupdate --metrics 127.0.0.1:${toString cfg.tunnel.metricsPort} --config %h/.config/remote-desk/cloudflared.yml run";
            Restart = "on-failure";
            RestartSec = 10;
            NoNewPrivileges = true;
            PrivateTmp = true;
          };
        };
      };
  };
}
