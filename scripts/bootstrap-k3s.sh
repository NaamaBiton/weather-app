#!/usr/bin/env bash
# Bootstraps a single-node k3s cluster with Calico on Amazon Linux 2023.
#
# Runs automatically on the node's first boot (EC2 user data). Terraform renders this
# file with templatefile(), filling in the k3s/Calico versions.
# Progress log on the node: /var/log/k3s-bootstrap.log
#
# Compared with a kubeadm install, k3s bundles containerd, kubelet and kubectl in one
# binary, so there's no swap/containerd/repo setup: just config, install, CNI.

set -euo pipefail
# -e: stop at the first failing command instead of continuing on a broken system
# -u: using an unset variable is an error, not a silent ""
# -o pipefail: a | b fails if ANY part fails, not just the last one

exec > >(tee -a /var/log/k3s-bootstrap.log) 2>&1   # log everything this script prints

K3S_VERSION="${k3s_version}"          # filled in by Terraform
CALICO_VERSION="${calico_version}"    # filled in by Terraform
POD_CIDR="10.42.0.0/16"               # k3s default pod network; Calico's IP pool must match
ECR_PROVIDER_URL="https://storage.googleapis.com/k8s-artifacts-prod/binaries/cloud-provider-aws/v1.34.4/linux/amd64/ecr-credential-provider-linux-amd64"
ECR_PROVIDER_SHA256="6429ec3749aecf93b7c79ee016ef69f468bc79ee8fb33fecb7b4d67841e8004f"
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

echo "=== 1. Kernel settings ==="
# Required by k3s's --protect-kernel-defaults (CIS benchmark): kubelet refuses to start
# unless the kernel is already set like this, instead of silently changing it itself.
cat > /etc/sysctl.d/90-kubelet.conf <<EOF
vm.panic_on_oom=0
vm.overcommit_memory=1
kernel.panic=10
kernel.panic_on_oops=1
EOF
sysctl --system

echo "=== 2. ECR credential provider ==="
# Lets the kubelet pull images from our private ECR using the node's IAM role:
# no registry password stored anywhere. The download is verified against a pinned SHA-256.
mkdir -p /var/lib/rancher/credentialprovider/bin
curl -fsSL --retry 5 "$ECR_PROVIDER_URL" -o /tmp/ecr-credential-provider
echo "$ECR_PROVIDER_SHA256  /tmp/ecr-credential-provider" | sha256sum -c -
install -m 0755 /tmp/ecr-credential-provider /var/lib/rancher/credentialprovider/bin/ecr-credential-provider

cat > /var/lib/rancher/credentialprovider/config.yaml <<EOF
apiVersion: kubelet.config.k8s.io/v1
kind: CredentialProviderConfig
providers:
  - name: ecr-credential-provider
    matchImages: ["*.dkr.ecr.*.amazonaws.com"]
    defaultCacheDuration: "6h"
    apiVersion: credentialprovider.kubelet.k8s.io/v1
EOF

echo "=== 3. k3s config ==="
mkdir -p /etc/rancher/k3s /var/lib/rancher/k3s/server/logs

cat > /etc/rancher/k3s/config.yaml <<EOF
write-kubeconfig-mode: "0600"     # kubeconfig readable by root only
flannel-backend: none             # no Flannel: Calico is the CNI
disable-network-policy: true      # no k3s policy controller: Calico enforces NetworkPolicy
cluster-cidr: $POD_CIDR
secrets-encryption: true          # Kubernetes Secrets encrypted at rest in the datastore
protect-kernel-defaults: true     # CIS hardening (see step 1)
kube-apiserver-arg:
  - audit-policy-file=/etc/rancher/k3s/audit-policy.yaml
  - audit-log-path=/var/lib/rancher/k3s/server/logs/audit.log
  - audit-log-maxage=30
  - audit-log-maxbackup=10
  - audit-log-maxsize=100
kubelet-arg:
  - image-credential-provider-bin-dir=/var/lib/rancher/credentialprovider/bin
  - image-credential-provider-config=/var/lib/rancher/credentialprovider/config.yaml
EOF

# API audit log: who did what and when. "Metadata" level = no request/response bodies,
# so Secret values never end up in the log.
cat > /etc/rancher/k3s/audit-policy.yaml <<EOF
apiVersion: audit.k8s.io/v1
kind: Policy
rules:
  - level: Metadata
EOF

echo "=== 4. Install k3s ==="
curl -sfL --retry 5 https://get.k3s.io -o /tmp/k3s-install.sh
# The installer verifies the k3s binary's checksum itself. The SELinux RPM is skipped
# because the k3s-selinux package isn't published for Amazon Linux 2023.
INSTALL_K3S_VERSION="$K3S_VERSION" INSTALL_K3S_SKIP_SELINUX_RPM=true sh /tmp/k3s-install.sh

until kubectl get nodes >/dev/null 2>&1; do sleep 3; done   # wait for the API server

echo "=== 5. Calico (tigera-operator) ==="
# Same approach as the kubeadm setup: the operator installs and manages Calico.
# --server-side makes it idempotent and avoids the "annotation too long" error on big CRDs.
CALICO_URL="https://raw.githubusercontent.com/projectcalico/calico/$CALICO_VERSION/manifests"
kubectl apply --server-side --force-conflicts -f "$CALICO_URL/operator-crds.yaml"
kubectl apply --server-side --force-conflicts -f "$CALICO_URL/tigera-operator.yaml"
kubectl wait --for=condition=Established crd/installations.operator.tigera.io --timeout=120s

cat <<EOF | kubectl apply -f -
apiVersion: operator.tigera.io/v1
kind: Installation
metadata:
  name: default
spec:
  calicoNetwork:
    containerIPForwarding: Enabled   # required on k3s
    ipPools:
      - name: default-ipv4-ippool
        cidr: $POD_CIDR              # must match k3s cluster-cidr
        encapsulation: VXLAN
        natOutgoing: Enabled
        nodeSelector: all()
---
apiVersion: operator.tigera.io/v1
kind: APIServer                      # lets kubectl manage Calico's own policy types
metadata:
  name: default
spec: {}
EOF

echo "=== 6. Waiting for node Ready and Calico pods ==="
# The node stays NotReady until Calico gives it a working pod network.
kubectl wait --for=condition=Ready node --all --timeout=600s
kubectl wait --for=condition=Available tigerastatus/calico --timeout=600s || true

echo "=== Done ==="
kubectl get nodes -o wide
kubectl get pods -A
