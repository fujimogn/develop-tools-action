# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.3.13] - 2026-12-15

### Fixed

- Install pinned Bun in CI so the resolver fixture tests can start their test server.

## [0.3.12] - 2026-12-15

### Fixed

- Resolve the pinned Bun version on all platform-check runners without Python.

- Pass GitHub authorization headers to curl through standard input so tokens stay out of command-line arguments.

## [0.3.11] - 2026-12-12

### Added

- Skip GitHub-hosted macOS jobs when `release.macosPreflight` is set to `"mini-only"`. macOS must still be listed in `platforms`; the workflow keeps the other declared platforms.
- Run the argument array in `platformCheck.command` from the repository root instead of the built-in Cargo checks. Setup still runs first. Use a compatible CLI and omit `cargoWorkspace` and `runIgnored` when declaring this option.

## [0.3.10] - 2026-12-12

### Fixed

- Keep Linux platform-check build artifacts available through testing by isolating Cargo commands started by tests.

## [0.3.9] - 2026-12-12

### Added

- Allow repositories to opt into generic CPU Cargo checks with `platformCheck.cpu: "generic"`.

### Fixed

- Reclaim Cargo build artifacts between workspaces on Linux and log free disk space around cleanup.

## [0.3.8] - 2026-12-07

### Changed

- Limit platform planning to one minute and each platform job to 45 minutes.
- Update `taiki-e/install-action` to 2.90.12 in the platform-check workflow.

### Fixed

- Stop the resolver when its temporary directory path is empty instead of expanding the cleanup to `/*`, matching the CLI resolver.

## [0.3.7] - 2026-11-12

### Changed

- Update `taiki-e/install-action` from 2.90.2 to 2.90.3 in the platform-check workflow.

## [0.3.6] - 2026-11-09

### Changed

- Pass the workflow token to `resolve`, so release assets are downloaded through the authenticated GitHub API with bounded retries. No new required input. Checksum verification is unchanged.

## [0.3.5] - 2026-10-25

### Changed

- The bundled resolver and `platform-check.yml` no longer read a root `.develop-tools.json`. A file left only at that path fails and names `.config/develop-tools.json` as the place to move it. Both files still fail.

## [0.3.4] - 2026-10-25

### Fixed

- Fix the v0.3.3 macOS Bun version resolver on runner Python without `tomllib`.

## [0.3.3] - 2026-10-25

### Changed

- `platform-check.yml`: when `platformCheck.bun` is true, resolve Bun from `.config/mise.toml` `[tools].bun` first and from `.tool-versions` only when that mise file is absent. A broken or non-pinned mise value stops the job, and the two versions must match when both exist. The published version is unchanged.
- README and the `platform-check.yml` header now name `.config/develop-tools.json` as the manifest location; the legacy root `.develop-tools.json` is still read.

## [0.3.2] - 2026-10-23

### Added

- Look for the manifest at `.config/develop-tools.json` first and at `.develop-tools.json` second, in both `platform-check.yml` (unless the caller sets `MANIFEST`) and the bundled resolver. Each one fails when both files exist.

## [0.3.1] - 2026-10-21

### Added

- `platform-check.yml`: `platformCheck.cargoWorkspace` takes one path or a list of paths, and `platformCheck.runIgnored` runs the ignored tests a nextest filterset matches.

## [0.3.0] - 2026-10-21

### Added

- Reusable workflow `platform-check.yml` that builds and tests the caller's Cargo workspace on every OS declared in `.develop-tools.json` (`platforms`: `linux`, `macos`, `windows`). An invalid declaration fails the plan job, and no OS check runs without a declaration.

### Changed

- Install checksum-pinned public release binaries without a caller-provided token. The bundled resolver returns the verified bin directory without running a tool during installation.

## [0.2.0] - 2026-10-18

### Changed

- Continue the action after 1.0.x under a 0.x version: patch for changes callers can adopt without adjustment, minor when callers must adjust, and major only after an explicit stability declaration.
- Document a commit-SHA-pinned `v0.2.0` example. The published 1.0.x tags and the working `v1` tag remain at their existing commits.

## [1.0.2] - 2026-10-13

### Changed

- Download the release with one `gh release download` call instead of three sequential `gh api` calls. Most of the gain comes from making one call instead of three, not from fetching the two assets concurrently. In 10 paired runs on a local machine against the real release, the install took a median 0.7 s less; the saving on GitHub-hosted runners has not been measured yet.

### Fixed

- Retry a failed release download up to three attempts, five seconds apart, so a transient GitHub error no longer fails the step (seen once on a child repository, where a rerun passed).

## [1.0.1] - 2026-10-12

### Fixed

- Tests use `grep` instead of `rg`, which GitHub-hosted runners do not provide; a missing `rg` had let the token-leak check pass silently.

## [1.0.0] - 2026-10-12

### Added

- Composite action to install manifest-pinned Linux x86_64 develop tools from a private GitHub Release using a caller-provided token.
- Verification against the committed SHA256 and release checksum list before installation.
- Offline fixture tests and CI for successful installation, checksum rejection, and token-free logs.
