{
  description = "My personal NixOS configs";

  inputs = {
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";

    grundschutz.url = "github:applicative-systems/dos";
    grundschutz.flake = false;

    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";

    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    argunix.url = "git+https://codeberg.org/tfc/argunix";
    argunix.inputs.disko.follows = "disko";
    argunix.inputs.nixpkgs.follows = "nixpkgs";

    lanzaboote.url = "github:nix-community/lanzaboote/v1.1.0";
    lanzaboote.inputs.nixpkgs.follows = "nixpkgs";

    nixos-hardware.url = "github:nixos/nixos-hardware";
    nixos-hardware.inputs.nixpkgs.follows = "nixpkgs";

    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    darwin.url = "github:lnl7/nix-darwin";
    darwin.inputs.nixpkgs.follows = "nixpkgs";

    sis.url = "git+https://code.kmein.de/sis";
    sis.flake = false;

    sysmodule-flake.url = "github:applicative-systems/sysmodule-flake";
    sysmodule-flake.inputs.nixpkgs.follows = "nixpkgs";
    sysmodule-flake.inputs.flake-parts.follows = "flake-parts";

    traynix.url = "git+https://codeberg.org/tfc/traynixd";
    traynix.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    inputs:
    inputs.flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      imports = [
        inputs.sysmodule-flake.flakeModules.default
      ];
      sysmodules-flake = {
        modulesPath = ./.;
        specialArgs.self = inputs.self;
        nix-darwin = inputs.darwin;
      };

      flake = {
        overlays.default = import ./packages inputs;
      };

      perSystem =
        { system, pkgs, ... }:
        {
          _module.args.pkgs = import inputs.nixpkgs {
            inherit system;
            overlays = [ inputs.self.overlays.default ];
          };
          formatter = pkgs.nixfmt;

          packages = {
            inherit (pkgs)
              kbd-glow
              obsbot-camera-control
              obsbot-tiny-2-control
              sis
              tiny2
              tiny2-setup
              streamdeck-toml
              transcribe-speakers
              transcribe-speakers-turns
              ;
          };
        };
    };
}
