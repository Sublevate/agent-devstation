# Repository settings for publication

Create a GitHub ruleset targeting `main`:

1. Require a pull request before merging.
2. Require the `package-and-chart-tests`, `image-versions`, `image-and-sdk-smoke` and `arm64-build` CI jobs to pass. Include `image-versions` because both builds [can be skipped if their prerequisite fails](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks). Keep required checks tied to the CI workflow in this repository.
3. Require all review conversations to be resolved.
4. Block force pushes and deletion of `main`.
5. If a second trusted maintainer is available, require one approval from someone other than the author. For a solo maintainer, leave the approval count at zero so the maintainer can merge a passing, reviewed PR without a lockout.

Keep the CI workflow read-only for pull requests, including forks. Do not add repository secrets to PR jobs. A trusted push or manual run on this repository's protected `main` branch builds and smoke-tests each architecture once, then publishes `nightly` to `ghcr.io/sublevate/agent-devstation` only if both pass. The publishing workflow checks the repository and branch before using its `packages: write` token.

Full releases use a separate trusted workflow, triggered by release publication or a manual run on `main` with an existing published full release tag. Wait for nightly publishing to finish before creating a release, and point its version tag at that merged commit. After verifying the image signature, the workflow publishes the matching chart to `ghcr.io/sublevate/charts/agent-devstation`.

Check [GHCR package visibility](https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility#configuring-visibility-of-packages-for-an-organization) separately for the image after the first nightly and the chart after the first full release. Set each package to public so `docker compose pull` and `helm pull` work without a registry login.

Nightly publishing checks the workflow run number on both `nightly-<commit SHA>` and `nightly` before updating either tag. Retrying an older run can publish its own commit if needed, but cannot move either tag back to an older run. A superseded build skips signing and scanning. Release promotion resolves the commit tag to a digest and uses that digest for verification and publication.

## Image signing and vulnerability reports

The nightly and release workflows sign the published multi-architecture digest with keyless Cosign. Only the signing job requests OIDC identity tokens. It verifies the signature against the workflow identity and GitHub Actions issuer. Signing runs after tag publication. Check the signing job before using a new digest.

Both AMD64 and ARM64 PR jobs require a successful Trivy scan of the candidate image. A failed scanner download, checksum check, database update, candidate scan or report validation fails that job. Smoke tests still run after a scanner failure. Findings are informational. Nightly and release scans run after publication and warn on scanner failures.

The Actions summary groups fixable HIGH and CRITICAL findings by package, including installed versions and the fixes Trivy reports. The version lists cover the whole package. The report also counts and lists CRITICAL advisory/package pairs with no published fix. Duplicate pairs count once per category at their highest severity. A severity change within the fixable category does not count as a new pair.

A PR compares both images with one database snapshot per architecture, using the base commit’s nightly digest. The summary shows the baseline package table when it has fixable findings and counts additions and removals separately for fixable findings and critical findings without a published fix. To override that baseline, set the repository variable `DEVSTATION_BASELINE_DIGEST` to a multi-architecture `sha256:…` digest in the Sublevate package. Grant this repository read access to the GHCR package for comparisons. If registry login fails, CI tries anonymous access. If the baseline cannot be resolved, scanned or parsed, CI warns and reports the candidate results alone.
