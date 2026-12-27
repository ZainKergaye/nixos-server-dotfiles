{ inputs, ... }: {
  imports = [
    inputs.nixos-hardware.nixosModules.common-gpu-intel
  ];
  boot.kernelParams = [
    # Work around abrupt resets on the headless HP's Intel display hardware.
    "i915.enable_dc=0"
    "i915.enable_guc=2"
  ];

  hardware.intelgpu = {
    computeRuntime = "legacy";
    vaapiDriver = "intel-media-driver";
  };
}
