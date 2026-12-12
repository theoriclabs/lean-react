# Releasing

LeanJS reads Lean's compiler IR, so every LeanReact release supports exactly one Lean minor version. The README's [Lean versions](../README.md#lean-versions) table maps each Lean version to its tags.

## A release for a Lean version

1. Move `lean-toolchain` to the new Lean release, update the pinned LeanOntology, LeanDB and LeanAPI revisions to ones built for it, and update the Lean version LeanJS stamps into generated modules (`engine/LeanJS/Compiler.lean`).
2. For a new Lean minor version, bump the LeanReact minor version. Set the release version in `lakefile.toml` and run `npm version <version> --no-git-tag-version` to update `package.json` and `package-lock.json`. Update the release link, dependency example and Lean versions table in the README. Keep earlier tags in their original rows.
3. Run `node scripts/check-versions.mjs` for the toolchain, compiler stamp and README table. Run `npm run test:docs` for the npm version and lockfile checks. Run `npm test` for the regular suite.
4. After merging, fetch `origin/main` and check out the release commit. Verify the version before tagging it.

   ```sh
   tag="v$(node -p 'require("./package.json").version')"
   node scripts/check-versions.mjs --tag "$tag" && git tag "$tag" && git push origin "$tag"
   ```

The [release workflow](../.github/workflows/release.yml) checks the tag matches `lakefile.toml`, builds and tests the tagged commit, and publishes a GitHub release that names the Lean version.

## Lean release candidates

[`lean-rc.yml`](../.github/workflows/lean-rc.yml) runs weekly (and on demand). It finds the newest `leanprover/lean4` release candidate; when that is newer than `lean-toolchain`, it builds against it and runs the compiler and runtime suites. A failure there is a heads-up for the next Lean version, not a broken `main`.
