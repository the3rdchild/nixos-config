{ config, pkgs, lib, ... }:
{
  imports = [
    ./packages.nix
    ./shell.nix
    ./git.nix
    ./starship.nix
    ./fastfetch.nix
    ./kitty.nix
    ./micro.nix
    ./mime.nix
    ./wine.nix
    ./zen.nix
    ./ii-session
    ./themes.nix
    ./qt.nix
    ./vscode.nix
    ./app-limits.nix
    ./agent-deck.nix
  ];

  home = {
    username = "noouoops";
    homeDirectory = "/home/noouoops";
    stateVersion = "24.11";
  };

  programs.home-manager.enable = true;
}
