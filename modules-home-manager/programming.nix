{ pkgs, ... }:

let
  # applicative forgejo: fj preconfigured for our internal instance
  afj = pkgs.symlinkJoin {
    name = "afj";
    paths = [ pkgs.forgejo-cli ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      mv $out/bin/fj $out/bin/afj
      wrapProgram $out/bin/afj \
        --add-flags "-H http://git.applicative.internal"
    '';
  };
in
{
  home.packages =
    with pkgs;
    [
      afj
      cachix
      deadnix
      flake-du
      gcan
      gh
      gti
      httpie
      jq
      jless
      loccount
      niv
      nix-diff
      nixfmt
      nixpkgs-fmt
      shellcheck
      socat
      statix
      vhs
      yq
    ]
    ++ lib.optional pkgs.stdenv.hostPlatform.isLinux iotop;

  programs.git = {
    enable = true;
    lfs.enable = true;
    settings = {
      credential.helper = "store";
      init.defaultBranch = "main";
      push.autoSetupRemote = true;
      user = {
        name = "Jacek Galowicz";
        email = "jacek@applicative.systems";
      };
      alias = {
        pushfwl = "push --force-with-lease";
        co = "checkout";
        cp = "cherry-pick";
      };
    };
    signing.format = null;
  };

  programs.lazygit.enable = true;

  programs.direnv = {
    enable = true;
    package = pkgs.direnv.overrideAttrs (old: {
      doCheck = false; # test hangs indefinitely on macos
      patches = (old.patches or [ ]) ++ [
        # bash: keep evaluating the export diff after CTRL+C
        # https://github.com/direnv/direnv/pull/1665 (fixes #1653)
        (pkgs.fetchpatch {
          url = "https://github.com/direnv/direnv/compare/3d0b4ae1ed83064a10ada052949596e7463a8768...d3d3971781d5f5308f0225f66bd798f16d4bbbaf.patch";
          hash = "sha256-69k7spsoYG5IHOClVCRSbn1WsGhPwcN6AkBtwLg0XtI=";
        })
      ];
    });
    nix-direnv.enable = true;
    config.global.hide_env_diff = true;
    enableBashIntegration = true;
  };

  manual.manpages.enable = false;
  manual.html.enable = false;

}
