{ config, userName, ... }: {
  sops.secrets.node3-ssh = {
    sopsFile = ../../secrets/node3-ssh.yaml;
    key = "data";
    owner = userName;
    mode = "0400";
    path = "/home/${userName}/.ssh/id_ed25519_sops";
  };
  programs.ssh.extraConfig = ''
    IdentityFile ${config.sops.secrets.node3-ssh.path}
  '';
  imports = [
    ./disk.nix
    ./gpu.nix
  ];

  # Required for the proprietary NVIDIA 580 driver used by both Pascal cards.
  nixpkgs.config.allowUnfree = true;
  lanNode = {
    enable = true;
    address = "10.10.10.15";
  };

  codingAgent.enable = true;
  immich.enable = true;

  boot.initrd.availableKernelModules = [
    "xhci_pci"
    "ahci"
    "nvme"
  ];
  boot.kernelModules = [ "kvm-intel" ];

  hardware.cpu.intel.updateMicrocode = true;
  boot.loader = {
    timeout = 4;
    efi.canTouchEfiVariables = true;
    systemd-boot = {
      enable = true;
    };
  };
}
