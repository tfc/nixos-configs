{
  pkgs,
  self,
  flakeInputs,
  ...
}:

{
  imports = [
    ./disk.nix
    ./hardware-configuration.nix
    ./llm.nix
    ./nvidia.nix
    ./swap.nix
    flakeInputs.disko.nixosModules.default
    flakeInputs.home-manager.nixosModules.home-manager
    self.nixosModules.flakes
    self.nixosModules.nix-service
    self.nixosModules.nix-unstable
    self.nixosModules.pipewire
    self.nixosModules.remote-deployable
    self.nixosModules.steam
    self.nixosModules.user-tfc
    self.nixosProfiles.desktop-defaults
  ];

  nixpkgs.overlays = [
    self.overlays.default
  ];
  nixpkgs.config = {
    allowUnfree = true;
    cudaSupport = true;
  };
  nix.settings = {
    substituters = [ "https://cache.nixos-cuda.org" ];
    trusted-public-keys = [ "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M=" ];
  };

  networking.hostName = "game";
  networking.networkmanager.enable = true;
  services.tailscale.enable = true;

  # Dual boot: Windows lives on the other NVMe with its own ESP, so
  # systemd-boot does not see it by itself. The EFI shell entry is there to
  # look up its device handle (`map -c`, then `ls HD1b:\EFI\Microsoft`); with
  # that, a Windows entry can be added via
  # boot.loader.systemd-boot.windows."11".efiDeviceHandle.
  boot.loader.systemd-boot = {
    enable = true;
    configurationLimit = 5;
    edk2-uefi-shell.enable = true;
  };
  boot.loader.efi.canTouchEfiVariables = true;
  boot.tmp.cleanOnBoot = true;

  # Windows keeps the RTC in local time; agree with it instead of having the
  # clock jump by an hour or two after every switch.
  time.hardwareClockInLocalTime = true;
  time.timeZone = "Europe/Berlin";

  i18n.defaultLocale = "en_US.UTF-8";

  services.xserver = {
    enable = true;
    xkb.layout = "us";
    xkb.options = "eurosign:e,caps:escape";
  };
  services.desktopManager.plasma6.enable = true;
  services.displayManager = {
    plasma-login-manager.enable = true;
    autoLogin = {
      enable = true;
      user = "tfc";
    };
  };

  services.bootvine.enable = true;

  # Desktop on mains power: run the CPU flat out and keep Plasma's
  # power-profiles-daemon from resetting the governor (same as on `work`).
  powerManagement.cpuFreqGovernor = "performance";
  services.power-profiles-daemon.enable = false;

  programs.steam = {
    remotePlay.openFirewall = true;
    localNetworkGameTransfers.openFirewall = true;
  };
  # `gamemoderun %command%` in a game's Steam launch options.
  programs.gamemode.enable = true;

  hardware.bluetooth.enable = true; # controllers, headsets

  environment.systemPackages = with pkgs; [
    lm_sensors
    mangohud # FPS/frametime overlay: `mangohud %command%`
    vim
    wget
  ];

  services.fwupd.enable = true;
  services.openssh.enable = true;
  programs.ssh.startAgent = true;

  security.run0.enable = true;
  security.run0.enableSudoAlias = true;
  security.run0.wheelNeedsPassword = false;
  security.sudo.enable = false;

  hardware.enableRedistributableFirmware = true;
  system.stateVersion = "27.05";

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "backup";
    users.tfc = {
      home.stateVersion = "27.05";
      programs.home-manager.enable = true;
      imports = with self.homeManagerModules; [
        desktop
        kde
        programming
        shell-bash
        shelltools
        ssh
        tmux
        vim
      ];
    };
  };
}
