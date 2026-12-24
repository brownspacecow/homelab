# Homelab deployment runbook

This runbook covers a new deployment from bare-metal Proxmox through the k3s
cluster, NFS-backed dufs service, Cloudflare Tunnel, monitoring stack, and Flux
reconciliation.
It describes this repository's current design; hardware-specific firmware and
network settings may differ.

## Architecture and requirements

- One Proxmox VE host runs three Ubuntu 24.04 VMs: `k3s-1`, `k3s-2`, and
  `k3s-3`. All three are k3s server nodes with embedded etcd.
- OpenTofu provisions each VM with 2 CPU cores, 4 GiB RAM, and a 40 GiB disk
  by default. Allow additional RAM and disk for Proxmox itself.
- The dufs deployment has three replicas and requires one pod per node.
  Persistent files live on a TrueNAS NFSv4.1 export.
- The dufs admin account has authenticated read-write access. Anonymous users
  can read only the `/public` directory.
- Flux deploys Prometheus, Loki, Grafana, and Grafana Alloy for cluster metrics
  and container logs. Prometheus and Loki use node-local `local-path` volumes.
- Flux watches the `main` branch and deploys manifests under `apps/`.
- cloudflared connects to a remotely managed Cloudflare Tunnel.
- The three VMs share one physical host. This is resilient to an individual VM
  failure, not to a Proxmox host or NAS failure.

## 1. Prepare the Proxmox host

1. Enable hardware virtualization (Intel VT-x or AMD-V) in firmware.
2. Install Proxmox VE 8.4 or newer on the server. Configure a management
   address and a Linux bridge named `vmbr0` connected to the LAN.
3. Confirm the storage IDs used by this configuration exist:
   - `local` for the Ubuntu image and cloud-init snippets.
   - `local-lvm` for VM disks.
4. The `local` storage must allow the `import` and `snippets` content types.
   Check its existing content types in Proxmox first. The following command
   replaces the list, so preserve any types you already need:

       pvesm set local --content iso,vztmpl,backup,import,snippets

5. Add your workstation's SSH public key to root's `authorized_keys` on
   Proxmox. Load the corresponding private key into `ssh-agent` on the
   workstation and verify `ssh root@<proxmox-address>` works without a
   password prompt.
6. Create the API token on the Proxmox host:

       pveum user token add root@pam tofu --privsep 0

   Save the returned token secret securely. With `--privsep 0`, the token
   inherits the user's permissions; this example uses root, so protect it
   accordingly.

## 2. Prepare the TrueNAS NFS share

The Windows-style path `\\<nas-address>\external` is the SMB share name. The
NFS client needs the exported filesystem path, currently configured in
[apps/dufs/storage.yaml](./apps/dufs/storage.yaml).

For the current TrueNAS setup:

1. Confirm the NFS export points to the `external` dataset and uses NFSv4.1.
2. Create a local user and primary group named `dufs-nfs`. Disable SMB access,
   shell, and SSH access. NFS does not use this account's password; if the
   TrueNAS user form requires one, use a unique random password and do not
   enable SMB login.
3. Edit the NFS share:
   - Set **Allowed Hosts** to the three node addresses configured in
     `infra/terraform.tfvars` (`node_ips`).
   - Leave **Read Only** disabled.
   - Set **Mapall User** to `dufs-nfs` and **Mapall Group** to `dufs-nfs`.
   - Leave **Maproot** unset.
4. Before changing dataset permissions, take a snapshot of `external`.
5. In **Storage > Datasets > external > Edit ACL**, preserve the existing ACL
   entries so SMB access remains intact. Add an **Allow** entry for user
   `dufs-nfs` with **Modify** permissions and **File Inherit** plus
   **Directory Inherit**. Apply the entry recursively to the existing contents
   of `external`. Do not replace the ACL with a preset or change the dataset
   owner. This gives dufs access to existing and newly created content.
6. The dufs app allows uploads and deletes. Granting it Modify access to this
   existing share means it can modify or delete its contents. Keep NAS
   snapshots enabled and only use this share if that access is intended.

Before deploying the app, test an actual create/delete operation from the
cluster as the same UID/GID used by dufs (`1000:1000`). Replace the NFS server
and path below if they differ from `storage.yaml`:

    kubectl apply -f - <<'YAML'
    apiVersion: v1
    kind: Pod
    metadata:
      name: nfs-permission-check
      namespace: default
    spec:
      restartPolicy: Never
      securityContext:
        runAsUser: 1000
        runAsGroup: 1000
      containers:
        - name: check
          image: busybox:1.36
          command: ["sh", "-ec"]
          args:
            - |
              file="/mnt/nas/.dufs-check-$(date +%s)-$$"
              trap 'rm -f "$file"' EXIT
              printf 'NFS permission test\n' > "$file"
              test -s "$file"
              rm "$file"
              test ! -e "$file"
              echo "NFS create/delete passed"
              sleep 300
          volumeMounts:
            - name: nas
              mountPath: /mnt/nas
      volumes:
        - name: nas
          nfs:
            server: <nas-ip>
            path: <nfs-export-path>
    YAML

    kubectl wait --for=condition=Ready pod/nfs-permission-check --timeout=120s
    kubectl logs pod/nfs-permission-check
    kubectl delete pod nfs-permission-check

The log must show `NFS create/delete passed`. If the pod does not become Ready,
inspect it with `kubectl describe pod nfs-permission-check` before continuing.

## 3. Prepare the workstation and repository

Install these tools on the workstation:

- OpenTofu 1.8 or newer
- `ssh` and `ssh-agent`
- `kubectl`
- `flux`
- `sops`
- `age`
- `openssl`

Clone this repository (or use your existing working copy), check out `main`,
and confirm `origin` points to the GitHub repository Flux will watch. Load your
SSH key into the agent:

    ssh-add ~/.ssh/id_ed25519
    ssh root@<proxmox-address>

Use the public key, not the private key, in the OpenTofu variables.

## 4. Configure OpenTofu and create the VMs

From the repository root:

    cp infra/terraform.tfvars.example infra/terraform.tfvars

Edit `infra/terraform.tfvars` with your environment values:

- `proxmox_endpoint`: Proxmox API URL, including port 8006.
- `proxmox_api_token`: the token ID and secret returned by `pveum`.
- `proxmox_node`: the Proxmox node name.
- `gateway` and `dns_servers`: reachable LAN settings.
- `node_ips`: exactly three unused static addresses in CIDR notation, outside
  the DHCP pool. Reserve them and allow them to reach the NAS.
- `ssh_public_key`: the workstation's public SSH key.

The defaults use `local-lvm` for VM disks, `local` for image/snippets, and
`vmbr0` for the network bridge. Change these in the variables file only if
your Proxmox storage IDs or bridge differ.

The local `.gitignore` excludes `terraform.tfvars`, Terraform state, plans,
`kubeconfig`, and the age private key. Do not remove those ignore rules or
commit those files.

Create the VMs:

    cd infra
    tofu init
    tofu validate
    tofu plan
    tofu apply

Review the plan before confirming `tofu apply`. Cloud-init installs the QEMU
guest agent, NFS client, and k3s. Allow several minutes for all three nodes to
finish bootstrapping.

Generate the kubeconfig. From `infra`, print the command:

    tofu output -raw kubeconfig_command

Review and run the printed command. It retrieves the k3s kubeconfig from
`k3s-1` and writes `../kubeconfig`. Return to the repository root and verify
the cluster:

    cd ..
    export KUBECONFIG="$PWD/kubeconfig"
    kubectl get nodes

Do not continue until all three nodes show `Ready`. The kubeconfig contains
cluster credentials; it is gitignored and should stay private. The generated
command sets umask `077`, creating the file with owner-only permissions.

## 5. Prepare SOPS secrets and the Cloudflare Tunnel

The private age key is deliberately not in Git. Restore the original
`age.agekey` from your secure backup before working with existing encrypted
secrets. Verify that both secrets decrypt without printing their contents:

    SOPS_AGE_KEY_FILE=age.agekey sops --decrypt apps/dufs/secret.sops.yaml >/dev/null
    SOPS_AGE_KEY_FILE=age.agekey sops --decrypt apps/cloudflared/secret.sops.yaml >/dev/null
    SOPS_AGE_KEY_FILE=age.agekey sops --decrypt apps/monitoring/secret.sops.yaml >/dev/null

If a new dufs password is needed, run `./scripts/make-secrets.sh` from the
repository root and enter the password when prompted. The script creates an
age key only if one is absent, writes `.sops.yaml`, and encrypts the dufs
secret. It does **not** recreate the cloudflared secret. Do not run it on a
fresh clone before restoring the original age key: it would create a different
key, and the existing cloudflared secret would no longer decrypt.

If the age key has been lost, recover it from backup before proceeding. If no
backup exists, create a new key and re-encrypt or recreate **both** encrypted
secrets before committing; the old ciphertext cannot be recovered with a new
key.

In Cloudflare:

1. Create a remotely managed Tunnel.
2. Configure its public hostname to route to
   `http://dufs.dufs.svc.cluster.local:5000`.
3. Update `TUNNEL_TOKEN` in the encrypted
   `apps/cloudflared/secret.sops.yaml` with:

       sops apps/cloudflared/secret.sops.yaml

4. Save the file and verify it still decrypts with the backed-up age key.

The public hostname and tunnel token must belong to the same Cloudflare
Tunnel. The token is encrypted in Git; never commit a plaintext token.
Dufs allows unauthenticated read-only access to `/public`; anything placed
there can be downloaded by anyone who can reach the public hostname. Keep
sensitive files outside that directory.

## 6. Commit the application configuration

Review the configured NAS path in `apps/dufs/storage.yaml`, the Cloudflare
tunnel secret, and the static node IPs. Check that local credentials and state
are ignored:

    git check-ignore age.agekey kubeconfig infra/terraform.tfstate infra/terraform.tfvars

Stage the intended source files and inspect the staged list before committing:

    git add .gitignore .sops.yaml README.md RUNBOOK.md apps clusters infra scripts
    git status --short
    git diff --cached --check
    git diff --cached --name-only
    git commit -m "Add homelab infrastructure and apps"
    git push origin main

Do not proceed if the staged file list contains `age.agekey`, `kubeconfig`,
Terraform state, local `terraform.tfvars`, or any plaintext secret. The
encrypted `*.sops.yaml` files and `.terraform.lock.hcl` are intended to be
committed.

## 7. Bootstrap Flux

From the repository root, with the cluster kubeconfig active:

    export KUBECONFIG="$PWD/kubeconfig"
    kubectl get namespace flux-system >/dev/null 2>&1 || kubectl create namespace flux-system
    kubectl -n flux-system create secret generic sops-age --from-file=age.agekey \
      --dry-run=client -o yaml | kubectl apply -f -

Provide a GitHub token with access to the repository without putting it in
shell history:

    read -rsp "GitHub token: " GITHUB_TOKEN
    echo
    export GITHUB_TOKEN
    flux bootstrap github --owner=brownspacecow --repository=homelab \
      --branch=main --path=clusters/homelab --personal
    unset GITHUB_TOKEN

If using a fork, change the owner and repository to match it. Flux bootstrap
commits its generated manifests to the repository. Then update the local
checkout and check reconciliation:

    git pull --ff-only
    flux get sources git -A
    flux get kustomizations -A

The source and `flux-system` Kustomization should report `Ready=True`. Flux
polls Git automatically; after subsequent commits and pushes to `main`, it
reconciles the manifests without another bootstrap.

Do not run bootstrap again on a cluster that already has Flux installed.

## 8. Verify the deployment

Check the app workloads and storage:

    kubectl -n dufs get pods,pvc,svc
    kubectl -n cloudflared get pods
    kubectl -n flux-system get kustomizations

Expected:

- `dufs-nas` PVC is `Bound`.
- Three dufs pods are Ready, one on each node.
- Two cloudflared pods are Ready.
- The `dufs` LoadBalancer service is available on port 5000.
- The Flux `monitoring` Kustomization becomes Ready after the monitoring charts
  and workloads are reconciled.

Test dufs from the LAN:

    curl -I http://<node-ip>:5000

Use the configured Cloudflare hostname for external access. Do not expose port
5000 directly to the internet; the dufs origin is plain HTTP.

For reconciliation errors, inspect pod events and Flux logs:

    kubectl -n dufs describe pod <dufs-pod>
    flux logs --all-namespaces --level=error

## 9. Monitoring

Flux installs kube-prometheus-stack, Loki in single-replica monolithic mode,
and Grafana Alloy as a DaemonSet. Prometheus collects Kubernetes and node
metrics; Alloy collects pod logs from its own node and sends them to Loki.
Grafana has Prometheus and Loki data sources provisioned.

Check the workloads and storage:

    kubectl -n monitoring get pods,pvc,svc -o wide
    flux get kustomizations -A

Grafana is exposed by the k3s ServiceLB on port 3000. Use a node's LAN address
from `kubectl get nodes -o wide`, for example `http://192.168.7.101:3000`.
It is not routed through the Cloudflare Tunnel. The username is `admin`; view
the generated password locally with:

    SOPS_AGE_KEY_FILE=age.agekey sops --decrypt apps/monitoring/secret.sops.yaml

Keep the decrypted password private. In Grafana, use the Prometheus data
source for metrics and the Loki data source (for example, select a namespace
and pod in Explore) for container logs.

Prometheus retains metrics for seven days, with an 8 GiB PVC and a 6 GB
retention-size limit. Loki retains logs for seven days on a 4 GiB PVC. Grafana
uses a 1 GiB PVC. These volumes use k3s `local-path`; they are tied to the
node where each volume is created and are not replicated or backed up. A node
failure can interrupt monitoring, and loss of that node's disk can lose that
component's history. Keep an eye on node disk usage, especially if workloads
produce more logs than expected.

## 10. Routine changes and recovery

- For app changes, commit and push to `main`. To reconcile immediately:

      flux reconcile source git flux-system
      flux reconcile kustomization flux-system --with-source

- To change the dufs password, rerun `./scripts/make-secrets.sh` with the
  backed-up age key, commit the new encrypted secret, and restart dufs after
  Flux applies it:

      kubectl -n dufs rollout restart deployment dufs

- To rotate the Cloudflare token, edit the encrypted secret with `sops`, then
  commit and push.
- Back up `infra/terraform.tfstate` securely; it contains the k3s join token.
  Back up `age.agekey` separately; it is required to decrypt the secrets.
- Cloud-init runs only on first boot. After changing cloud-init or the k3s
  version, replace affected VMs. For example, replace `k3s-1` with:

      cd infra
      tofu apply -replace='proxmox_virtual_environment_vm.k3s["k3s-1"]'

- All VMs share one Proxmox host, and dufs data lives on one NAS. Back up the
  NAS independently and keep snapshots enabled.
