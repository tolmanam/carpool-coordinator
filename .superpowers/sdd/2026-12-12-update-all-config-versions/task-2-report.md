# Task 2 Report: Update GitHub Actions Configurations

## Summary

Updated the three requested GitHub Actions workflows for CI, Android CD, and web deployment:

- `.github/workflows/ci.yml`
- `.github/workflows/cd.yml`
- `.github/workflows/deploy_web.yml`

## Changes

- Pinned `actions/checkout` to `v7.0.1`.
- Pinned `actions/setup-java` to `v6.3.0` and set Java 25 with Zulu distribution and `problem-matcher: true` in all three workflows.
- Pinned `android-actions/setup-android` to `v4.0.4` in the CD workflow.
- Pinned `subosito/flutter-action` to `v2.23.0` in all three workflows.
- Pinned `actions/upload-artifact` to `v7.0.2` and `softprops/action-gh-release` to `v3.0.5` in the CD workflow.
- Pinned `actions/configure-pages` to `v6.0.0`, `actions/upload-pages-artifact` to `v5.0.0`, and `actions/deploy-pages` to `v5.0.1` in the web deployment workflow.

## Preserved Behavior

- Stable Flutter channel selection and action cache settings remain unchanged.
- CI test commands and event filters remain unchanged.
- APK build Dart defines and output path remain unchanged.
- Release publishing settings, permissions, and release file remain unchanged.
- Web build base-href and Dart defines remain unchanged.
- GitHub Pages permissions and concurrency behavior remain unchanged.
- No `pubspec.yaml` or Android source/configuration files were modified as part of this task.

## Validation

- Pre-change action/Java check failed as expected because old action releases and Java 17 remained in the workflows.
- Exact action-pin and Java 25 verification passed for all three workflows.
- Ruby workflow syntax validation passed:
  `ruby -e 'require "yaml"; Dir[".github/workflows/*.{yml,yaml}"].each { |f| YAML.load_file(f, aliases: true) }'`
- Scoped Git diff confirmed changes are limited to the three workflow files.

## Concerns

- None identified.
