#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
workflow="$repo_root/.github/workflows/build_binaries.yaml"

python3 - "$workflow" <<'PY'
import pathlib
import re
import sys

workflow = pathlib.Path(sys.argv[1])
text = workflow.read_text(encoding="utf-8")


def fail(message: str) -> None:
    raise SystemExit(f"FAIL: {message}")


def job_block(name: str) -> str:
    match = re.search(rf"(?ms)^  {re.escape(name)}:\n(.*?)(?=^  [A-Za-z0-9_-]+:\n|\Z)", text)
    if not match:
        fail(f"workflow job {name!r} is missing")
    return match.group(0)

prefix = text.split("\njobs:\n", 1)[0]
if not re.search(r"(?m)^permissions:\n  contents: read$", prefix):
    fail("workflow-level contents permission must default to read")

build = job_block("build")
publish = job_block("publish")

if "qmk/.github/.github/workflows/" in text:
    fail("build and publish must not delegate to externally nested reusable workflows")

container = "ghcr.io/qmk/qmk_cli@sha256:b7d7fa8fb4432b569931de5ad59098cb788f440ed61a62c5126746b71aee0f4a"
if f"container: {container}" not in build:
    fail("firmware build must use the audited qmk_cli image digest")
dev = workflow.parents[2] / ".devcontainer"
if f'"image": "{container}"' not in (dev / "devcontainer.json").read_text():
    fail("devcontainer must use the same pinned CLI as firmware builds")
setup = (dev / "setup.sh").read_text()
refs = re.findall(r"repository: vial-kb/vial-qmk\s+ref: ([0-9a-f]{40})", text)
if not refs or len(set(refs)) != 1 or f"revision={refs[0]}" not in setup.splitlines():
    fail("devcontainer and CI must agree on the Vial-QMK revision")
if "qmk_cli:latest" in text:
    fail("workflow must not use mutable qmk_cli:latest")
if "pip install" in build:
    fail("pinned build container must not re-resolve Python dependencies at runtime")

if not re.search(r"(?m)^    permissions:\n      contents: read$", build):
    fail("firmware build must explicitly remain contents-read-only")
if not re.search(r"(?m)^    permissions:\n      contents: write$", publish):
    fail("only the publish job should escalate contents permission to write")
if "runs-on: ubuntu-24.04" not in build or "runs-on: ubuntu-24.04" not in publish:
    fail("build and publish jobs must stay on the explicit Ubuntu 24.04 runner family")

checkout_sha = "3d3c42e5aac5ba805825da76410c181273ba90b1"
upload_sha = "cf430e030ddbb5b0abf93d22962f4752f3646cd9"
download_sha = "9000827ccba6bdab643e8b6fd33ac0654aef8333"
github_script_sha = "3a2844b7e9c422d3c10d287c895573f7108da1b3"
release_sha = "b8fc24e13ab96efed5a0dd7ec0e96411a26065e3"

if f"uses: actions/checkout@{checkout_sha}" not in build:
    fail("local build checkout action must be pinned by commit SHA")
if f"uses: actions/upload-artifact@{upload_sha}" not in build:
    fail("firmware artifact upload action must be pinned by commit SHA")
if f"uses: actions/download-artifact@{download_sha}" not in publish:
    fail("firmware artifact download action must be pinned by commit SHA")
if f"uses: actions/github-script@{github_script_sha}" not in publish:
    fail("release/tag update action must be pinned by commit SHA")
if f"uses: softprops/action-gh-release@{release_sha}" not in publish:
    fail("release creation action must be pinned to the resolved v3 commit")

if re.search(r"uses:\s+(?:actions/(?:checkout|upload-artifact|download-artifact|github-script)|softprops/action-gh-release)@v", text):
    fail("workflow must not reference mutable major tags for owned build/release actions")
if "gh release" in publish:
    fail("publish must not depend on the mutable runner gh CLI for release lifecycle")
if "deleteRelease(" in publish or "deleteRef(" in publish:
    fail("publish must not delete the latest release/tag before replacement is validated")

validation_marker = "- name: Validate firmware artifact"
mutation_marker = f"uses: actions/github-script@{github_script_sha}"
release_marker = f"uses: softprops/action-gh-release@{release_sha}"
if validation_marker not in publish:
    fail("publish must validate the downloaded firmware set before mutating latest")
if not (publish.index(validation_marker) < publish.index(mutation_marker) < publish.index(release_marker)):
    fail("firmware validation must precede tag/release mutation")

expected_assets = [
    "splitkb_halcyon_ferris_rev1_xtreemze_final_display.uf2",
    "splitkb_halcyon_ferris_rev1_xtreemze_final_encoder.uf2",
]
for asset in expected_assets:
    if asset not in publish:
        fail(f"publish validation must require expected asset {asset}")

if "updateRef({" not in publish or "force: true" not in publish or "createRef({" not in publish:
    fail("moving latest tag must be updated or created at the exact integration SHA")
if "sha: context.sha" not in publish:
    fail("latest tag mutation must use the exact workflow commit")

if "fail_on_unmatched_files: true" not in publish:
    fail("release creation must fail rather than silently publishing without firmware files")
if "target_commitish: ${{ github.sha }}" not in publish:
    fail("moving latest release must target the exact workflow commit")

immutable_markers = (
    "- name: Publish immutable CI candidate",
    "const tag = `ci-${context.sha}`;",
    "draft: true",
    "prerelease: true",
    "if (!release.draft)",
    "already exists and matches this build; leaving it untouched",
    "refusing mutation",
    "firmware-release-manifest.json",
    "github.rest.repos.uploadReleaseAsset",
    "github.rest.repos.updateRelease",
)
for marker in immutable_markers:
    if marker not in publish:
        fail(f"immutable CI candidate publisher is missing contract marker: {marker}")

immutable_step = publish.split("- name: Publish immutable CI candidate", 1)[1].split(
    "- name: Move latest tag and clean stale assets", 1
)[0]
if "deleteRelease(" in immutable_step or "deleteRef(" in immutable_step:
    fail("immutable candidate publisher must never delete a published release or tag")
if immutable_step.index("if (!release.draft)") > immutable_step.index("deleteReleaseAsset"):
    fail("published immutable releases must enter the verify-only branch before draft asset repair")
if immutable_step.index("Draft immutable release") > immutable_step.index("github.rest.repos.updateRelease"):
    fail("immutable candidate assets must be digest-verified before the draft is published")
if "not hardware-accepted" not in immutable_step:
    fail("immutable CI candidate release must not imply physical hardware acceptance")
if not re.search(r"(?m)^          files: \|\n            \*\*/\*\.uf2\s*$", publish):
    fail("RP2040 release must publish only the UF2 artifact class")
if re.search(r"(?m)^\s+\*\*/\*\.(?:hex|bin)\s*$", publish):
    fail("release must not require unmatched HEX/BIN globs for RP2040 targets")

print("CI boundary: build is read-only and digest-pinned; publish is validation-first, non-destructive, write-scoped, and action-pinned.")
PY
