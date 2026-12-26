{ config, ... }:

let
  # Stage this closure and its GC root on node4 before deploying with Comin.
  package = "/nix/store/20jibihk1kpvb1hni47nlwignl5p4p7x-drawing-inventory";
  stateDirectory = "drawing-inventory";
in
{
  sops.secrets.drawing-inventory-secret-key-base = {
    sopsFile = ../../secrets/node4-drawing-inventory.yaml;
    key = "secret_key_base";
    restartUnits = [ "drawing-inventory.service" ];
  };

  sops.templates."drawing-inventory.env".content = ''
    SECRET_KEY_BASE=${config.sops.placeholder.drawing-inventory-secret-key-base}
  '';

  networking.firewall.extraCommands = ''
    iptables -w -A nixos-fw -p tcp -s ${config.lanNode.gateway} -d ${config.lanNode.address} --dport 3002 -j ACCEPT
  '';

  systemd.services.drawing-inventory = {
    description = "Drawing Inventory API";
    after = [ "sops-install-secrets.service" ];
    wantedBy = [ "multi-user.target" ];

    environment = {
      RAILS_ENV = "production";
      DATABASE_URL = "sqlite3:///var/lib/${stateDirectory}/production.sqlite3";
      DRAWING_SOURCE_PATH = "/var/lib/${stateDirectory}/reference/imported";
    };

    serviceConfig = {
      EnvironmentFile = config.sops.templates."drawing-inventory.env".path;
      DynamicUser = true;
      StateDirectory = stateDirectory;
      StateDirectoryMode = "0700";
      UMask = "0077";
      ExecStartPre = "${package}/bin/drawing-inventory-rails db:prepare";
      ExecStart = "${package}/bin/drawing-inventory --bind tcp://127.0.0.1:3002 --bind tcp://${config.lanNode.address}:3002";
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };
}
