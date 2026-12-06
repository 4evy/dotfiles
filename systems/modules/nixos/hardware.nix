{
  pkgs,
  lib,
  config,
  ...
}:
let
  inherit (lib.attrsets) attrValues;
  inherit (lib.modules) mkIf mkMerge;
  inherit (lib.options) mkEnableOption;
  inherit (pkgs) rocmPackages symlinkJoin;
in
{
  imports = [ ./config.nix ];

  options.local.nvidia.enable = mkEnableOption "NVIDIA";
  options.local.amd.hip.enable = mkEnableOption "AMD HIP compute libraries under /opt/rocm";

  config = mkMerge [
    (mkIf config.local.nvidia.enable {
      services.xserver.videoDrivers = [ "nvidia" ];

      hardware = {
        nvidia = {
          branch = "latest";
          open = true;
          modesetting.enable = true;
          powerManagement.enable = true;
          powerManagement.finegrained = true;
          moduleParams.nvidia = {
            # Keep suspend VRAM backups on disk instead of the default tmpfs
            NVreg_TemporaryFilePath = "/var/tmp";
            # This is sometimes needed for DDC/CI support
            # https://www.ddcutil.com/nvidia/
            NVreg_RegistryDwords = "RMUseSwI2c=0x01;RMI2cSpeed=100";
          };
        };
      };
    })
    (mkIf config.local.amd.hip.enable {
      # Some HIP applications hard-code /opt/rocm; Mesa and PRIME do not need it
      systemd.tmpfiles.settings.rocm =
        let
          rocmEnv = symlinkJoin {
            name = "rocm-combined";
            paths = attrValues {
              inherit (rocmPackages) rocblas hipblas clr;
            };
          };
        in
        {
          "/opt/rocm"."L+".argument = toString rocmEnv;
        };

      hardware.graphics.extraPackages = attrValues {
        inherit (rocmPackages) clr;
      };
    })
  ];
}
