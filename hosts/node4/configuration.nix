{ config, userName, ... }: {
  sops.secrets.node4-ssh = {
    sopsFile = ../../secrets/node4-ssh.yaml;
    key = "data";
    owner = userName;
    mode = "0400";
    path = "/home/${userName}/.ssh/id_ed25519_sops";
  };
  programs.ssh.extraConfig = ''
    IdentityFile ${config.sops.secrets.node4-ssh.path}
  '';
  lanNode = {
    enable = true;
    address = "10.10.10.14";
  };
  imports = [
    ./disk.nix
    ./drawing-inventory.nix
  ];

  services.pcscd.enable = true;
  programs.gnupg.agent = {
    enable = true;
    enableSSHSupport = true;
  };

  networking.firewall.allowedTCPPorts = [ 3000 ];
  networking.firewall.allowedUDPPorts = [ 3000 ];

  hardware.cpu.intel.updateMicrocode = true;
  boot.loader = {
    timeout = 4;
    efi.canTouchEfiVariables = true;
    systemd-boot = {
      enable = true;
    };
  };
}
