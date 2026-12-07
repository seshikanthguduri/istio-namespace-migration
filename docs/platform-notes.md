# Platform notes: the same approach on EKS, GKE, AKS, and self-managed

The migration approach in this repo is platform agnostic. It uses only
standard Kubernetes APIs and Istio APIs, so the rollout sequence, the
policy staging, and every manifest under `manifests/` and `policy/`
are identical on any conformant Kubernetes.

What changes per platform is only the plumbing around the edges:

- how the cluster is created and how nodes reach the internal registry,
- which internal registry holds the mirrored images,
- how External Secrets Operator (ESO) authenticates to the secret
  engine,
- load balancer and ingress details, if the platform exposes services
  publicly (the demo does not need this at all).

The table summarizes it. Details per platform follow.

| Concern | EKS | GKE | AKS | Self-managed / kind |
| --- | --- | --- | --- | --- |
| Internal registry | Amazon ECR | Artifact Registry | Azure Container Registry (ACR) | Any OCI registry (Harbor, Quay, a local registry) |
| Node pull access | IAM role for nodes or IRSA | Node service account or Workload Identity | Managed identity or kubelet identity | Image pull secrets or node level registry config |
| ESO identity | IRSA role for the ESO service account | Workload Identity binding for the ESO service account | Azure Workload Identity for the ESO service account | Plain service account plus a token or static credential stored as a bootstrap secret |
| Typical secret engine | AWS Secrets Manager, or Vault | GCP Secret Manager, or Vault | Azure Key Vault, or Vault | Vault, or any ESO supported backend |
| Istio install | istioctl or Helm, same manifests | istioctl or Helm, same manifests | istioctl or Helm, same manifests | istioctl or Helm, same manifests |

## What stays identical everywhere

- The namespace by namespace sequence in `docs/migration-plan.md`.
- The PeerAuthentication staging: mesh PERMISSIVE, namespace and
  workload overrides as needed, mesh STRICT last.
- The DestinationRule and VirtualService objects, including canary
  weights and mirroring.
- The guardrails in `docs/guardrails.md`: internal registry only, no
  secrets in plain manifests, ESO as the delivery mechanism.
- The verification claims checked by `scripts/verify.sh`.

## Amazon EKS (the production environment this was written against)

Enable or confirm:

- **ECR** repositories for the mirrored images. Nodes pull through the
  VPC endpoint or the public ECR endpoint with the node IAM role
  (`AmazonEC2ContainerRegistryReadOnly`) or per-workload IRSA.
- **IRSA** (IAM Roles for Service Accounts): the cluster OIDC provider
  must be associated so the ESO service account can assume an IAM role
  scoped to the Secrets Manager paths it may read.
- If the secret engine is **AWS Secrets Manager**, the ESO
  ClusterSecretStore uses the AWS provider with that IRSA role. If it
  is **Vault**, ESO uses Vault Kubernetes auth and IRSA is not needed
  for secrets.
- Standard EKS networking is enough for the mesh itself. No EKS add-on
  is required for Istio; install with istioctl or Helm like anywhere
  else. (The AWS Load Balancer Controller matters only when exposing
  the Istio ingress gateway through an ALB or NLB.)

What differs from the kind demo: registry name (ECR endpoint), ESO
auth (IRSA), cluster size. Nothing in `manifests/` or `policy/`
changes.

## Google GKE

Enable or confirm:

- **Artifact Registry** repositories for the mirrored images, in the
  same region as the cluster where possible.
- **Workload Identity** so the ESO Kubernetes service account maps to
  a Google service account with `secretmanager.secretAccessor` scoped
  to the secrets it may read, if the engine is **GCP Secret Manager**.
  For Vault, ESO uses Vault Kubernetes auth instead.
- Node pull access to Artifact Registry comes from the node service
  account (or Workload Identity) with `artifactregistry.reader`.

What differs: registry name (Artifact Registry endpoint), ESO identity
binding. The Istio resources and the rollout are unchanged.

## Microsoft AKS

Enable or confirm:

- **Azure Container Registry (ACR)** for the mirrored images, with the
  cluster kubelet identity granted `AcrPull`.
- **Azure Workload Identity** so the ESO service account federates to
  an Azure managed identity with access to **Azure Key Vault** (or use
  Vault with Kubernetes auth and skip the Azure identity for secrets).
- The AKS managed Istio add-on (ASM) is an option for the control
  plane. The manifests and policies in this repo work with it, because
  they are plain Istio APIs; if the add-on's revision model is used,
  enrollment uses the revision label instead of `istio-injection`,
  which is a one line change in `scripts/03-enroll-namespace.sh`.

What differs: registry name (ACR endpoint), ESO identity, possibly the
enrollment label under the managed add-on. The sequence is unchanged.

## Self-managed clusters and kind (the demo environment)

- Any OCI registry works as the internal registry. The demo goes one
  step further: `scripts/load-images.sh` loads images into the kind
  node directly, so no registry is needed at all locally.
- ESO authenticates with a plain service account. For Vault that is
  the Kubernetes auth role in the template; for a first local look, the
  ESO fake provider can stand in (template only, no real values).
- Everything else is identical, which is the point of testing here:
  if the sequence and the policies work on kind, the only risks left
  on a cloud platform are the identity and registry plumbing above,
  and those are checked before the first namespace migrates.

## Portability rule of thumb

If a manifest names a cloud resource, an IAM role, or a provider
endpoint, it does not belong in `manifests/` or `policy/`. It belongs
in this file, or in the clearly marked templates under
`manifests/examples/`. That separation is what keeps the approach
portable, and the test suite checks that production manifests stay
free of public registry references.
