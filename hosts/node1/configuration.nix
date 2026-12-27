{ ... }: {
  imports = [ ./disk.nix ];
  lanNode = {
    enable = true;
    address = "10.10.10.11";
  };

  # eno1 is the LAN uplink. The spare port can stay disconnected.
  systemd.network.wait-online.ignoredInterfaces = [ "enp2s0" ];

  scrypted = {
    enable = true;
    # The router limits this to traffic entering its WAN interface and
    # addressed to Node 1. HomeKit needs dynamic accessory ports, so a
    # port-only rule would not be sufficient.
    allowWan = true;
  };
  homebridge = {
    enable = true;
    # Share Scrypted's WAN policy: main accepts only WAN -> Node 1 traffic,
    # while this host permits HomeKit's dynamic ports after forwarding.
    allowWan = true;
  };
  netprobe.enable = true;

  # Apply the same headless Intel display workaround as main on this HP MP9 G4.
  boot.kernelParams = [ "i915.enable_dc=0" ];
  hardware.cpu.intel.updateMicrocode = true;
  boot.loader = {
    timeout = 4;
    efi.canTouchEfiVariables = true;
    systemd-boot = {
      enable = true;
    };
  };
}
