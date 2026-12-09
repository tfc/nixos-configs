{ pkgs, config, ... }:

{
  boot.kernelPackages = pkgs.linuxPackages_latest;

  boot.blacklistedKernelModules = [ "nouveau" ];

  hardware.nvidia = {
    modesetting.enable = true;
    # Saves VRAM across suspend/resume; without it games and the KDE session
    # come back with corrupted textures or a black screen.
    powerManagement.enable = true;
    open = true; # RTX 4080 is Ada (AD103); NVIDIA recommends the open modules
    nvidiaSettings = true;
    package = config.boot.kernelPackages.nvidiaPackages.production;
  };

  services.xserver.videoDrivers = [ "nvidia" ];

  hardware.graphics = {
    enable = true;
    enable32Bit = true; # 32-bit Vulkan/GL for Steam and Proton
  };

  programs.nix-required-mounts = {
    enable = true;
    presets.nvidia-gpu.enable = true;
  };

  # Hardware video decode (browsers, mpv) via the libva → NVDEC shim.
  environment.sessionVariables = {
    LIBVA_DRIVER_NAME = "nvidia";
    NVD_BACKEND = "direct";
  };
  environment.systemPackages = [ pkgs.nvtop ];
}
