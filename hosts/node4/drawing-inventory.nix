{
  config,
  lib,
  pkgs,
  ...
}:

let
  # Stage this closure and its GC root on node4 before deploying with Comin.
  # Drawing Inventory API main at a0b13b2b583d3478cbb2d74bb72e8538b32c414c.
  package = "/nix/store/0pn157xrg8qxpnj8hpkfvh1rdinybgrs-drawing-inventory";
  stateDirectory = "drawing-inventory";
  port = 3002;

  tailscaleHostname = "drawing-staging";
  # Optional SOPS file with a tagged Tailscale auth key under `auth_key`. Without
  # it, the setup unit logs a sign-in link to the journal and retries on restart.
  tailscaleAuthKeyFile = ../../secrets/node4-tailscale.yaml;
  hasTailscaleAuthKey = builtins.pathExists tailscaleAuthKeyFile;

  adminEmail = "admin@drawing-staging.local";
in
{
  sops.secrets = {
    drawing-inventory-secret-key-base = {
      sopsFile = ../../secrets/node4-drawing-inventory.yaml;
      key = "secret_key_base";
      restartUnits = [ "drawing-inventory.service" ];
    };

    drawing-inventory-admin-password = {
      sopsFile = ../../secrets/node4-drawing-inventory-admin.yaml;
      key = "admin_password";
    };
  }
  // lib.optionalAttrs hasTailscaleAuthKey {
    drawing-inventory-tailscale-auth-key = {
      sopsFile = tailscaleAuthKeyFile;
      key = "auth_key";
    };
  };

  sops.templates."drawing-inventory.env".content = ''
    SECRET_KEY_BASE=${config.sops.placeholder.drawing-inventory-secret-key-base}
  '';

  services.tailscale = {
    enable = true;
    openFirewall = false;
  };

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
      ExecStart = "${package}/bin/drawing-inventory --bind tcp://127.0.0.1:${toString port}";
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };

  # Joins the tailnet and publishes the API through Tailscale Serve once.
  # The stamp file keeps later boots and deploys from changing a working setup.
  systemd.services.drawing-inventory-tailscale-setup = {
    description = "Join Tailscale and serve Drawing Inventory staging";
    after = [
      "tailscaled.service"
      "sops-install-secrets.service"
    ];
    wants = [ "tailscaled.service" ];
    wantedBy = [ "multi-user.target" ];
    path = [
      config.services.tailscale.package
      pkgs.coreutils
      pkgs.jq
    ];

    unitConfig.ConditionPathExists = "!/var/lib/drawing-inventory-tailscale/configured";

    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "drawing-inventory-tailscale";
      TimeoutStartSec = "3min";
    };

    environment = lib.optionalAttrs hasTailscaleAuthKey {
      TAILSCALE_AUTH_KEY_FILE = config.sops.secrets.drawing-inventory-tailscale-auth-key.path;
    };

    script = ''
      set -u

      state() {
        tailscale status --json --peers=false 2>/dev/null | jq -r '.BackendState // "Unknown"'
      }

      for _ in $(seq 30); do
        current="$(state)"
        [ "$current" != "Unknown" ] && [ "$current" != "NoState" ] && break
        sleep 1
      done

      if [ "$(state)" != "Running" ]; then
        if [ -n "''${TAILSCALE_AUTH_KEY_FILE:-}" ]; then
          echo "Joining the tailnet with the SOPS auth key."
          tailscale up --auth-key="file:$TAILSCALE_AUTH_KEY_FILE" \
            --hostname=${tailscaleHostname} --accept-dns=false --timeout=60s || true
        else
          echo "No auth key configured. Open the sign-in link below, then run:"
          echo "  sudo systemctl restart drawing-inventory-tailscale-setup"
          tailscale up --hostname=${tailscaleHostname} --accept-dns=false --timeout=20s || true
        fi
      fi

      if [ "$(state)" != "Running" ]; then
        echo "Tailscale is not running yet. Leaving setup incomplete so it retries." >&2
        exit 0
      fi

      if ! tailscale serve status --json | jq -e '.TCP // {} | has("443")' >/dev/null; then
        echo "Publishing 127.0.0.1:${toString port} through Tailscale Serve."
        if ! timeout 60 tailscale serve --bg --yes ${toString port}; then
          echo "Tailscale Serve failed. Enable HTTPS for the tailnet, then restart this unit." >&2
          exit 0
        fi
      fi

      tailscale serve status
      touch /var/lib/drawing-inventory-tailscale/configured
    '';
  };

  # Creates the first administrator when the database has none.
  systemd.services.drawing-inventory-create-admin = {
    description = "Create the first Drawing Inventory administrator";
    after = [ "drawing-inventory.service" ];
    requires = [ "drawing-inventory.service" ];
    wantedBy = [ "multi-user.target" ];

    environment = {
      RAILS_ENV = "production";
      DATABASE_URL = "sqlite3:///var/lib/${stateDirectory}/production.sqlite3";
      DRAWING_INVENTORY_ADMIN_EMAIL = adminEmail;
    };

    serviceConfig = {
      Type = "oneshot";
      EnvironmentFile = config.sops.templates."drawing-inventory.env".path;
      LoadCredential = "admin-password:${config.sops.secrets.drawing-inventory-admin-password.path}";
      # Share the API's dynamic user so the state directory keeps one owner.
      DynamicUser = true;
      User = "drawing-inventory";
      StateDirectory = stateDirectory;
      StateDirectoryMode = "0700";
      UMask = "0077";
    };

    script = ''
      set -eu
      rails=${package}/bin/drawing-inventory-rails

      if "$rails" runner 'exit(User.exists?(role: "admin") ? 0 : 1)'; then
        echo "An administrator already exists."
        exit 0
      fi

      DRAWING_INVENTORY_ADMIN_PASSWORD="$(cat "$CREDENTIALS_DIRECTORY/admin-password")" \
        "$rails" users:create_admin
    '';
  };
}
