# Homelab GitOps (`homelab-gitops`)

Single-node bare-metal Kubernetes homelab running **Talos Linux** and **Flux v2** GitOps on an Intel N100 mini PC. Built to practice production-style infrastructure patterns—immutable OS, declarative networking, zero-trust ingress, automated secret management, private container supply chain, and encrypted off-site backups—under tight single-node hardware constraints.

---

## Architecture Overview

```mermaid
flowchart LR
    subgraph Control["GitOps & Supply Chain"]
        GH["GitHub (Public Infra Repo)"]
        FG["Forgejo (Private App Source)"]
        ZOT["Zot OCI Registry (Private)"]
        BW["Bitwarden Secrets Manager"]
    end

    subgraph Edge["Ingress & Access"]
        CF["Cloudflare Tunnel"]
        LAN["LAN Split DNS (Pi-hole + k8s-gateway)"]
        TS["Tailscale Operator"]
    end

    subgraph Cluster["Talos Linux v1.14 / Kubernetes v1.36 (Intel N100 · 32 GB RAM)"]
        FLUX["Flux Operator + SOPS/age"]
        ESO["External Secrets Operator"]
        ENVOY["Envoy Gateway (internal / external) + Cilium eBPF"]
        APPS["Workloads: Forgejo · Zot · Observability · Media · AI/Automation · Apps"]
        NVME["local-path NVMe Storage"]
    end

    R2["Cloudflare R2 (Restic Encrypted Backups)"]

    GH -->|"reconcile"| FLUX
    BW -->|"sync secrets"| ESO
    FG -->|"build & push"| ZOT
    ZOT -->|"digest-pinned pulls"| APPS
    FLUX --> APPS
    ESO --> APPS

    CF --> ENVOY
    LAN --> ENVOY
    TS --> APPS
    ENVOY --> APPS
    APPS --> NVME
    NVME -->|"nightly restic CronJobs"| R2
```

---

## Hardware & Core Stack

| Layer | Implementation |
|---|---|
| **Hardware** | Single-node bare-metal mini PC — Intel N100 (4 cores), 32 GB RAM, dedicated NVMe data disk |
| **Operating System** | [Talos Linux](https://www.talos.dev/) (`v1.14.8`, immutable, API-only, zero SSH) managed with `talhelper` |
| **Kubernetes** | `v1.36.7` |
| **GitOps** | [Flux v2 + Flux Operator](https://fluxcd.io/) (`kubernetes/flux/cluster`), automated PR diffs via `flux-local`, dependency updates via Renovate |
| **CNI & Networking** | [Cilium](https://cilium.io/) (`v1.20.5`, eBPF) + [Envoy Gateway](https://gateway.envoyproxy.io/) (`v1.10.0`, Gateway API `HTTPRoute`) |
| **DNS & Remote Access** | Split-horizon DNS (`Pi-hole` + `k8s-gateway`), `Cloudflare Tunnel` + `external-dns` (no HTTP/S port forwarding), `Tailscale` Operator |
| **TLS** | `cert-manager` automated wildcard certificates via Let's Encrypt DNS-01 (Cloudflare) |
| **Secrets** | [External Secrets Operator](https://external-secrets.io/) backed by Bitwarden Secrets Manager + [SOPS](https://github.com/getsops/sops) (`age`) for bootstrap secrets and encrypted ConfigMaps |
| **Private Dev / Registry** | Self-hosted [Forgejo](https://forgejo.org/) (Git) + [Zot](https://zotregistry.dev/) (OCI container registry) |
| **Storage & Backups** | `local-path-provisioner` (NVMe) + encrypted nightly `restic` CronJobs to Cloudflare R2 via shared Kustomize component |
| **Observability** | `kube-prometheus-stack` (Prometheus, Grafana, Alertmanager), `metrics-server`, Stakater `Reloader` |

---

## Key Engineering Decisions

### 1. Right-sizing for a 4-core N100: GitLab → Forgejo + Zot
- Originally ran self-hosted GitLab (12 pods, ~3.7 GiB RAM, pushing CPU requests past 90%).
- Migrated to single-pod **Forgejo** (SQLite, ~100 MiB RAM) paired with a lightweight **Zot** OCI registry, reclaiming ~3.5 GiB of RAM while retaining private Git hosting and container image storage.

### 2. Public GitOps Infra vs. Private Application Source
- Infrastructure manifests live publicly here with zero plaintext credentials (`${SECRET_DOMAIN}` substitution via Flux `postBuild`, Bitwarden ESO, and SOPS/age).
- Custom application source code and private agent configurations are separated into private Forgejo repositories, built into digest-pinned images in Zot, or SOPS-encrypted as `*.sops.yaml` ConfigMaps—enforced locally by [`.githooks/pre-commit`](./.githooks/pre-commit).

### 3. Split-Horizon Ingress & Zero-Trust Web Access
- No HTTP/S ports are forwarded on the home router (only dedicated UDP ports for game servers).
- **Envoy Gateway** separates web traffic into `envoy-internal` (LAN-only, resolved via split DNS with `Pi-hole` + `k8s-gateway`) and `envoy-external` (routed through **Cloudflare Tunnel** + `external-dns`), with **Tailscale Operator** providing encrypted remote access to private services.

### 4. Composable Off-Site Disaster Recovery
- Single-node NVMe storage means hardware failure loses local PVCs.
- Standardized encrypted off-site backups via a reusable Kustomize component ([`kubernetes/components/r2-backup`](./kubernetes/components/r2-backup)) that injects scoped Cloudflare R2 + `restic` credentials into any namespace for nightly CronJob snapshots (including SQLite WAL-safe snapshots for Forgejo).

---

## Deployed Workloads

| Category | Applications |
|---|---|
| **Cluster & GitOps** | `flux-operator`, `flux-instance`, `cilium`, `coredns`, `cert-manager`, `external-secrets`, `reloader`, `metrics-server`, `local-path-storage` |
| **Networking** | `envoy-gateway`, `cloudflare-tunnel`, `cloudflare-dns` (`external-dns`), `k8s-gateway`, `pihole`, `tailscale` |
| **Dev Platform** | `forgejo`, `zot` (OCI registry) |
| **Observability** | `kube-prometheus-stack` (Prometheus, Grafana, Alertmanager) |
| **AI & Automation** | Multi-agent workspace (`hermes`, `opencode`, `antigravity`), standalone `whisper.cpp` HTTP ASR service, `signal-cli`, headless `anki` sync API (Zot image) |
| **Media & Apps** | `jellyfin`, `sonarr`, `radarr`, `bazarr`, `prowlarr`, `vocard` (+ `lavalink` & `mongo`), `rustdesk`, `palworld` |

---

## Repository Layout

```text
.
├── bootstrap/                  # Initial helmfile + SOPS age bootstrap manifests
├── kubernetes/
│   ├── apps/                   # Applications organized by namespace/category
│   ├── components/             # Reusable Kustomize components (sops, r2-backup)
│   └── flux/cluster/           # Root Flux Kustomization (cluster-apps)
├── scripts/                    # Validation (dry-run.sh) and bootstrap helpers
├── talos/                      # Talos Linux patches, talconfig, and host configs
├── .github/workflows/          # PR validation & Flux diffs via flux-local
├── .githooks/                  # Pre-commit guardrails against plaintext leaks
└── .renovaterc.json5           # Automated Helm, container, and tool updates
```

---

## Validation & Local Tooling

Toolchain versions (`kubectl`, `helm`, `kustomize`, `kubeconform`, `sops`, `talosctl`, `talhelper`, `flux`, `task`) are pinned in [`.mise.toml`](./.mise.toml).

Before pushing any manifest change, run the local dry-run pipeline (renders Kustomize, pulls/lints Helm charts, and validates schemas with `kubeconform -strict` without touching the cluster):

```sh
scripts/dry-run.sh kubernetes/apps/<category>/<app>/app
```

---

## Credits

Originally bootstrapped from [onedr0p/cluster-template](https://github.com/onedr0p/cluster-template) and adapted extensively for single-node bare-metal operation.
