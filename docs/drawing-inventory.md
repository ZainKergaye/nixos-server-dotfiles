# Drawing Inventory on node4

Comin deploys the `drawing-inventory.service` from the node4 NixOS configuration. SOPS supplies the Rails secret, and `/var/lib/drawing-inventory` holds the SQLite database and retained PDFs.

## Stage a package update

Build from the API checkout on a workstation, then copy the closure over the homelab LAN or WireGuard. Keep a garbage collection root for each release needed for rollback.

```sh
api_checkout=/path/to/drawing-inventory-api
package=$(nix build "$api_checkout#drawing-inventory" --no-link --print-out-paths)
nix copy --substitute-on-destination --to ssh://server@10.10.10.14 "$package"
ssh server@10.10.10.14 "mkdir -p ~/.local/state/drawing-inventory/gc-roots &&
  nix-store --realise '$package' --add-root ~/.local/state/drawing-inventory/gc-roots/$(basename "$package") --indirect"
```

Update the package path in `hosts/node4/drawing-inventory.nix` and submit the dotfiles change for review. The host's Comin `testing-node4` branch can validate the service before the change lands on `master`.

## Give testers access over Tailscale

Node4 runs Tailscale and keeps Puma on `127.0.0.1:3002`. The HTTPS URL is available through the team's tailnet. Use a generic Tailscale hostname because it appears in public certificate logs.

The `drawing-inventory-tailscale-setup.service` oneshot runs the join and Serve steps once. It runs `tailscale up --hostname=drawing-staging --accept-dns=false` when node4 is not yet connected, then `tailscale serve --bg --yes 3002` when nothing is served on 443. After both succeed it writes `/var/lib/drawing-inventory-tailscale/configured` and skips on later boots and deploys. If a step cannot finish, the unit logs why, exits without failing the deployment, and runs again on the next boot or restart.

1. Choose how node4 joins the tailnet.
   - **Auth key (unattended).** In the Tailscale admin console, create an auth key tagged `tag:drawing-staging`. Store it as `auth_key` in `secrets/node4-tailscale.yaml` with `sops secrets/node4-tailscale.yaml` (`.sops.yaml` encrypts it for main and node4). The node4 configuration picks the file up when it exists.
   - **Interactive sign-in.** Without the secrets file, run `journalctl -u drawing-inventory-tailscale-setup` on node4 and open the sign-in link with an account authorized to enroll the server. Approve the device if required, then run `sudo systemctl restart drawing-inventory-tailscale-setup`.
2. In the tailnet policy, grant the staging testers' group access to `tcp:443` on this device. For example, tag node4 with `tag:drawing-staging` and add a grant with `src: ["group:drawing-testers"]`, `dst: ["tag:drawing-staging"]`, and `ip: ["tcp:443"]`. Define the group and tag ownership in the existing policy and check for broader rules that already allow access to this device.
3. Enable HTTPS certificates for the tailnet if the unit logs that Serve failed, then restart the unit. Use `tailscale serve status` on node4 to get the URL.
4. Have each tester connect their device to the tailnet, open `/docs` at that URL, and sign in to Drawing Inventory with their own account. Use the same HTTPS origin as the API base URL in the Android app.

To run the setup again, for example after changing the hostname, remove `/var/lib/drawing-inventory-tailscale/configured` and restart the unit.

If an earlier WAN test was configured, remove its upstream TCP 3002 forward and stale public DNS record. The existing WireGuard gateway can still be used for operator SSH.

### Verify access

On node4, `curl --fail-with-body http://127.0.0.1:3002/docs/openapi.yaml` should succeed. Use `ss -ltn 'sport = :3002'` to confirm the listener is on loopback, and `systemctl status drawing-inventory-tailscale-setup` to confirm the setup finished.

From an allowed Tailscale device, `/docs` should load and `/api/v1/me` should return `401` before sign-in. Sign in as a tester and verify `/api/v1/me` returns the expected role. From a device outside the tester grant, the Serve URL should be unreachable. Repeat the access check after a restart.

See the [Tailscale Serve guide](https://tailscale.com/docs/features/tailscale-serve) and [grant syntax](https://tailscale.com/docs/reference/syntax/grants).

## First administrator

The `drawing-inventory-create-admin.service` oneshot runs after the API starts. When the database has no administrator, it creates `admin@drawing-staging.local` with the password stored as `admin_password` in `secrets/node4-drawing-inventory-admin.yaml`. When an administrator already exists, it does nothing.

Read the password on a machine with the main age key using `sops -d --extract '["admin_password"]' secrets/node4-drawing-inventory-admin.yaml`. Share it only with operators. The API has no password change endpoint, and changing the secret does not update an existing account. Staging runs in password mode because node4 sets no Logto variables. Check the result with `journalctl -u drawing-inventory-create-admin`.

To create another administrator by hand, use the Rails executable from the package pinned in `hosts/node4/drawing-inventory.nix`. The task prompts for the password.

```sh
package=/nix/store/REPLACE_WITH_PINNED_PACKAGE
sudo systemd-run --pty --wait --collect --uid=drawing-inventory \
  --property=EnvironmentFile=/run/secrets/rendered/drawing-inventory.env \
  --property=DynamicUser=yes --property=StateDirectory=drawing-inventory \
  --property=StateDirectoryMode=0700 --property=UMask=0077 \
  --setenv=RAILS_ENV=production \
  --setenv=DATABASE_URL=sqlite3:///var/lib/drawing-inventory/production.sqlite3 \
  --setenv=DRAWING_INVENTORY_ADMIN_EMAIL=admin@example.com \
  "$package/bin/drawing-inventory-rails" users:create_admin
```

Run `journalctl -u drawing-inventory.service` on node4 to inspect service logs. Back up `/var/lib/drawing-inventory` for the database and uploaded PDFs.
