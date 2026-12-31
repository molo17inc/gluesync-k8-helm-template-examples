# Gluesync Kubernetes Deployment

This directory contains the Helm chart and deployment scripts for Gluesync with Traefik ingress controller.

## Prerequisites

The deployment scripts automatically install Traefik if not already present. Traefik provides:
- IngressRoute CRDs for advanced routing
- TLS termination and certificate handling
- Path-based routing for multiple services
- WebSocket support

## Quick Start

Choose the appropriate deployment script for your environment:

### Local Development
```bash
./deploy-local.sh
```
For Docker Desktop, kind, minikube, or other local Kubernetes clusters.
- Automatically installs Traefik with NodePort service
- Requires port forwarding to access services

### AWS EKS
```bash
./deploy-eks.sh
```
Deploys to Amazon EKS with Network Load Balancer.
- Automatically installs Traefik with LoadBalancer
- Direct access via AWS NLB DNS

### Google GKE
```bash
./deploy-gcp.sh
```
Deploys to Google Kubernetes Engine with LoadBalancer.
- Automatically installs Traefik with LoadBalancer
- Direct access via GCP LoadBalancer IP

### Azure AKS
```bash
./deploy-azure.sh
```
Deploys to Azure Kubernetes Service with LoadBalancer.
- Automatically installs Traefik with LoadBalancer
- Direct access via Azure LoadBalancer IP

## Deployment Scripts

| Script | Environment | Service Type | Access Method |
|--------|-------------|--------------|---------------|
| `deploy-local.sh` | Local clusters | NodePort | Port forwarding required |
| `deploy-eks.sh` | AWS EKS | LoadBalancer | Direct via NLB DNS |
| `deploy-gcp.sh` | Google GKE | LoadBalancer | Direct via IP |
| `deploy-azure.sh` | Azure AKS | LoadBalancer | Direct via IP |
| `port-forward.sh` | Any | - | Port forwarding utility |

## Accessing Services

### Local Development

After deploying with `deploy-local.sh`, run port forwarding:

```bash
./port-forward.sh
```

Then access services via Traefik:

- **CoreHub**: `https://localhost:8443/`
- **CoreHub UI**: `https://localhost:8443/ui`
- **Chronos API**: `https://localhost:8443/chronos/api/jobs`
- **Chronos UI**: `https://localhost:8443/chronos/`
- **Grafana**: `https://localhost:8443/grafana`
- **Prometheus**: `https://localhost:8443/prometheus`

**Note**: Accept certificate warnings (self-signed certificates).

### Cloud Deployments (EKS/GKE/AKS)

Services are directly accessible via the LoadBalancer IP/DNS through Traefik:

- **CoreHub**: `https://YOUR-LB-ADDRESS/`
- **CoreHub UI**: `https://YOUR-LB-ADDRESS/ui`
- **Chronos API**: `https://YOUR-LB-ADDRESS/chronos/api/jobs`
- **Chronos UI**: `https://YOUR-LB-ADDRESS/chronos/`
- **Grafana**: `https://YOUR-LB-ADDRESS/grafana`
- **Prometheus**: `https://YOUR-LB-ADDRESS/prometheus`

The deployment scripts will display the exact LoadBalancer address after provisioning.

## Environment Variables

All deployment scripts support environment variables for customization:

```bash
# Set custom namespace
NAMESPACE=my-namespace ./deploy-eks.sh

# Set custom release name
RELEASE_NAME=my-gluesync ./deploy-gcp.sh

# For cloud deployments, set load balancer scheme
LB_SCHEME=internal ./deploy-azure.sh
```

## Manual Deployment

If you prefer manual deployment, you must install Traefik first:

```bash
# 1. Install Traefik (required for IngressRoute CRDs)
helm repo add traefik https://traefik.github.io/charts
helm repo update
helm install traefik traefik/traefik \
  --version 42.3.2 \
  --namespace gluesync-dev --create-namespace \
  --set service.spec.type=NodePort \
  --set providers.kubernetesCRD.enabled=true \
  --set image.registry=docker.io \
  --set image.repository=molo17/traefik \
  --set image.tag=<reverseProxy.tag in values.yaml> \
  --set versionOverride=v<the first three numbers of that tag> \
  --set "additionalArguments={--experimental.localPlugins.gluesyncerrorpages.moduleName=github.com/molo17/gluesyncerrorpages}"

# 2. Deploy Gluesync
helm install gluesync . --namespace gluesync-dev \
  --set service.type=NodePort
```

For cloud deployments, adjust the service type and annotations as needed.

`molo17/traefik` is upstream Traefik with the MOLO17 error pages and their `gluesyncerrorpages` plugin, which the chart's `<release>-error-pages` Middleware uses. With a Traefik of your own that lacks the plugin, install Gluesync with `--set errorPages.enabled=false`, or every route answers an error.

## Updating Gluesync

The chart installs the Gluesync Kubernetes Operator (GKO) next to Core Hub. It does on Kubernetes what Conductor does on Docker and Swarm:

1. Core Hub's **Update** button works as on Docker: GKO answers on `/conductor/api` and connects to Core Hub as its Conductor module.
2. Before Core Hub changes, every running pipeline goes into maintenance mode. Pipelines resume as soon as the new Core Hub is ready, or after a rollback.
3. Core Hub is updated first and must stay ready for 20 s (180 s at most). If it fails, it is rolled back.
4. Chronos, Grafana and Prometheus then move to the latest version of the release channel. A module that fails is rolled back on its own.
5. GKO updates itself last. The UI lists it as a module; its version comes from the release channel set in Core Hub. GKO answers the update first, then waits until no update has run for 15 s (`operator.selfUpdate.delaySeconds`) and changes its own image. The new GKO pod starts next to the old one, which keeps running until the new pod has been Ready for 10 s. If the new pod crashes, cannot be pulled or is not ready within 180 s, the old GKO puts its own image back. A new GKO that fails after taking over cannot roll itself back: `kubectl -n <namespace> rollout undo deployment/<release>-gluesync-operator`.

To update from the command line or from Git, change the desired version:

```bash
kubectl -n gluesync-dev patch gluesyncplatform gluesync --type merge -p '{"spec":{"version":"2.3.3.0"}}'
kubectl -n gluesync-dev get gluesyncplatform gluesync -w
```

`kubectl get gsp` shows the running version, the desired version, the version available on the channel and the phase (`Current`, `UpdateAvailable`, `Updating`, `Degraded`, `Failed`). `kubectl describe gsp gluesync` lists each step as an event.

Set `operator.updatePolicy=gitops` if versions live in Git: the UI then cannot start updates, and GKO never changes its own image (set `operator.tag` in Git). A later `helm upgrade` of this chart never reverts an update: the image tags GKO set are kept. For GKO itself, a chart whose `operator.tag` is a newer version than the one running still upgrades it.

That last point needs Helm's `lookup`, which reads the live cluster. `helm template` and Argo CD render without a cluster, so `lookup` finds nothing and the tags in `values.yaml` are rendered. Under Argo CD, an update GKO makes would be reverted at the next sync. With Argo CD or any GitOps tool, set:

```yaml
operator:
  updatePolicy: gitops      # the UI cannot start updates
  keepLiveVersions: false   # values.yaml tags always win, with helm and with Argo CD
gluesyncCoreHub:
  tag: "2.3.3.0"            # pin every tag; update by changing them in Git
```

An install made before the chart shipped Courier inbound (port 8090, see [Service Ports](#service-ports)) gets it from GKO: it adds port 8090 to Core Hub's Service, the IngressRoute of `/api-inbound/` and, when Traefik runs in the same namespace, Traefik's `courier` entry point (Traefik restarts once). It only adds what is missing and leaves anything customised alone. `kubectl describe gsp gluesync` shows the condition `CourierInbound`, which names what is missing and, for a Traefik elsewhere, the `helm upgrade traefik` command to run. With `operator.updatePolicy=gitops` GKO changes nothing and only lists what to add in Git.

GKO signs in to Core Hub with your licence (`secrets.license`) and serves its API with the Gluesync certificate (`secrets.cert`, `secrets.key`). This public chart leaves those values blank: set them, for example with `--set-file`, before you install.

To install without GKO: `--set operator.enabled=false`. Core Hub then cannot update itself from the UI: change the image tags in `values.yaml` and run `helm upgrade`.

### Upgrading from an older version of this chart

Before you run `helm upgrade` on an install made with chart 0.4.0 or older:

1. Update the CRD, because Helm installs it but never upgrades it: `kubectl apply -f crds/`.
2. Check your Traefik. The routes now use the MOLO17 error pages, which need the `molo17/traefik` image. With any other Traefik, the upstream image that older versions of this chart installed included, set `errorPages.enabled: false` in `values.yaml`, or pass it on this and every later `helm upgrade`: without it every route answers an error. The `deploy-*.sh` scripts check this on each run.
3. Grafana and Prometheus now open only for users signed in to Core Hub, who see the dashboards read-only without a Grafana login. If something outside the cluster reads `/prometheus`, set `monitoringAccess.prometheus=false`. To go back to the previous behaviour for both, set `monitoringAccess.coreHubSession=false`.
4. With GKO, images that run `latest` move to the versions in `values.yaml`. Any other running version is kept, the Grafana and Prometheus of chart 0.4.0 included: they move with the next update you start from the Core Hub UI.

## Disaster recovery

A disaster-recovery (DR) pair is two complete Gluesync sites: the active one serves, the standby follows it about a second behind and takes over when the active one is lost. Core Hub and Chronos do the replication, failover and fencing; the chart and GKO only build each site. How a pair works, the ports and every `GS_DR_*` variable: [Set up a disaster-recovery pair](https://docs.molo17.com/gluesync/latest/learn/how-to-set-up-a-disaster-recovery-pair.html).

Each site needs the other's ports 1718 (replication sink) and 1719 (control port) at the host of its URL, and both sites need clocks within a few seconds. Plan an address for each site before you start (a DNS name you point at the load balancer once it has an address, or a fixed load balancer IP): the pairing needs both.

### Guided setup with GKO

With GKO (the default), a Super Admin sets the pair up from the Core Hub UI, **Settings → Disaster Recovery**, as on Docker: *Start a new pair* on the site that stays active, *Join a pair* with its pairing code on the other. GKO then, on each site:

- writes the Secret `gko-disaster-recovery` (the `GS_DR_*` variables, the shared secret, the operator token) and wires it into Core Hub with `envFrom`;
- mounts the Chronos claim into Core Hub at `/opt/gluesync/chronos` (the Core Hub image gives everything under `/opt/gluesync` to its user 1017 when it starts); with a `ReadWriteOnce` claim (the default `persistence.accessMode`) Core Hub is kept on the node of Chronos;
- moves Core Hub's probes to `/health` on 1719 (a standby serves nothing on 1717), sets a 60 s grace period and `GS_DR_CONTROL_URL` on Chronos;
- publishes 1718 and 1719 with the Service `gko-disaster-recovery`, a `LoadBalancer` unless `operator.disasterRecovery.service` says otherwise;
- backs up both workloads first (Secret `gko-disaster-recovery-backup`) and restores them if Core Hub does not come up.

`kubectl get gsp gluesync -o jsonpath='{.status.disasterRecovery}'` shows the outcome and the address of the Service. *Disable disaster recovery* in the UI removes what GKO added.

```yaml
operator:
  disasterRecovery:
    service:
      type: LoadBalancer            # NodePort, or ClusterIP to publish 1718/1719 yourself
      annotations:                  # for example an internal load balancer
        service.beta.kubernetes.io/azure-load-balancer-internal: "true"
      loadBalancerSourceRanges: ["198.51.100.0/24"]   # the other site
    # When the other site publishes 1718/1719 on node ports:
    # peerSink: "site-b.example.com:31718"
    # peerControlURL: "https://site-b.example.com:31719"
```

The GKO version of this chart or later is needed, with its CRD (`crds/`: Helm installs it but never upgrades it, so on an existing install run `kubectl apply -f crds/` first).

#### Argo CD

GKO changes the Core Hub and Chronos StatefulSets of the chart. Tell Argo CD to leave those fields alone, or the next sync undoes the setup (Core Hub then restarts without its DR variables):

```yaml
spec:
  ignoreDifferences:
    - group: apps
      kind: StatefulSet
      name: <release>-gluesync-core-hub
      jqPathExpressions:
        - .metadata.annotations["gluesync.molo17.com/disaster-recovery-original"]
        - .spec.template.spec.containers[].envFrom
        - .spec.template.spec.containers[].volumeMounts[] | select(.name == "gko-dr-chronos")
        - .spec.template.spec.containers[].readinessProbe
        - .spec.template.spec.containers[].livenessProbe
        - .spec.template.spec.containers[].startupProbe
        - .spec.template.spec.volumes[] | select(.name == "gko-dr-chronos")
        - .spec.template.spec.terminationGracePeriodSeconds
        - .spec.template.spec.affinity
    - group: apps
      kind: StatefulSet
      name: <release>-gluesync-chronos
      jqPathExpressions:
        - .spec.template.spec.containers[].env[] | select(.name == "GS_DR_CONTROL_URL")
    - group: gluesync.molo17.com
      kind: GluesyncPlatform
      jqPathExpressions:
        - .metadata.annotations["gluesync.molo17.com/disaster-recovery-change"]
  syncPolicy:
    syncOptions:
      - RespectIgnoreDifferences=true   # without it a sync still writes the Git values over GKO's
```

The probes, the grace period and the affinity of Core Hub are then ignored for good, also when you change them in Git. The Secrets and the Service GKO creates are not in Git and carry no Argo CD tracking label, so they are not pruned. If you keep the whole pair in Git instead, use the values below and leave the guided setup alone.

### A pair set up by hand

Without GKO, or to keep the pair in Git, set the pair in the values of each site. GKO sees the variables and leaves them alone (the UI shows "set with the GS_DR_* environment variables"). Create the Secret on both clusters, with the same shared secret and a token per site:

```bash
kubectl -n gluesync create secret generic gluesync-dr \
  --from-literal=shared-secret="$(openssl rand -hex 32)" \
  --from-literal=admin-token="$(openssl rand -hex 32)"
```

Site A, the first and active one:

```yaml
disasterRecovery:
  enabled: true
  nodeId: site-a
  peerUrl: https://site-b.example.com:1717
  bootstrapActive: true          # first start only: remove it once the pair is up
  existingSecret: gluesync-dr
  service:
    type: LoadBalancer
```

Site B: `nodeId: site-b`, `peerUrl: https://site-a.example.com:1717`, no `bootstrapActive`. The chart then sets the `GS_DR_*` variables on Core Hub (the secrets from the Secret), ports 1718/1719 and the probes on `/health` of 1719, mounts the Chronos claim at `disasterRecovery.chronosDir` (under `/opt/gluesync`, which the Core Hub image gives to its user 1017 when it starts), keeps Core Hub on the node of Chronos unless `persistence.accessMode` is `ReadWriteMany`, sets `GS_DR_CONTROL_URL` on Chronos, and publishes 1718/1719 with the Service `<release>-gluesync-dr`. Witness mode: `failoverMode: witness`, `witnessUrl`, `leaseTtlSeconds`. Ports published elsewhere than the host of the peer URL: `peerSink`, `peerControlUrl`. Any other variable: `extraEnv`.

`disasterRecovery.enabled` needs `persistence.chronos.data.enabled`. While a pair runs, Core Hub and Chronos are not updated from the UI: update the sites one at a time, standby first; GKO cannot put the pipelines of a standby into maintenance (its Core Hub does not answer), so on the standby set `operator.maintenance.disabled: true` before changing the tags or `spec.version`.

## Configuration

### Image Versions

`values.yaml` pins a released version of every image. To use another one, set the `tag` in `values.yaml` or on the command line:

```bash
helm upgrade --install gluesync . --namespace gluesync-dev \
  --set gluesyncCoreHub.tag=<core-hub-version> \
  --set gluesyncChronos.tag=<chronos-version>
```

Available tags are published on Docker Hub under `molo17/gluesync-core-hub`, `molo17/gluesync-chronos`, `molo17/grafana`, `molo17/prometheus` and `molo17/gluesync-operator` (GKO). Never use `latest` for Grafana and Prometheus: that tag is a Windows image. Once GKO is running, it owns the versions: a later `helm upgrade` keeps the tags GKO set (see [Updating Gluesync](#updating-gluesync)).

### Traefik Routing

Gluesync uses Traefik IngressRoutes for advanced routing:

- **IngressRoute CRDs**: Path-based routing with priorities
- **Middleware**: Path rewriting for Chronos (`/chronos` → `/api`)
- **ServersTransport**: TLS backend communication with `insecureSkipVerify`
- **TLS Termination**: Handled by Traefik at the edge

If another proxy sits in front of Traefik and rewrites the `Host` header (for example, it forwards to the load balancer's IP), Grafana opens but every panel stays empty: Grafana answers each query `403 origin not allowed`, because the browser's `Origin` no longer matches the `Host` it receives. Set the names users browse to, space-separated:

```yaml
grafana:
  trustedOrigins: "gluesync.example.com"
```

Alternatively, have the outer proxy pass the original `Host` header through.

When the Core Hub is opened through Oneglue, the browser's requests reach Core Hub over the Oneglue tunnel instead of through Traefik, and Core Hub relays `/grafana` to Grafana itself. The chart points it at the Grafana service with `GRAFANA_INTERNAL_URL` (`http://<release>-grafana:3000`); this needs a Core Hub that has the relay.

### Without Traefik

`ingress.enabled` (default `true`) renders the Traefik objects of the chart: the IngressRoutes, the Middlewares, the ServersTransport and the TLSOption. With `--set ingress.enabled=false` none is rendered, so the chart installs on a cluster that has no Traefik CRDs. GKO then gets no rights on IngressRoutes and does not try to add the Courier inbound route (`courierInbound.disabled` in the GluesyncPlatform).

Gluesync is then reachable inside the cluster only, at the Service `<release>-gluesync-core-hub` (port 1717, HTTPS), through `kubectl port-forward`, an ingress of your own, or Gluesync Connect.

### Core Hub environment variables

`gluesyncCoreHub.extraEnv` adds environment variables to the Core Hub container, as a list of `name`/`value` entries:

```yaml
gluesyncCoreHub:
  extraEnv:
    - name: EXAMPLE_VARIABLE
      value: "example value"
```

### Install from your own registry

For a cluster that pulls from a registry of yours, for example because it has no internet access.

1. On a computer that reaches both Docker Hub and your registry, sign in to your registry with `docker login`, then copy the images. Run this from the folder of this README, which holds `values.yaml`. Set the platform to the CPU of your nodes (`linux/amd64` or `linux/arm64`):

   ```bash
   awk '{gsub(/"/, "")} $1 == "image:" && $2 {i = $2} $1 == "tag:" {print i ":" $2}' values.yaml > images.txt
   export REGISTRY=registry.example.com/gluesync
   for IMAGE in $(cat images.txt); do
     docker pull --platform linux/amd64 $IMAGE
     docker tag $IMAGE $REGISTRY/${IMAGE##*/}
     docker push $REGISTRY/${IMAGE##*/}
   done
   ```

2. Save this as `registry-values.yaml` next to `values.yaml`:

   ```yaml
   gluesyncCoreHub:
     image: registry.example.com/gluesync/gluesync-core-hub
   gluesyncChronos:
     image: registry.example.com/gluesync/gluesync-chronos
   operator:
     image: registry.example.com/gluesync/gluesync-operator
   grafana:
     image: registry.example.com/gluesync/grafana
   prometheus:
     image: registry.example.com/gluesync/prometheus
   ```

3. If the registry asks for a password, create a pull secret:

   ```bash
   kubectl create namespace gluesync-dev
   kubectl create secret docker-registry registry-login -n gluesync-dev \
     --docker-server=registry.example.com --docker-username=<user> --docker-password=<password>
   ```

   and add it to `registry-values.yaml`. Every pod of the chart (Core Hub, Chronos, Grafana, Prometheus, GKO) then uses it:

   ```yaml
   imagePullSecrets:
     - name: registry-login
   ```

4. Install Traefik with the first part of [Manual Deployment](#manual-deployment) only (not its second part, which installs Gluesync), with these settings instead of the ones there. The last one is for a registry with a password:

   ```bash
     --set image.registry=registry.example.com \
     --set image.repository=gluesync/traefik \
     --set "deployment.imagePullSecrets[0].name=registry-login" \
   ```

   Without internet, get its chart on the computer of step 1, and copy the file next to this folder on the computer you deploy from:

   ```bash
   helm pull traefik --repo https://traefik.github.io/charts --version 42.3.2 --destination ..
   ```

   Then skip the two `helm repo` commands of Manual Deployment, and install `../traefik-42.3.2.tgz` in place of `traefik/traefik`.

   Do not use the `deploy-*.sh` scripts here: they install Traefik from the internet and do not read `registry-values.yaml`. Keep large files, such as an archive of images, out of this folder: Helm packs all of it into the release and fails with `Request entity too large`.

5. Install Gluesync:

   ```bash
   helm upgrade --install gluesync . --namespace gluesync-dev \
     --set service.type=NodePort -f registry-values.yaml
   ```

   Pass `-f registry-values.yaml` to every later `helm upgrade` too, also from a newer chart: without it the pods lose the pull secret. Copy the images of a newer chart to your registry before you upgrade from it.

6. Tell GKO to take updates from your registry. `offline` also stops it from looking for new versions online: leave `"offline":true,` out when the cluster has internet access.

   ```bash
   kubectl -n gluesync-dev patch gsp gluesync --type merge \
     -p '{"spec":{"offline":true,"imageRegistry":"registry.example.com/gluesync"}}'
   ```

Before an update, copy the new images to your registry. With `offline`, the UI offers no versions, so set them yourself: `spec.version` for Core Hub, `spec.modules` for `chronos`, `grafana`, `prometheus` and GKO itself (`operator`):

```bash
kubectl -n gluesync-dev patch gsp gluesync --type merge \
  -p '{"spec":{"version":"<version>","modules":{"chronos":"<version>"}}}'
```

A version in `spec.modules` stays pinned. After an upgrade from a newer chart, set `operator` there to the new `operator.tag` if you pinned it, or GKO goes back to the old version.

These steps are for a new install. One that already runs keeps the registry it was installed from, because `helm upgrade` keeps the images GKO manages: to move it, follow [Move a running install to another registry](https://docs.molo17.com/gluesync/latest/deploy-and-run/install-from-your-own-registry.html#move-a-running-install-to-another-registry).

### Service Ports

| Port | Service | Protocol | Description |
|------|---------|----------|-------------|
| 443 | Traefik HTTPS | TCP | Main HTTPS entry point (Traefik) |
| 80 | Traefik HTTP | TCP | HTTP entry point (redirects to HTTPS) |
| 8090 | Traefik Courier | TCP | HTTPS entry point of the Courier inbound endpoints (`/api-inbound/`), forwarded over HTTPS to Core Hub's inbound server on port 8090 |
| 1717 | Backend Services | TCP | Internal HTTPS for CoreHub/Chronos |
| 1718 | Core Hub DR sink | TCP | Disaster recovery only: replication from the other site |
| 1719 | Core Hub DR control | TCP | Disaster recovery only: control port, reached by the other site and by Chronos |
| 3000 | Grafana | TCP | Monitoring dashboard |
| 9090 | Prometheus | TCP | Metrics collection |

### Secrets and GitOps

By default the chart renders every Secret from `values.yaml` (this public chart leaves them blank: fill them in; the kit you receive from Gluesync has them). To keep secrets out of Git, create them yourself (Sealed Secrets, External Secrets, `kubectl create secret`...) and name them:

| Value | Replaces | Keys |
|-------|----------|------|
| `secrets.existingSecret` | `<release>-gluesync-shared` | `gluesync.com.jks`, `security-config.json`, `gs-license.dat`, `logback.xml`, `gluesync-cert.pem`, `gluesync-key.pem` |
| `secrets.existingTlsSecret` | `<release>-gluesync-tls` (type `kubernetes.io/tls`) | `tls.crt`, `tls.key` |
| `secrets.existingLicenseSecret` | `gs-license.dat` of the shared Secret | `secrets.existingLicenseSecretKey` (default `gs-license.dat`) |
| `bootstrap.existingSecret` | the `gluesync-bootstrap` ConfigMap | `bootstrap.existingSecretKey` (default `bootstrap-core-hub.json`) |
| `grafana.existingSecret` | `grafana.adminPassword` | `grafana.existingSecretPasswordKey` (default `admin-password`); `grafana.existingSecretUserKey` to take the user too |

`secrets.existingLicenseSecret` keeps only the license apart, so that it can be replaced on its own:

```bash
kubectl -n <namespace> create secret generic gluesync-license --from-file=gs-license.dat=./gs-license.dat
# a new install
helm install <release> . -n <namespace> --set secrets.existingLicenseSecret=gluesync-license
# an install that already runs (Helm 3.14 or later): keeps the settings it was installed with
helm upgrade <release> . -n <namespace> --reset-then-reuse-values --set secrets.existingLicenseSecret=gluesync-license
```

The chart then renders no license: `secrets.license` is ignored, and the shared Secret (also yours, with `secrets.existingSecret`) needs no `gs-license.dat`. Core Hub and Chronos read both Secrets through one projected volume, and GKO reads the license Secret. Create it before the install: the pods do not start without it. Replacing its content restarts nothing: the kubelet updates the mounted file within a couple of minutes, and Core Hub reads it again every hour. On an install that already runs, the first `helm upgrade` that sets the value restarts Core Hub and Chronos once, since their volume changes. Keep the value on every later `helm upgrade`, with `--reset-then-reuse-values` or in your values file: without it the license of `values.yaml` is used again. Not with `--reuse-values`, which ignores the `values.yaml` of a newer chart, its image tags included. The `deploy-*.sh` scripts do not pass it: set `existingLicenseSecret` in `values.yaml` before you run one.

`bootstrap-core-hub.json` holds Core Hub's `storageKey` and `apiTokenSecret`. This public chart does not include it: put yours next to `values.yaml`, or name a Secret in `bootstrap.existingSecret`. It is a ConfigMap by default; `bootstrap.asSecret=true` renders it as the Secret `gluesync-bootstrap` instead.

The Grafana admin password defaults to `password`: change `grafana.adminPassword` or use `grafana.existingSecret`.

### Time zone

`timezone` (default `UTC`) sets `TZ` for Core Hub, Chronos and GKO. Chronos schedules run in this zone, e.g. `--set timezone=Europe/Rome`.

### Prometheus volume permissions

The Prometheus image runs as user 65534 (`nobody`). `prometheus.podSecurityContext` defaults to `fsGroup: 65534`, so a fresh volume is writable; without it Prometheus fails with `open /prometheus/queries.active: permission denied`. Set it to `null` to render no pod security context.

### SSL/TLS

- **Frontend TLS**: Traefik terminates TLS using self-signed certificates
- **Backend TLS**: Services use self-signed certificates (validated by ServersTransport)
- **Certificate Warnings**: Expected in browsers due to self-signed certs

## Firewall Configuration

### AWS EKS
Ensure your security groups allow inbound traffic on ports 80, 443 and 8090 (Courier inbound endpoints).

### Google GKE
```bash
gcloud compute firewall-rules create allow-gluesync \
  --allow tcp:80,tcp:443,tcp:8090 \
  --source-ranges=0.0.0.0/0
```

### Azure AKS
```bash
az network nsg rule create \
  --resource-group <your-rg> \
  --nsg-name <your-nsg> \
  --name allow-gluesync \
  --priority 100 \
  --destination-port-ranges 80 443 8090 \
  --access Allow \
  --protocol Tcp
```

## Troubleshooting

### Check Deployment Status
```bash
kubectl get all -n gluesync-dev
```

### View Logs
```bash
kubectl logs -n gluesync-dev deployment/traefik -f
```

### Check Service
```bash
kubectl get svc -n gluesync-dev
```

### Port Forwarding Issues
If port forwarding fails:
1. Check if ports are already in use: `lsof -i :8443`
2. Ensure the service is running: `kubectl get pods -n gluesync-dev`
3. Try different ports: `kubectl port-forward ... 18443:443`

## Additional Documentation

See `DEPLOYMENT.md` for comprehensive deployment documentation including:
- Detailed configuration options
- Advanced scenarios
- Migration guides
- Best practices

## Examples

The `examples/` folder contains sample configurations for different deployment scenarios:
- `traefik-helmrelease.yaml` - Flux/GitOps deployment example

## Support

For issues or questions:
1. Check pod status: `kubectl get pods -n <namespace>`
2. Review logs: `kubectl logs -n <namespace> <pod-name>`
3. Verify ingress: `kubectl get ingress -n <namespace>`
