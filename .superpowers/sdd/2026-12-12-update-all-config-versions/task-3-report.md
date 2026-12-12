# Task 3: GitLab CI and verification

## Status

Completed the GitLab image pin and static verification. Flutter SDK-dependent checks could not run because Flutter is not installed in this environment.

## CI update

Updated `.gitlab-ci.yml` to use the immutable reference:

`ghcr.io/cirruslabs/flutter@sha256:46691e311715845de03a3ba4753a475476936805b29431b1f00f1816981033f8`

The `3.50.3` manifest lookup in `ghcr.io/cirruslabs/flutter` returned HTTP 404 (`MANIFEST_UNKNOWN`). The previous `ghcr.io/cirrusci/flutter` token endpoint returned HTTP 403. The current `cirruslabs/flutter:stable` manifest was accessible; its index digest was pinned, then independently resolved by digest with HTTP 200 and matched exactly.

Stages (`test`, `build`), `PUB_BUILD_DIR`, test/build jobs, and existing build scripts and variables were preserved.

## Verification

- Ruby YAML parsing and static assertions for the immutable image reference, stages, variable, and jobs: PASS.
- `git diff --check`: PASS.
- GHCR digest resolution: PASS (HTTP 200, digest matched).
- `flutter --version`: NOT RUN successfully; failed with `/bin/bash: line 1: flutter: command not found` (exit 127). Therefore `flutter analyze`, `flutter test`, `flutter build apk --release`, and `flutter build web --release --base-href "/carpool-coordinator/"` were skipped because no usable SDK is installed.

## Commit and concerns

Commit: `a5d3cc2` (`Pin GitLab Flutter image digest`).

The image is pinned to the digest observed for the published `stable` reference, so it will not automatically track future Flutter releases. Update the digest deliberately when the desired image advances. Existing unrelated working-tree modifications were not staged or committed.

## Follow-up fix: use an exact published Flutter tag

The earlier digest resolved from the mutable `stable` tag was verified to contain Flutter 3.44.0, not the intended 3.50.3. The 3.50.3 tag (and 3.50.0–3.50.2) is not published, so `.gitlab-ci.yml` now uses the exact available tag `ghcr.io/cirruslabs/flutter:3.44.0`. This is explicit and reproducible, but it does not claim to satisfy the unavailable 3.50.3 requirement.

### Verification

- `ruby -e 'require "yaml"; YAML.parse_file(".gitlab-ci.yml"); puts "YAML parse: PASS"'`
  - Output: `YAML parse: PASS`
- `git diff --check`
  - Output: no errors (exit 0)
- `docker manifest inspect ghcr.io/cirruslabs/flutter:3.44.0`
  - Output: succeeded (exit 0); manifest includes the `linux/amd64` image digest `sha256:0a9de3b70b5b7b921a346eb2793e363dc22280849a4fd690d9dde99ce1c2b1b8` and the `linux/arm64` image digest `sha256:115caa0feebdf222517e72f3bdd4101366ef177f97da4d18bc9a7d2f910b79db`.
- `docker run --rm ghcr.io/cirruslabs/flutter:3.44.0 flutter --version`
  - Output: `Flutter 3.44.0`; `Dart 3.12.0` (exit 0).
