# grafana-node-exporter-ubuntu

Monitors Ubuntu hosts (CPU, RAM, swap, storage, NVIDIA GPU) with **node_exporter** and shows everything as
`bargauge` panels in the **existing kube-prometheus-stack** Grafana, plus a separate alert-status panel
(solid green bar per host, solid red as soon as a *critical* alert fires).

Helm release name: `grafana-node-exporter-ubuntu`, namespace `monitoring`.

```
Ubuntu host: node_exporter :9100  <--HTTP /metrics--  Prometheus (ScrapeConfig)
  └─ textfile collector                                   │  rules -> Alertmanager
       └─ nvidia-smi timer (GPU hosts)                    ▼
                                                 Grafana (dashboard ConfigMap, sidecar)
```

Unlike the SNMP variant there is **no exporter pod and no credentials**: `node_exporter` runs on each Ubuntu host
and Prometheus scrapes it directly. The chart contains a `ScrapeConfig`, a `PrometheusRule` and the dashboard
ConfigMap (`grafana_dashboard: "1"`). It does **not** deploy Prometheus, Alertmanager or Grafana.

## Layout

```
hosts.yaml                 # targets (name, IP, gpu true/false), nodeExporterPort, scrapeSource; used by Ansible AND Helm
ansible/                   # role `node_exporter`: apt package, listen port, textfile dir, GPU timer, ufw rule, self-test
helm-chart/                # chart (values.yaml holds alert thresholds and the storage filter)
.gitea/workflows/deploy.yaml
.gitea/workflows/destroy.yaml
```

## One-time setup

No new OpenBao secret and no policy change: the workflows only read `homelab/data/microk8s` (kubeconfig) and
`homelab/data/ansible` (key `ssh_private_key`), which already exist.

1. **Edit `hosts.yaml`**: your Ubuntu IPs, `gpu: true` where an NVIDIA driver is installed.
   Ansible connects as user `ansible` over SSH and needs passwordless sudo on those hosts.
2. **Gitea:** create the repo, push, and make sure the org secrets `VAULT_ADDR`, `VAULT_ROLE_ID`,
   `VAULT_SECRET_ID` are available to it.
3. **kube-prometheus-stack** must already be running in `monitoring` with the ScrapeConfig CRD
   (`kubectl get crd scrapeconfigs.monitoring.coreos.com`). The chart labels its ScrapeConfig and
   PrometheusRule `release: kube-prometheus-stack` (value `prometheusRelease`) so the default selectors pick them up.

## Deploy / destroy

* **Deploy:** push to `main` (touching `helm-chart/`, `ansible/` or `hosts.yaml`) or run
  *Actions → Deploy grafana-node-exporter-ubuntu*. The manual run has a `configure_hosts` checkbox to skip Ansible.
  Order: OpenBao login → Ansible on the hosts → `helm upgrade --install`.
* **Destroy:** *Actions → Destroy grafana-node-exporter-ubuntu*, type `destroy`. Removes the release (ScrapeConfig,
  rules, dashboard). It does **not** uninstall node_exporter from the hosts.

## What Ansible does on each host

* Installs the Ubuntu package `prometheus-node-exporter` and sets
  `ARGS` in `/etc/default/prometheus-node-exporter` (listen port, textfile directory).
  **This overwrites that file**, so manual changes there are lost.
* GPU hosts: installs `/usr/local/bin/nvidia-gpu-textfile.sh` and a systemd timer (every 15s) that writes
  `/var/lib/prometheus/node-exporter/nvidia_gpu.prom` for node_exporter's textfile collector. Non-GPU hosts get
  the timer and file removed.
* Opens the exporter port with ufw for the MicroK8s node only (if ufw is active).
* Self-test: `GET http://localhost:<port>/metrics` must return `node_cpu_seconds_total`.

Manual equivalent (no Ansible):

```bash
sudo apt install -y prometheus-node-exporter
echo 'ARGS="--web.listen-address=:9100 --collector.textfile.directory=/var/lib/prometheus/node-exporter"' \
  | sudo tee /etc/default/prometheus-node-exporter
sudo mkdir -p /var/lib/prometheus/node-exporter
sudo systemctl restart prometheus-node-exporter
sudo ufw allow from 10.206.213.243 to any port 9100 proto tcp
curl -s localhost:9100/metrics | grep -c ^node_
```

## Verify

```bash
microk8s kubectl get scrapeconfig,prometheusrule -n monitoring | grep grafana-node-exporter-ubuntu
microk8s kubectl get configmap -n monitoring -l grafana_dashboard=1
```

* Prometheus `http://<node>:30090/targets`: job `grafana-node-exporter-ubuntu` should be **UP** per host.
* PromQL: `node_cpu_seconds_total`, `node_filesystem_avail_bytes`, `node_nvidia_gpu_utilization_percent`.
* Grafana `http://<node>:30300`: dashboard **Ubuntu hosts (node_exporter)**.
* Alertmanager `http://<node>:30093`: alerts appear here when they fire.

## Alerts and the alert panel

* Every rule in `values.yaml` produces `<Name>Warning` and `<Name>Critical` (thresholds 80/90, GPU temp 75/85),
  plus `UbuntuHostDown` (critical, target unreachable for 2m).
* The **Alert status (critical)** panel shows one bar per host with value `100 + <number of firing critical alerts>`.
  OK = 100 (full green bar, text "OK"); any critical alert = above 100 (full red bar, text "CRITICAL").
  Warnings never turn it red.
* Alertmanager only *routes* notifications. The monitoring stack currently sends everything to the `null`
  receiver, so alerts show up in Alertmanager and on the panel but nothing is sent. Add a receiver in the
  `monitoring` repo's `values.yaml` and route on `severity: critical` if you want notifications.
* Changing thresholds: edit `values.yaml` for alerts and the `steps`/descriptions in
  `helm-chart/dashboards/ubuntu-node.json` for bar colours (they are separate).

## Notes and limits

* **node_exporter has no authentication here.** Anyone who can reach port 9100 can read host metrics. The ufw rule
  limits it to the MicroK8s node; keep it that way. (node_exporter supports basic auth/TLS via `--web.config.file`
  if you want to add it later.)
* **GPU:** one bar per GPU (`gpu` label). Needs `nvidia-smi` at `/usr/bin/nvidia-smi`.
* **Storage:** tmpfs, `/run` and `/snap` are excluded by `storage.filter` in `values.yaml`.
  If you change it, change the matchers in the dashboard JSON too.
* **Package version:** the Ubuntu package is older than upstream releases, but the metrics used here exist in all of them.
* Ansible does not check SSH host keys, same as the SNMP repo.

## Troubleshooting

| Symptom | Check |
|---|---|
| Target DOWN, `context deadline exceeded` | port blocked (`ufw`, `scrapeSource` IP), wrong IP in `hosts.yaml`, exporter not listening: `ss -ltnp \| grep 9100` |
| Target missing in Prometheus | ScrapeConfig not selected: set `prometheusRelease` to match the Prometheus selector |
| GPU panels empty | `cat /var/lib/prometheus/node-exporter/nvidia_gpu.prom`; `systemctl status nvidia-gpu-textfile.timer`; `gpu: true` set? |
| Storage panel empty or too noisy | check `node_filesystem_size_bytes` labels, adjust `storage.filter` (and the dashboard JSON) |
| Alert rules ignored | rule selector differs from `release: kube-prometheus-stack`; set `prometheusRelease` |
| Workflow: `ssh_private_key is empty or not a key` | fix `homelab/data/ansible` (value must be the private key text) |
