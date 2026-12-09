# zram as the primary swap, a swapfile on / as overflow.
# Sysctls as on `work` (see ../work/swap.nix), except that zram writeback
# needs a block device, so here the swapfile is a second, lower-priority swap
# device instead: the kernel only spills to it once zram is full.
{
  boot.kernel.sysctl = {
    # https://wiki.archlinux.org/title/Zram#Optimizing_swap_on_zram
    "vm.watermark_boost_factor" = 0;
    "vm.watermark_scale_factor" = 125;
    "vm.page-cluster" = 0;
    # Bias reclaim towards anon pages, which land in (cheap) zram first.
    # Pop!_OS uses 180 with the same zram-over-disk-swap setup.
    "vm.swappiness" = 180;
  };

  zramSwap = {
    enable = true;
    algorithm = "zstd";
    # Uncompressed device size; at a typical ~3-4:1 zstd ratio a full device
    # costs about a third of the 32 GiB RAM.
    memoryPercent = 100;
    priority = 100;
  };

  swapDevices = [
    {
      device = "/swapfile";
      size = 16 * 1024; # MiB
      priority = 0;
    }
  ];
}
