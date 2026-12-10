"""Static verification for the istio-namespace-migration demo.

These tests check the claims the demo makes, at the manifest level:
the policies exist, they are staged the way the plan describes, the
namespaces are not pre-enrolled, and the override objects really do sit
at three different levels (mesh, namespace, workload).

They run anywhere with Python 3 and PyYAML:

    python3 -m unittest discover -s tests -v

The live versions of the same claims (a plaintext call really failing
after the STRICT flip, and so on) are checked by scripts/verify.sh
against a real cluster. See docs/validation.md for what has actually
been run where.
"""

import pathlib
import unittest

import yaml

ROOT = pathlib.Path(__file__).resolve().parent.parent


def load_all(relpath):
    path = ROOT / relpath
    with open(path) as fh:
        return [doc for doc in yaml.safe_load_all(fh) if doc]


def load_one(relpath):
    docs = load_all(relpath)
    assert len(docs) == 1, f"{relpath} should hold exactly one document"
    return docs[0]


def find(docs, kind, name):
    for doc in docs:
        if doc.get("kind") == kind and doc["metadata"]["name"] == name:
            return doc
    raise AssertionError(f"{kind}/{name} not found")


class TestNamespaces(unittest.TestCase):
    def test_three_namespaces_exist(self):
        docs = load_all("manifests/namespaces.yaml")
        names = {d["metadata"]["name"] for d in docs if d["kind"] == "Namespace"}
        self.assertEqual(names, {"team-a", "team-b", "ops"})

    def test_no_namespace_is_pre_enrolled(self):
        # Enrollment must be a deliberate step in the scripts, never a
        # label baked into the baseline manifests.
        for doc in load_all("manifests/namespaces.yaml"):
            labels = doc["metadata"].get("labels", {})
            self.assertNotIn("istio-injection", labels)
            self.assertNotIn("istio.io/rev", labels)


class TestWorkloads(unittest.TestCase):
    def test_two_server_workloads_in_team_a(self):
        catalog = load_all("manifests/team-a/catalog.yaml")
        checkout = load_all("manifests/team-a/checkout.yaml")
        find(catalog, "Deployment", "catalog-v1")
        find(checkout, "Deployment", "checkout-v1")
        find(catalog, "Service", "catalog")
        find(checkout, "Service", "checkout")

    def test_client_and_server_in_team_b(self):
        storefront = load_all("manifests/team-b/storefront.yaml")
        reviews = load_all("manifests/team-b/reviews.yaml")
        find(storefront, "Deployment", "storefront")
        find(reviews, "Deployment", "reviews")
        find(reviews, "Service", "reviews")

    def test_legacy_client_in_ops(self):
        docs = load_all("manifests/ops/legacy-client.yaml")
        dep = find(docs, "Deployment", "legacy-client")
        self.assertEqual(dep["metadata"]["namespace"], "ops")

    def test_every_deployment_has_a_service_account(self):
        files = [
            "manifests/team-a/catalog.yaml",
            "manifests/team-a/checkout.yaml",
            "manifests/team-b/storefront.yaml",
            "manifests/team-b/reviews.yaml",
            "manifests/ops/legacy-client.yaml",
        ]
        for relpath in files:
            for doc in load_all(relpath):
                if doc["kind"] == "Deployment":
                    spec = doc["spec"]["template"]["spec"]
                    self.assertIn("serviceAccountName", spec, relpath)


class TestPolicyStaging(unittest.TestCase):
    def test_stage1_mesh_policy_is_permissive(self):
        pa = load_one("policy/stage-1-permissive/mesh-peerauthentication.yaml")
        self.assertEqual(pa["kind"], "PeerAuthentication")
        self.assertEqual(pa["metadata"]["namespace"], "istio-system")
        self.assertEqual(pa["spec"]["mtls"]["mode"], "PERMISSIVE")

    def test_stage2_is_the_same_object_flipped_to_strict(self):
        stage1 = load_one("policy/stage-1-permissive/mesh-peerauthentication.yaml")
        stage2 = load_one("policy/stage-2-strict/mesh-peerauthentication.yaml")
        self.assertEqual(stage1["metadata"]["name"], stage2["metadata"]["name"])
        self.assertEqual(stage1["metadata"]["namespace"], stage2["metadata"]["namespace"])
        self.assertEqual(stage2["spec"]["mtls"]["mode"], "STRICT")
        strip1 = {k: v for k, v in stage1["spec"].items()}
        strip2 = {k: v for k, v in stage2["spec"].items()}
        strip1["mtls"] = {}
        strip2["mtls"] = {}
        self.assertEqual(strip1, strip2, "stage 2 must differ from stage 1 only in the mTLS mode")

    def test_namespace_override_targets_team_b_only(self):
        pa = load_one("policy/namespace-override/team-b-peerauthentication.yaml")
        self.assertEqual(pa["metadata"]["namespace"], "team-b")
        self.assertNotIn("selector", pa["spec"])
        self.assertEqual(pa["spec"]["mtls"]["mode"], "STRICT")

    def test_workload_override_selects_catalog_and_one_port(self):
        pa = load_one("policy/namespace-override/team-a-workload-peerauthentication.yaml")
        self.assertEqual(pa["metadata"]["namespace"], "team-a")
        self.assertEqual(pa["spec"]["selector"]["matchLabels"]["app"], "catalog")
        self.assertEqual(pa["spec"]["portLevelMtls"]["8080"]["mode"], "STRICT")

    def test_three_enforcement_levels_are_three_objects(self):
        mesh = load_one("policy/stage-1-permissive/mesh-peerauthentication.yaml")
        ns = load_one("policy/namespace-override/team-b-peerauthentication.yaml")
        wl = load_one("policy/namespace-override/team-a-workload-peerauthentication.yaml")
        self.assertEqual(mesh["metadata"]["namespace"], "istio-system")
        self.assertEqual(ns["metadata"]["namespace"], "team-b")
        self.assertIn("selector", wl["spec"])


class TestRoutingSurvivesMigration(unittest.TestCase):
    def test_destination_rule_uses_istio_mutual(self):
        docs = load_all("manifests/team-a/routing.yaml")
        dr = find(docs, "DestinationRule", "catalog")
        self.assertEqual(dr["spec"]["trafficPolicy"]["tls"]["mode"], "ISTIO_MUTUAL")

    def test_canary_subsets_and_weights(self):
        docs = load_all("manifests/team-a/routing.yaml")
        dr = find(docs, "DestinationRule", "catalog")
        subsets = {s["name"] for s in dr["spec"]["subsets"]}
        self.assertEqual(subsets, {"v1", "v2"})
        vs = find(docs, "VirtualService", "catalog")
        weights = {r["destination"]["subset"]: r["weight"] for r in vs["spec"]["http"][0]["route"]}
        self.assertEqual(weights, {"v1": 90, "v2": 10})

    def test_mirror_rule_present(self):
        docs = load_all("manifests/team-a/routing.yaml")
        vs = find(docs, "VirtualService", "catalog")
        http = vs["spec"]["http"][0]
        self.assertEqual(http["mirror"]["subset"], "v2")
        self.assertEqual(http["mirrorPercentage"]["value"], 5)


class TestScripts(unittest.TestCase):
    def test_enroll_script_labels_the_namespace(self):
        text = (ROOT / "scripts/03-enroll-namespace.sh").read_text()
        self.assertIn("istio-injection=enabled", text)
        self.assertIn("rollout restart", text)

    def test_flip_script_applies_stage2(self):
        text = (ROOT / "scripts/04-flip-strict.sh").read_text()
        self.assertIn("policy/stage-2-strict/mesh-peerauthentication.yaml", text)

    def test_install_script_starts_permissive(self):
        text = (ROOT / "scripts/01-install-istio.sh").read_text()
        self.assertIn("policy/stage-1-permissive/mesh-peerauthentication.yaml", text)


if __name__ == "__main__":
    unittest.main()


PROD_DIRS = ["manifests/team-a", "manifests/team-b", "manifests/ops"]
PLACEHOLDER_REGISTRY = "registry.internal.example.com"
PLATFORM_REGISTRIES = {
    "EKS (ECR)": "123456789012.dkr.ecr.us-east-1.amazonaws.com",
    "GKE (Artifact Registry)": "us-central1-docker.pkg.dev/example-project/internal",
    "AKS (ACR)": "exampleinternal.azurecr.io",
}


def prod_yaml_files():
    files = [ROOT / "manifests/namespaces.yaml"]
    for d in PROD_DIRS:
        files.extend(sorted((ROOT / d).glob("*.yaml")))
    files.extend(sorted((ROOT / "policy").rglob("*.yaml")))
    return files


def collect_images(doc):
    images = []
    if isinstance(doc, dict):
        for key, value in doc.items():
            if key == "image" and isinstance(value, str):
                images.append(value)
            else:
                images.extend(collect_images(value))
    elif isinstance(doc, list):
        for item in doc:
            images.extend(collect_images(item))
    return images


class TestGuardrails(unittest.TestCase):
    def test_no_public_registry_in_production_files(self):
        for path in prod_yaml_files():
            text = path.read_text()
            self.assertNotIn("docker.io", text, str(path))
            self.assertNotIn("quay.io", text, str(path))
            self.assertNotIn("ghcr.io", text, str(path))
            self.assertNotIn("gcr.io", text, str(path))

    def test_every_image_uses_the_placeholder_registry(self):
        images = []
        for path in prod_yaml_files():
            for doc in [d for d in yaml.safe_load_all(path.read_text()) if d]:
                images.extend(collect_images(doc))
        self.assertGreaterEqual(len(images), 5)
        for image in images:
            self.assertTrue(
                image.startswith(PLACEHOLDER_REGISTRY + "/"),
                f"image {image} does not use the internal registry placeholder",
            )

    def test_no_platform_specific_apis_in_production_manifests(self):
        banned = ["amazonaws.com", "pkg.dev", "azurecr.io", "eks.amazonaws", "iam.amazonaws"]
        for path in prod_yaml_files():
            text = path.read_text()
            for token in banned:
                self.assertNotIn(token, text, f"{token} found in {path}")

    def test_external_secret_template_is_marked_and_holds_no_values(self):
        path = ROOT / "manifests/examples/external-secret-template.yaml"
        text = path.read_text()
        self.assertIn("TEMPLATE ONLY", text)
        docs = [d for d in yaml.safe_load_all(text) if d]
        kinds = {d["kind"] for d in docs}
        self.assertIn("ExternalSecret", kinds)
        self.assertIn("ClusterSecretStore", kinds)


class TestPortability(unittest.TestCase):
    def test_only_the_registry_name_changes_per_platform(self):
        # Simulate the platform swap: replace the placeholder registry
        # with each platform's registry name and confirm the parsed
        # manifests are identical except for the image fields.
        baseline = {}
        for path in prod_yaml_files():
            baseline[str(path)] = path.read_text()

        def strip_images(doc):
            if isinstance(doc, dict):
                return {k: ("<image>" if k == "image" else strip_images(v)) for k, v in doc.items()}
            if isinstance(doc, list):
                return [strip_images(i) for i in doc]
            return doc

        for platform, registry in PLATFORM_REGISTRIES.items():
            for relpath, text in baseline.items():
                swapped = text.replace(PLACEHOLDER_REGISTRY, registry)
                docs_a = [strip_images(d) for d in yaml.safe_load_all(text) if d]
                docs_b = [strip_images(d) for d in yaml.safe_load_all(swapped) if d]
                self.assertEqual(docs_a, docs_b, f"{platform}: {relpath} differs beyond image names")
                for doc in [d for d in yaml.safe_load_all(swapped) if d]:
                    for image in collect_images(doc):
                        self.assertTrue(image.startswith(registry + "/"),
                                        f"{platform}: {image} did not pick up the platform registry")


class TestPqcStage(unittest.TestCase):
    def test_pqc_overlay_sets_compliance_policy(self):
        doc = load_one("manifests/pqc/istiooperator-pqc.yaml")
        self.assertEqual(doc["kind"], "IstioOperator")
        env = doc["spec"]["values"]["pilot"]["env"]
        self.assertEqual(env["COMPLIANCE_POLICY"], "pqc")

    def test_pqc_script_applies_the_overlay(self):
        text = (ROOT / "scripts/05-enable-pqc.sh").read_text()
        self.assertIn("manifests/pqc/istiooperator-pqc.yaml", text)
        self.assertIn("rollout restart deployment/istiod", text)
