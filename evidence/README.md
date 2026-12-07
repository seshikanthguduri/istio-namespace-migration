# Evidence

Real captured output from the work on this repo. Files are added only
when a run actually happened; nothing here is reconstructed or
illustrative.

| File | What it is |
| --- | --- |
| `00-environment-check.txt` | The build sandbox checked for a live kind run: available tools, memory, and the podman container test that failed because the sandbox has no `/dev/fuse`. This is the record of why the live demo could not run here. |
| `01-static-verification.txt` | Full verbose output of the static test suite: 22 tests, all passing. |
| `02-portability-check.txt` | The portability exercise: the same production manifests rendered with the placeholder registry and with EKS (ECR), GKE (Artifact Registry), and AKS (ACR) registry names, showing only the registry name changes. Includes the test suite summary. |

## What is not here, on purpose

There are no live cluster outputs and no screenshots in this folder.
The sandbox used to build this repo cannot run containers (see
`00-environment-check.txt`), so the live demo was not run here and no
live results are claimed. Running `scripts/run-demo.sh` on a machine
with Docker and kind produces the live stage outputs
(`01-cluster-and-istio.txt` through `07-strict-flip.txt`) in this same
folder, at which point they become the live evidence for the traffic
claims in the plan.
