# Guardrails: images and secrets

Two rules apply to every workload in this approach, in the demo and in
production. They are platform rules, not Istio rules, and the migration
is a good moment to enforce them because every workload is being
touched anyway.

## Images: never pull from Docker Hub directly

Production nodes pulling from Docker Hub is a supply chain risk and a
reliability risk (rate limits, outages, mutable tags). The rule:

- Every manifest in this repo references images under a single
  configurable placeholder registry: `registry.internal.example.com`.
  Change that one name to the organization's real internal registry
  and every manifest follows. Nothing else changes.
- Workloads never reference `docker.io` or any other public registry.

### Mirroring images into the internal registry

1. Pull the public image once, on a controlled build or mirror host.
2. Scan it, then push it to the internal registry under the mirrored
   path, for example `registry.internal.example.com/demo/httpbin`.
3. Pin by digest in production manifests once the mirror is trusted,
   so the image cannot change under a running workload.
4. Automate the mirror where possible (registry replication rules or a
   scheduled sync job) so security updates flow in deliberately, not
   by accident.

On Amazon EKS, the internal registry is normally **Amazon ECR**: one
ECR repository per mirrored image, node IAM roles (or IRSA) granting
pull access, and ECR replication if the platform runs in more than one
region. The manifests in this repo do not change for ECR; only the
registry name does, because ECR is a standard OCI registry endpoint.

### The kind demo proves the same point

The local demo never lets a node pull from Docker Hub either.
`scripts/load-images.sh` pulls the two public images once on the
operator machine, retags them to the internal registry names the
manifests use, and loads them into the kind node with
`kind load docker-image`. The pods then start from local copies
(`imagePullPolicy: IfNotPresent`). Same manifests, same image names,
no public pull from the cluster.

### Admission guardrail (recommended)

A mirror only helps if workloads cannot bypass it. Enforce the rule at
admission time with an image policy, for example with Kyverno or with
Kubernetes ValidatingAdmissionPolicy:

- Reject any pod whose image does not start with the internal registry
  name.
- Optionally, reject mutable tags in production namespaces and require
  digests.

That turns a convention into a control: a manifest that references
`docker.io` simply never runs.

## Secrets: nothing sensitive in plain manifests

Manifests in Git are the wrong place for secrets. The pattern used
here:

- Workloads consume ordinary Kubernetes Secrets (as env vars or mounted
  files). They do not know or care where the values came from.
- **External Secrets Operator (ESO)** creates and refreshes those
  Secrets from the organization's secret engine.
- The example backend in
  `manifests/examples/external-secret-template.yaml` is **HashiCorp
  Vault**. The template is marked as a template: placeholder paths, no
  real values, and it is not applied by the demo scripts.

### Swapping the backend without touching workloads

The backend lives in exactly one object, the `ClusterSecretStore`:

| Backend | What changes |
| --- | --- |
| HashiCorp Vault | ClusterSecretStore provider block (as in the template) |
| AWS Secrets Manager | ClusterSecretStore provider block, plus IRSA role for ESO on EKS |
| GCP Secret Manager | ClusterSecretStore provider block, plus workload identity binding |
| Azure Key Vault | ClusterSecretStore provider block, plus managed identity |

The `ExternalSecret` objects keep the same shape (only the store
reference matters), the generated Kubernetes Secrets keep the same
names and keys, and the workloads do not change at all. Choosing or
replacing a secret engine is a platform decision with a one object
blast radius, which is the whole point of the pattern.

### Rules that go with the pattern

- No secret values in Git, ever. Not in manifests, not in values files,
  not in examples. Templates carry placeholder paths only.
- Rotation happens in the secret engine. ESO refresh intervals pull
  the new value in; workloads pick it up on their next restart or by
  watching the mounted file, depending on how they consume it.
- Access is scoped per namespace: an ExternalSecret in team-a can only
  read the paths the store's credentials are allowed to read, and the
  store's identity (Vault role, IRSA role) is what enforces that.
