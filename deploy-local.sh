#!/bin/bash

# Gluesync Local Development Deployment Script
# For Docker Desktop, kind, minikube, or other local Kubernetes clusters

set -e

NAMESPACE="${NAMESPACE:-gluesync-dev}"
# Traefik chart tested with these flags (40.0.0 moved the service type to service.spec.type)
TRAEFIK_CHART_VERSION="${TRAEFIK_CHART_VERSION:-42.3.2}"
RELEASE_NAME="${RELEASE_NAME:-gluesync}"
# Traefik image: molo17/traefik (upstream Traefik with the MOLO17 error pages and their gluesyncerrorpages plugin).
# Image and tag come from reverseProxy in values.yaml.
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
values_get() {
    awk -v sec="$1" -v key="$2" '
        $0 ~ "^"sec":" { f = 1; next }
        f && /^[^[:space:]#]/ { f = 0 }
        f && $1 == key":" { v = $2; gsub(/"/, "", v); print v; exit }
    ' "${KIT_DIR}/values.yaml"
}
TRAEFIK_IMAGE="${TRAEFIK_IMAGE:-$(values_get reverseProxy image)}"
TRAEFIK_IMAGE_TAG="${TRAEFIK_IMAGE_TAG:-$(values_get reverseProxy tag)}"
# molo17/traefik tags are <upstream X.Y.Z>.<build>[.develop]; the chart checks the Traefik version, so it gets vX.Y.Z
TRAEFIK_VERSION="v$(printf '%s' "${TRAEFIK_IMAGE_TAG}" | cut -d. -f1-3)"

echo "=========================================="
echo "Gluesync Local Deployment"
echo "=========================================="
echo "Namespace: ${NAMESPACE}"
echo "Release: ${RELEASE_NAME}"
echo "Service Type: NodePort"
echo ""

# Check if namespace exists
if ! kubectl get namespace ${NAMESPACE} &> /dev/null; then
    echo "Creating namespace ${NAMESPACE}..."
    kubectl create namespace ${NAMESPACE}
fi

# Check if Traefik is installed in the namespace
echo "Checking for Traefik..."
if ! kubectl get deployment traefik -n ${NAMESPACE} &> /dev/null; then
    echo "Traefik not found. Installing Traefik..."
    
    # Add Traefik Helm repository
    helm repo add traefik https://traefik.github.io/charts 2>/dev/null || true
    helm repo update
    
    # Install Traefik with minimal configuration
    helm upgrade --install traefik traefik/traefik \
        --version ${TRAEFIK_CHART_VERSION} \
        --set image.registry=docker.io \
        --set image.repository=${TRAEFIK_IMAGE} \
        --set image.tag=${TRAEFIK_IMAGE_TAG} \
        --set versionOverride=${TRAEFIK_VERSION} \
        --set "additionalArguments={--experimental.localPlugins.gluesyncerrorpages.moduleName=github.com/molo17/gluesyncerrorpages}" \
        --namespace ${NAMESPACE} \
        --set deployment.kind=Deployment \
        --set service.spec.type=NodePort \
        --set ports.websecure.nodePort=32443 \
        --set ports.web.nodePort=32080 \
        --set ingressClass.enabled=true \
        --set ingressClass.isDefaultClass=false \
        --set providers.kubernetesCRD.enabled=true \
        --set providers.kubernetesIngress.enabled=true \
        --set ports.courier.port=8090 \
        --set ports.courier.expose.default=true \
        --set ports.courier.exposedPort=8090 \
        --set ports.courier.protocol=TCP \
        --set ports.courier.http.tls.enabled=true \
        --set ports.courier.nodePort=32090 \
        --wait
    
    echo "✅ Traefik installed successfully"
else
    echo "✅ Traefik already installed"
fi

# The chart's error-pages Middleware needs the gluesyncerrorpages plugin of molo17/traefik. A Traefik installed before
# (upstream image, or your own) does not have it: the chart is then installed without the error pages, which would
# otherwise break every route. Re-create Traefik with this script, or set it up like above, to get them.
GLUESYNC_EXTRA_SETS=""
if ! kubectl get deployment traefik -n ${NAMESPACE} -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null | grep -q 'molo17/traefik'; then
    echo "⚠️  Traefik in ${NAMESPACE} is not molo17/traefik: installing Gluesync without the MOLO17 error pages (errorPages.enabled=false)."
    GLUESYNC_EXTRA_SETS="--set errorPages.enabled=false"
fi

# Install or upgrade with NodePort
echo ""
echo "Deploying Gluesync with NodePort service..."

# Get the directory where this script is located
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Change to the directory containing the chart
cd "${SCRIPT_DIR}"

# Install the chart
helm upgrade --install ${RELEASE_NAME} . \
    --namespace ${NAMESPACE} \
    ${GLUESYNC_EXTRA_SETS} \
    --set service.type=NodePort \
    --wait

echo ""
echo "Deployment complete!"
echo ""

# Wait for pods
echo "Waiting for pods to be ready..."
kubectl wait --for=condition=ready pod \
    -l app.kubernetes.io/name=traefik \
    -n ${NAMESPACE} \
    --timeout=300s

echo ""
echo "=========================================="
echo "✅ Deployment Successful!"
echo "=========================================="
echo ""
echo "📌 Local Kubernetes Cluster Detected"
echo ""
echo "To access services from your localhost, you need to use port forwarding:"
echo ""
echo "Option 1: Use the convenience script (recommended)"
echo "  ./port-forward.sh              # Port 8443 only"
echo "  sudo ./port-forward.sh         # All ports (443, 80, 8443)"
echo ""
echo "Option 2: Manual port forwarding"
echo "  # Without privileged ports:"
echo "  kubectl port-forward -n ${NAMESPACE} svc/traefik 8443:443"
echo ""
echo "  # With privileged ports (requires sudo):"
echo "  sudo kubectl port-forward -n ${NAMESPACE} svc/traefik 8443:443 443:443 80:80"
echo ""
echo "Once port forwarding is active, access your services at:"
echo "  📍 Corehub HTTPS:  https://localhost:8443/"
echo "  📍 Corehub UI:     https://localhost:8443/ui"
echo "  📍 Grafana:        https://localhost:8443/grafana"
echo "  📍 Prometheus:     https://localhost:8443/prometheus"
echo "  📍 Chronos:        https://localhost:8443/chronos"
echo "  📍 Via Ingress:    https://localhost:443/ (requires sudo)"
echo ""
echo "Note: Accept certificate warnings (self-signed certificates)"
echo ""
echo "Useful commands:"
echo ""
echo "# View all resources:"
echo "  kubectl get all -n ${NAMESPACE}"
echo ""
echo "# Check pod status:"
echo "  kubectl get pods -n ${NAMESPACE}"
echo ""
echo "# View logs for specific services:"
echo "  # Traefik Ingress Controller:"
echo "  kubectl logs -n ${NAMESPACE} deployment/traefik -f"
echo ""
echo "  # Core Hub:"
echo "  kubectl logs -n ${NAMESPACE} statefulset/${RELEASE_NAME}-gluesync-core-hub -f"
echo ""
echo "  # Chronos:"
echo "  kubectl logs -n ${NAMESPACE} statefulset/${RELEASE_NAME}-gluesync-chronos -f"
echo ""
echo "  # Grafana:"
echo "  kubectl logs -n ${NAMESPACE} deployment/${RELEASE_NAME}-gluesync-grafana -f"
echo ""
echo "  # Prometheus:"
echo "  kubectl logs -n ${NAMESPACE} deployment/${RELEASE_NAME}-gluesync-prometheus -f"
echo ""
echo "# Describe a pod for troubleshooting:"
echo "  kubectl describe pod <pod-name> -n ${NAMESPACE}"
echo ""
echo "# Execute commands inside a pod:"
echo "  kubectl exec -it <pod-name> -n ${NAMESPACE} -- /bin/sh"
echo ""
