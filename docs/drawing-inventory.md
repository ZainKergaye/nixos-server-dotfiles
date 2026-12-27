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

1. On node4, run `sudo tailscale up --hostname=drawing-staging --accept-dns=false` and open the sign-in link with an account authorized to enroll the server in the team's tailnet. Approve the device if required. Node4 keeps using its existing DNS.
2. In the tailnet policy, grant the staging testers' group access to `tcp:443` on this device. For example, tag node4 with `tag:drawing-staging` and add a grant with `src: ["group:drawing-testers"]`, `dst: ["tag:drawing-staging"]`, and `ip: ["tcp:443"]`. Define the group and tag ownership in the existing policy and check for broader rules that already allow access to this device.
3. Run `sudo tailscale serve --bg 3002` on node4. Enable tailnet HTTPS when prompted, then use `tailscale serve status` to get the URL. The background configuration survives a restart.
4. Have each tester connect their device to the tailnet, open `/docs` at that URL, and sign in to Drawing Inventory with their own account. Use the same HTTPS origin as the API base URL in the Android app.

If an earlier WAN test was configured, remove its upstream TCP 3002 forward and stale public DNS record. The existing WireGuard gateway can still be used for operator SSH.

### Verify access

On node4, `curl --fail-with-body http://127.0.0.1:3002/docs/openapi.yaml` should succeed. Use `ss -ltn 'sport = :3002'` to confirm the listener is on loopback.

From an allowed Tailscale device, `/docs` should load and `/api/v1/me` should return `401` before sign-in. Sign in as a tester and verify `/api/v1/me` returns the expected role. From a device outside the tester grant, the Serve URL should be unreachable. Repeat the access check after a restart.

See the [Tailscale Serve guide](https://tailscale.com/docs/features/tailscale-serve) and [grant syntax](https://tailscale.com/docs/reference/syntax/grants).

## Create the first administrator

On node4, use the Rails executable from the package pinned in `hosts/node4/drawing-inventory.nix`. The task prompts for the password.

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
