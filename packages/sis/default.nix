{
  lib,
  rustPlatform,
  makeWrapper,
  systemd,
  src,
}:

rustPlatform.buildRustPackage {
  pname = "sis";
  inherit ((lib.importTOML (src + "/Cargo.toml")).package) version;
  inherit src;

  cargoLock.lockFile = src + "/Cargo.lock";

  nativeBuildInputs = [ makeWrapper ];

  # journalctl, coredumpctl, loginctl etc. are spawned as subprocesses
  postInstall = ''
    wrapProgram $out/bin/sis --prefix PATH : ${lib.makeBinPath [ systemd ]}
  '';

  meta = {
    description = "k9s for systemd";
    homepage = "https://code.kmein.de/sis/about/";
    mainProgram = "sis";
    license = lib.licenses.mpl20;
    platforms = lib.platforms.linux;
  };
}
