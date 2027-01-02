# LAN service template

`main` is the LAN router, DNS resolver, and HTTP reverse proxy.  The node
addresses are intentionally static:

| Host | Address | Direct DNS name |
| --- | --- | --- |
| main | `10.10.10.1` | `main.s` |
| node1 | `10.10.10.11` | `node1.s` |
| node2 | `10.10.10.12` | `node2.s` |
| node3 | `10.10.10.15` | `node3.s` |
| node4 | `10.10.10.14` | `node4.s` |

The direct names come from `router.lanHosts` in `nixos-modules/router/default.nix`;
each node's address is set by `lanNode.address` in its `hosts/<host>/configuration.nix`.

## Adding a web service

Add a hostname-to-upstream route under `reverse_proxy.routes` in
`hosts/main/configuration.nix`:

```nix
reverse_proxy.routes = {
  "immich.s" = "10.10.10.15:2283";
  "homebridge.s" = "10.10.10.11:8581";
  # "service.s" = "10.10.10.12:PORT";
};
```

After rebuilding `main`, Blocky resolves each service name to `10.10.10.1`
and Caddy forwards the HTTP request to its assigned node and port.  The direct
node names still resolve to their respective node addresses.

Caddy listens only on `10.10.10.1`, and the firewall permits port 80 only from
`10.10.10.0/24`; these routes are therefore unavailable from the WAN.  This
template is HTTP-only by design.  Add internal TLS later only after deciding
how clients will trust Caddy's local CA.

## Monitoring

Every host runs the Prometheus node exporter on port `9100`.  Its firewall rule
only permits the collector on `main` (`10.10.10.1`).  `main` runs the single
Prometheus server and Grafana; Grafana uses the local Prometheus datasource, so
all hosts are available from one dashboard.  Grafana listens on port `3000`.
Use `http://grafana.s` from the LAN; Caddy exposes it through the existing
LAN-only reverse proxy rule.

To add a metrics-capable service, expose its Prometheus endpoint, append a
scrape job in `nixos-modules/prometheus/default.nix`, and contribute its JSON
dashboard through `grafana.dashboards`.  The dashboard is then provisioned
automatically on `main`.

## Scrypted and HomeKit Secure Video

`node1` runs Scrypted at `http://scrypted.s`; its direct HTTPS endpoint is
also available at `https://10.10.10.11:10443` with a self-signed certificate.
Scrypted is intentionally reachable without its own login. It is available
from `10.10.10.0/24`, connected WireGuard clients (`10.100.0.0/24`), and the
trusted home network (`10.0.0.0/24`) connected to `main`'s WAN interface.
`main` forwards only that network's traffic addressed to Node 1 and reflects
mDNS between its WAN and server LAN interfaces, which permits HomeKit discovery
and its dynamic accessory ports without opening other LAN hosts to the WAN.

For home-network devices to reach the advertised `10.10.10.11` address, the
upstream home router must have a static route for `10.10.10.0/24` via `main`'s
WAN address. This route is required for HomeKit Secure Video as well as the
Scrypted web UI; mDNS reflection alone provides discovery but cannot route the
subsequent unicast connections.

The Scrypted container retains only its configuration, plugins, and HomeKit
pairings in `/var/lib/scrypted`. It has no `/nvr` mount and no NVR recording
storage configured, so it does not retain camera footage. Do not install or
enable the Scrypted NVR plugin. With a HomePod or Apple TV hub, HomeKit Secure
Video uploads the recordings to Apple instead.

After deploying Node 1, add the camera in the Scrypted management console:

1. Install the `RTSP` plugin (or the Amcrest plugin if the specific Lorex model
   is supported), then add the Lorex camera using its `rtsp://...` URL.
2. Assign both the main stream and substream when the camera offers them; use
   the lower-resolution substream for motion analysis.
3. Install and enable the `HomeKit` plugin for the camera, scan that camera's
   pairing QR code in Apple Home, then select **Stream & Allow Recording**.

The Lorex RTSP IP/URL is deliberately not committed here: it is camera-specific
and commonly embeds credentials. Keep it in Scrypted's local configuration
rather than Git.

## Router alerts

`main` sends router and Suricata alerts through its self-hosted ntfy service.
With WireGuard connected, subscribe to the `router-alerts` topic at
`http://10.100.0.1:2586` in the ntfy mobile app. The server is reachable only
through the authenticated WireGuard interface; ntfy forwards a poll request to
its upstream relay so iOS receives prompt notifications, then the phone fetches
the alert details through the VPN.

## Homebridge

`node1` also runs Homebridge. Its management UI is available at
`http://homebridge.s` from the server LAN and directly at
`http://10.10.10.11:8581` from the LAN, WireGuard, or trusted home network on
the WAN side. Its HomeKit mDNS and dynamic accessory ports follow the exact
same policy as Scrypted: `main` forwards only WAN traffic destined for Node 1
and reflects mDNS between the WAN and server LAN. The upstream static route
for `10.10.10.0/24` described above is therefore required here too.

Homebridge stores its UI configuration, HomeKit pairings, and installed plugins
in `/var/lib/homebridge`. Install and configure plugins through the Homebridge
UI; this state remains available across NixOS rebuilds.

## Immich

`node3` runs authenticated Immich at `http://immich.s` on the LAN and
directly at `http://10.10.10.15:2283` from connected WireGuard clients. The
service is not exposed on the WAN. Register the first account through the
**Getting Started** page; that account becomes the administrator. Do not
disable Immich authentication.


Immich stores originals, generated thumbnails/transcodes, and its automatic
database dumps below `/var/lib/immich`. Node 3 mounts the NAS's NFSv4 export
`10.10.10.39:/Docker` on demand at `/mnt/immich-backup` and runs Borg daily at
03:30, retaining 7 daily, 4 weekly, and 12 monthly archives. The repository is
initialized automatically at `/mnt/immich-backup/immich-node3-backup`. The NFS
server, export, mount point, and repository directory are configurable through
`immich.backup.nfsServer`, `immich.backup.nfsExport`,
`immich.backup.mountPoint`, and `immich.backup.repositoryName`.

The default Borg mode is unencrypted because the NAS is on the trusted LAN.
To encrypt archives, set `immich.backup.borgEncryptionMode` and provide
`immich.backup.borgPassCommand` pointing to a separately provisioned secret
file; never place the passphrase in Git.

### Initial 30 GB import

Upload from the computer that currently holds the library rather than copying
files into `/var/lib/immich`. After creating an API key in **Account Settings →
API Keys**, run the current Immich CLI on that computer:

```sh
npm install -g @immich/cli
immich login http://10.10.10.15:2283/api YOUR_API_KEY
immich upload --dry-run --recursive /path/to/photo-library
immich upload --recursive /path/to/photo-library
```

Use the Node 3 address over WireGuard when importing remotely. The CLI hashes
files and Immich deduplicates them, so retries are safe; keep the source copy
until the import and off-node backup have both been verified.

## UPS shutdown coordination

The USB-connected CyberPower CP1500C is served by NUT on `main`. Every node
runs a NUT secondary monitor, so a low-battery or forced-shutdown event causes
each protected host to shut down cleanly. NUT port `3493` is LAN-only; its
Prometheus exporter is local to `main`.

The shared NUT monitor password is stored in `secrets/ups.yaml`, encrypted by
SOPS to every host's SSH-derived age recipient. SOPS materializes it only at
runtime; do not create or copy a plaintext `/etc/nut/ups-monitor-password`
file. Deploy `main` first, then the clients. On `main`, run
`upsc UPS-1@localhost`; it should report `ups.status: OL` while utility power
is present.

## Router monitoring and logs

The router's node exporter feeds the **Router Overview** Grafana dashboard with
LAN/WAN traffic, interface errors and drops, conntrack use, uptime, and the
state of DNS/DHCP/proxy services. The router also retains its journal for up to
30 days (or 1 GiB). Refused inbound TCP connection attempts are recorded in
the kernel journal without enabling noisy per-packet logging:

```sh
sudo journalctl -k -g 'refused connection' --since today
sudo journalctl -u dnsmasq -u blocky --since today
```

## Intrusion detection

Suricata runs in IDS mode on the router WAN interface. It inspects inbound and
outbound Internet traffic with the maintained Suricata rule sources, including
known command-and-control and malware indicators. It does **not** drop traffic
inline; detection is safer for the current router because a false positive
cannot break a client connection. Rules update daily and Suricata reloads them
automatically.

Inspect concise alerts and structured events on `main` with:

```sh
sudo tail -F /var/log/suricata/fast.log
sudo journalctl -u suricata -u suricata-update --since today
```

The Router Overview dashboard includes Suricata's service health. Add inline
IPS blocking only after reviewing alerts and selecting a conservative allow/
drop policy for this network.

## Remote access with WireGuard

`main` provides a full-tunnel WireGuard gateway on UDP port `51820`. VPN
clients receive an address in `10.100.0.0/24`, can reach `main` and every
`10.10.10.0/24` LAN node, and send Internet traffic through the router's WAN
NAT. The server key is generated at `/var/lib/wireguard/server.key`; it is not
stored in Git.

Add each outside device to `wireguardGateway.peers` in
`hosts/main/configuration.nix`, with its generated public key and a unique
address such as `10.100.0.2/32`. After deploying `main`, obtain the server
public key with `sudo wg show wg0 public-key`. A full-tunnel client profile
uses `AllowedIPs = 0.0.0.0/0`, `DNS = 10.10.10.1`, and endpoint
`<your-public-DNS-or-IP>:51820`.

If the WAN is behind another ISP router, forward UDP port `51820` to `main`.
Check a connected client with `sudo wg show` on `main`; it should show a recent
handshake and transfer counters.

WireGuard peer metrics are collected locally by Prometheus and shown in the
**WireGuard Overview** Grafana dashboard: configured-peer count, time since
each peer's latest handshake, and per-peer upload/download rates. The exporter
only listens on `127.0.0.1:9586`.

## Node3 coding-agent services

`node3` runs the private coding-agent stack. Ollama uses its Vulkan backend and
only the Tesla P4 (`GGML_VK_VISIBLE_DEVICES=1`), avoiding the broken CUDA 12.9
package path in the current Nixpkgs revision; it declaratively downloads
`qwen3:8b`, a newer tool-capable model that fits alongside the configured
24k-token context cache in the Tesla P4's 8 GiB of VRAM. Its API and the
LiteLLM OpenAI-compatible gateway both
listen only on loopback. OpenHands Agent Canvas is the LAN/WireGuard-facing
entry point at `http://ai.s/canvas`, routed through Caddy on `main`. Canvas,
its Agent Server, and automation service run in one container; the Agent
Server is seeded with the local LiteLLM profile declaratively. The profile
persists its fixed internal gateway credential, so Canvas does not request an
LLM key after a session timeout or container restart. This is not a
hosted-provider credential.

The previous `qwen2.5-coder:7b` gateway model name remains a compatibility
alias for Qwen3. This lets saved Canvas conversations and browser state from
before the upgrade continue without an invalid-model error.

Add hosted models through `codingAgent.additionalModels` and put their provider
keys in a root-readable environment file referenced by
`codingAgent.litellmEnvironmentFile`. For example, a LiteLLM model can use
`api_key = "os.environ/OPENAI_API_KEY"`; do not put that key in Nix source.

`/var/lib/coding-agent/workspaces` stores Canvas conversations, profiles,
encrypted settings, and automation state, and is owned by the dedicated
`coding-agent` user. No container socket is exposed to an agent: use a remote
sandbox runtime before enabling unattended OpenHands jobs.

## Continuous deployment with Comin

Every host runs Comin in pull mode. It polls the repository's `master` branch
every 60 seconds and switches to the matching `nixosConfigurations.<hostname>`
output, so a merge to `master` reaches every affected host within about a
minute. Each host also watches its own `testing-<hostname>` branch (for example
`testing-node4`) and deploys it in test mode: the configuration is activated
but not made the boot default, so a reboot returns the host to `master`.
Comin retains recent successful and bootable deployments, so a failed commit
does not replace the current system. Its Prometheus exporter is exposed
only to the central collector on port `4243`; Grafana provisions a **Comin
Deployments** dashboard for exporter availability, each host's last reported
commit and deployment status, and fetch results grouped by remote and status.

The configured repository URL is the public HTTPS GitHub URL. If this
repository is private, override `cominDeployment.repository` with an
authenticated transport and provision its credentials on every host before
enabling Comin.

### Weekly worker reboots

`weekly-worker-maintenance.timer` on `main` starts on Sundays at 05:00
America/Denver. If a worker reports a pending Comin reboot, the service posts
to the existing `router-alerts` ntfy topic five minutes before starting the
sequence. The workers are checked in order from `node1` through `node4`.
`main` is rebooted manually when local recovery access is available.

Each worker rechecks its Comin state and boot profile before scheduling the
reboot. `node3` also checks for a running or queued Immich Borg backup. A
confirmed skip allows the sequence to continue. After scheduling a reboot,
the coordinator waits for the new boot ID, the expected Comin profile, the
exporter, and the application units that were active beforehand. A failed
recovery stops the sequence and sends an ntfy alert. Missed timer runs wait
for the next Sunday.

Check the timer and journal on `main` with
`systemctl list-timers weekly-worker-maintenance.timer` and
`journalctl -u weekly-worker-maintenance.service`. If a reboot was started
but recovery could not be confirmed, the service keeps
`/var/lib/weekly-worker-maintenance/pending-worker`. Verify the named worker
and its services before clearing that file as root to let the next window
proceed.
