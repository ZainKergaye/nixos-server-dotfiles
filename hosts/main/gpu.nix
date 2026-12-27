{ inputs, pkgs, ... }: {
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

  systemd.services.main-restart-once = {
    description = "Schedule the requested reboot into the verified Comin generation";
    wantedBy = [ "multi-user.target" ];
    unitConfig.ConditionHost = "main";
    serviceConfig.Type = "oneshot";
    path = [ pkgs.coreutils pkgs.gnugrep pkgs.systemd ];
    script = ''
      set -eu
      if [ "$(cat /proc/sys/kernel/random/boot_id)" != "5279d06f-f1df-4549-bef1-e0f01117c220" ]; then
        exit 0
      fi

      system=$(readlink -e /nix/var/nix/profiles/system-profiles/comin-50-link)
      test "$system" = "/nix/store/yvk40ppykvf23ij57610n068nmr4a0cg-nixos-system-main-27.05.20261209.a349d4b"
      grep -qwF "i915.enable_dc=0" "$system/kernel-params"
      for entry in /boot/loader/entries/nixos-*.conf; do
        if grep -Fq "init=$system/init " "$entry"; then
          bootctl set-oneshot "''${entry##*/}"
          systemctl reboot --when=+45s
          exit 0
        fi
      done

      echo "Could not find the verified Comin boot entry" >&2
      exit 1
    '';
  };
}
