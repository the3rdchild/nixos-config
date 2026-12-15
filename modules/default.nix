{ config, pkgs, ... }: {
  imports = [
    ./sddm.nix
    ./bootloader.nix
    ./locales.nix
    ./fonts.nix
    ./network.nix
    ./audio.nix
    ./bluetooth.nix
    ./graphics.nix
    ./home.nix
    ./package.nix
    ./hyprland-desktop.nix
    ./ii-session.nix
    ./service.nix
    ./setting.nix
    ./storage.nix
    ./power.nix
    ./memory.nix
    ./user.nix
    ./docker.nix
    ./libvirt.nix
    ./vm-network.nix
    ./filesystems.nix
    ./automount.nix
    ./mtp.nix
    ./acer-ec.nix
    ./mousekeys.nix
    ./acer-ec-web.nix
    ./hotspot.nix
    ./remote-desk.nix
  ];

  # Kontrol desktop dari browser Android (lihat ./remote-desk.nix).
  services.remoteDesk.enable = true;
}
