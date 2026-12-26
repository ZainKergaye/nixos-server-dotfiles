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

## Access the API

Outside users can use [the public API docs](https://drawings.kergaye.com:3002/docs) once the firewall path and certificate are ready. Cloudflare DDNS maintains a DNS-only IPv4 record for `drawings.kergaye.com`. Caddy on `main` serves HTTPS on TCP port 3002 and proxies requests to node4. The node4 firewall accepts backend traffic from `main`.

If `main`'s WAN interface is behind another router, forward TCP port 3002 on that router to TCP port 3002 on `main`'s WAN IPv4 address. ACME validates the certificate through Cloudflare DNS.

For direct access over the homelab LAN or VPN, forward node4's loopback port over SSH and open [the local API docs](http://127.0.0.1:3002/docs).

```sh
ssh -N -L 3002:127.0.0.1:3002 server@10.10.10.14
```

Create the first administrator on node4 and use the Rails executable from the package pinned in `hosts/node4/drawing-inventory.nix`. The task prompts for the password.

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
