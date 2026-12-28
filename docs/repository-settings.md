# Repository settings for publication

Create a GitHub ruleset targeting `main`:

1. Require a pull request before merging.
2. Require the `package-and-chart-tests`, `image-and-sdk-smoke` and `arm64-build` CI jobs to pass. Keep required checks tied to the CI workflow in this repository.
3. Require all review conversations to be resolved.
4. Block force pushes and deletion of `main`.
5. If a second trusted maintainer is available, require one approval from someone other than the author. For a solo maintainer, leave the approval count at zero so the maintainer can merge a passing, reviewed PR without a lockout.

Keep the CI workflow read-only for pull requests, including forks. Do not add repository secrets to PR jobs. A trusted push or manual run on this repository's protected `main` branch builds and smoke-tests each architecture once, then publishes `nightly` to `ghcr.io/sublevate/agent-devstation` only if both pass. The publishing workflow checks the repository and branch before using its `packages: write` token. Full releases use a separate trusted release workflow, triggered by release publication or a manual run on `main` with an existing published full release tag. Wait for nightly publishing to finish before creating a release, and point its version tag at that merged commit. Check the GHCR package visibility after the first nightly publish; set it to public if necessary so `docker compose pull` works without a registry login.

## Image signing and vulnerability reports

The nightly and release workflows sign the published multi-architecture digest with keyless Cosign. Only the signing job requests OIDC identity tokens. It verifies the signature against the workflow identity and GitHub Actions issuer. Signing runs after tag publication. Check the signing job before using a new digest.

Each platform gets a Trivy summary of fixable HIGH and CRITICAL advisory/package pairs. The report also counts and lists CRITICAL pairs for which Trivy reports no fixed version. Duplicate pairs count once per category. Scan findings are informational. A scan failure produces a warning.

A PR compares both images with one database snapshot per architecture, using the base commit’s nightly digest. The summary shows additions and removals separately for fixable findings and critical findings without a published fix. To override that baseline, set the repository variable `DEVSTATION_BASELINE_DIGEST` to a multi-architecture `sha256:…` digest in the Sublevate package. If the base tag cannot be resolved, CI warns and scans the candidate alone. Grant this repository read access to the GHCR package for comparisons.
