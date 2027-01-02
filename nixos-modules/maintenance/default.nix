{
  config,
  lib,
  pkgs,
  ...
}:
let
  host = config.networking.hostName;
  coordinator = config.router.lanHosts."main.s";
  account = "worker-maintenance";
  cominProfile = "/nix/var/nix/profiles/system-profiles/comin";
  # Use a TZif path because sudo may drop the NixOS TZDIR environment variable.
  mountainTime = ":${pkgs.tzdata}/share/zoneinfo/America/Denver";
  # Host keys verified against the SSH-derived age recipients in .sops.yaml.
  hostKeys = {
    node1 = "AAAAC3NzaC1lZDI1NTE5AAAAII3i9L6J0jLfOIiq9+4vtiubQmEzdjrFHAhkNSz9Cnip";
    node2 = "AAAAC3NzaC1lZDI1NTE5AAAAIA4OTsdnS4JMZAI9WtvnC3yVoiMZvHj41lOT7gicl3Vr";
    node3 = "AAAAC3NzaC1lZDI1NTE5AAAAICuRVZE8A3sHcT4jcjgTPflQ3paY9FpRr5y6mm5TiTPK";
    node4 = "AAAAC3NzaC1lZDI1NTE5AAAAIOrq/KiONBngUf5CTjLUBUKy0t5nHn1qtANVvSe02bqU";
  };
  maintenanceKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIWtzpZifQuyB10r+PRr06/4KRMTc0M0cFwOrNDt9qBL";
  servicesByHost = {
    node1 = [
      "docker-scrypted.service"
      "homebridge.service"
    ];
    node2 = [ ];
    node3 = [
      "immich-server.service"
      "ollama.service"
      "litellm.service"
      "docker-openhands-agent.service"
    ];
    node4 = [
      "drawing-inventory.service"
      "tailscaled.service"
    ];
  };
  knownHosts = pkgs.writeText "weekly-worker-known-hosts" (
    lib.concatStringsSep "\n" (
      lib.mapAttrsToList (name: key: "${config.router.lanHosts."${name}.s"} ssh-ed25519 ${key}") hostKeys
    )
    + "\n"
  );
  cominMetrics = ''curl --fail --silent --show-error --max-time 5 http://127.0.0.1:4243/metrics'';
  rebootWorker = pkgs.writeShellApplication {
    name = "reboot-worker-for-maintenance";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      gnugrep
      systemd
    ];
    text = ''
      skip() {
        printf 'skip: %s\n' "$1"
        exit 0
      }

      [[ "$(TZ=${lib.escapeShellArg mountainTime} date +%u%H)" == 705 ]] ||
        skip "outside the Sunday 05:00–06:00 Mountain window"
      metrics=$(${cominMetrics})
      grep -qx 'comin_need_to_reboot 1' <<< "$metrics" ||
        skip "Comin no longer flags a reboot"
      if ! grep -qx 'comin_is_suspended 0' <<< "$metrics" ||
        ! grep -qx 'comin_last_deployment_failed 0' <<< "$metrics"; then
        skip "Comin is suspended or its last deployment failed"
      fi
      current=$(readlink -e /run/current-system)
      booted=$(readlink -e /run/booted-system)
      profile=$(readlink -e ${cominProfile})
      [[ "$current" == "$profile" && "$current" != "$booted" ]] ||
        skip "the activated system is not a new Comin boot profile"
      [[ ! -e /run/systemd/shutdown/scheduled ]] ||
        { echo "A shutdown is already pending" >&2; exit 1; }
      ${lib.optionalString (host == "node3") ''
        backup_status=$(systemctl show -P ActiveState borgbackup-job-immich.service)
        backup_job=$(systemctl show -P Job borgbackup-job-immich.service)
        [[ "$backup_status" == inactive || "$backup_status" == failed ]] ||
          skip "the Immich Borg backup is running"
        [[ -z "$backup_job" || "$backup_job" == 0 ]] ||
          skip "the Immich Borg backup is queued"
      ''}
      systemctl --check-inhibitors=yes reboot --when=+10s >&2
      echo scheduled
    '';
  };
  workerCommand = pkgs.writeShellApplication {
    name = "worker-maintenance-command";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      gnugrep
      systemd
    ];
    text = ''
      case "''${SSH_ORIGINAL_COMMAND:-}" in
        status)
          systemctl is-active --quiet comin.service
          systemctl is-active --quiet prometheus-node-exporter.service
          metrics=$(${cominMetrics})
          reboot=$(grep -Ex 'comin_need_to_reboot [01]' <<< "$metrics")
          cat /proc/sys/kernel/random/boot_id
          readlink -e /run/booted-system
          readlink -e ${cominProfile}
          printf '%s\n' "$reboot"
          for unit in ${lib.escapeShellArgs servicesByHost.${host}}; do
            if systemctl is-active --quiet "$unit"; then
              printf '%s\n' "$unit"
            fi
          done
          ;;
        reboot)
          exec /run/wrappers/bin/sudo -n ${lib.getExe rebootWorker}
          ;;
        *) exit 1 ;;
      esac
    '';
  };
in
{
  config = lib.mkMerge [
    (lib.mkIf (builtins.hasAttr host hostKeys) {
      users.groups.${account} = { };
      users.users.${account} = {
        isSystemUser = true;
        group = account;
        shell = pkgs.bashInteractive;
        openssh.authorizedKeys.keys = [
          ''from="${coordinator}",restrict,command="${lib.getExe workerCommand}" ${maintenanceKey}''
        ];
      };

      security.sudo.extraRules = [
        {
          users = [ account ];
          commands = [
            {
              command = ''${lib.getExe rebootWorker} ""'';
              options = [ "NOPASSWD" ];
            }
          ];
        }
      ];
    })

    (lib.mkIf (host == "main") {
      sops.secrets.weekly-worker-maintenance = {
        sopsFile = ../../secrets/weekly-worker-maintenance.yaml;
        key = "private_key";
        mode = "0400";
      };

      systemd.timers.weekly-worker-maintenance = {
        description = "Sunday worker reboot maintenance window";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "Sun *-*-* 05:00:00 America/Denver";
          AccuracySec = "1s";
          Persistent = false;
        };
      };
      systemd.services.weekly-worker-maintenance = {
        description = "Reboot workers sequentially after Comin updates";
        after = [ "network-online.target" "ntfy-sh.service" ];
        wants = [ "network-online.target" ];
        path = [ pkgs.openssh ];
        environment.TZ = mountainTime;
        serviceConfig = {
          Type = "oneshot";
          DynamicUser = true;
          StateDirectory = "weekly-worker-maintenance";
          LoadCredential = "identity:${config.sops.secrets.weekly-worker-maintenance.path}";
          TimeoutStartSec = "45min";
        };
        script = ''
          exec ${lib.getExe pkgs.python3} ${./rollout.py} \
            "$CREDENTIALS_DIRECTORY/identity" ${knownHosts} ${coordinator} "$STATE_DIRECTORY" \
            ${lib.escapeShellArgs (map (name: config.router.lanHosts."${name}.s") [
              "node1"
              "node2"
              "node3"
              "node4"
            ])}
        '';
      };
    })
  ];
}
