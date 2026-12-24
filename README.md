# homelab

OpenTofu provisions a 3-node k3s cluster on Proxmox running dufs with NAS-backed files, a Cloudflare Tunnel, and Flux-managed monitoring.

For the full first-time procedure from bare-metal setup through Flux deployment,
see the [deployment runbook](./RUNBOOK.md).

- `infra/`: Ubuntu 24.04 VMs and k3s (all three are servers with embedded etcd)
- `apps/`: dufs, cloudflared, and monitoring manifests, deployed by Flux
- `clusters/homelab/`: what Flux syncs

Monitoring uses Prometheus for metrics, Loki for container logs, Grafana for
dashboards, and Grafana Alloy on each node to collect logs. Prometheus and Loki
use local `local-path` volumes with seven-day retention; Grafana is available
on the LAN through the k3s nodes on port 3000. See the [runbook](./RUNBOOK.md)
for access and storage limitations.

## Prerequisites

On your workstation, install OpenTofu (>= 1.8), `ssh` with an active ssh-agent, and `kubectl`. The Flux setup also needs `flux`, `sops`, `age`, and `openssl`.

1. Proxmox 8.4 or newer. Enable content types on `local` (this replaces the list, so check yours first):
   `pvesm set local --content iso,vztmpl,backup,import,snippets`
2. API token (on the Proxmox host): `pveum user token add root@pam tofu --privsep 0`
3. Root SSH to Proxmox with your key loaded in ssh-agent.
4. NAS: a TrueNAS NFSv4.1 export with the dufs ACL and Mapall settings described in the [runbook](./RUNBOOK.md).

## Deployment and operations

Follow the [deployment runbook](./RUNBOOK.md) for first-time hardware setup,
NAS permissions, provisioning, Flux bootstrap, and routine operations.

The dufs origin uses plain HTTP. Keep port 5000 on the LAN and use the
Cloudflare Tunnel or another trusted TLS proxy for external access. Back up
Terraform state, the age private key, and NAS data securely; never commit the
local state, kubeconfig, variables file, or age private key.

The dufs `/public` directory is readable without authentication through the
public hostname. Anyone who can reach that hostname can download its contents;
do not store sensitive files there.
