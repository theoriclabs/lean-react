import spec.Schema

/-! Read models. `fields` is the security boundary: only these columns (and `derived`
    inputs, which pass the same checks) are ever read. -/
namespace TSimApp
open LeanDb.Model LeanApi.Core Benchmarks AppData

view% VerifiedBenchmarks from KernelRun where
  join := [k : Kernel on kernel]
  fields := [id, hardware, shapeLabel, actualNs, simulatedNs, evidence,
             slug := k.slug, title := k.title, family := k.family, dtype := k.dtype]
  derived := [errorPct := pctError actualNs simulatedNs]
  where := [publishOnWeb == true, isLatest == true, status == .verified]
  filterBy := [hardware : Hardware]
  orderBy := [absErrorBps, actualNs, simulatedNs]
  defaultOrder := .asc .absErrorBps
  page := .cursor (defaultLimit := 40, maxLimit := 100, count := true)
  requireIndex := true

view% KernelCatalog from Kernel where
  fields := [slug, title, family, origin, dsl, dtype, upstreamRepo, playgroundEnabled]
  where := [publishOnWeb == true]
  filterBy := [family : Option KernelFamily, origin : Option KernelOrigin]
  orderBy := [slug]
  defaultOrder := .asc .slug
  page := .cursor (defaultLimit := 40, maxLimit := 100)
  requireIndex := true

view% KernelDetail from KernelRun where
  join := [k : Kernel on kernel, c : BenchmarkCampaign on campaign]
  fields := [runKey, hardware, shapeLabel, actualNs, simulatedNs, evidence, status, profile,
             title := k.title, sourceUrl := k.sourceUrl,
             simulatorSha := c.simulatorSha, reproCommand := c.reproCommand]
  derived := [errorPct := pctError actualNs simulatedNs]
  where := [publishOnWeb == true, isLatest == true]
  filterBy := [kernel : Ref Kernel]
  orderBy := [hardware]
  defaultOrder := .asc .hardware
  page := .cursor (defaultLimit := 12, maxLimit := 48)
  requireIndex := true

/-- Published open-source/benchmark kernel source is public so anonymous visitors can browse /playground and /playground/k/:slug. -/
view% PlaygroundSeed from Kernel where
  fields := [slug, title, dsl, sourceCode, defaultManifest]
  where := [publishOnWeb == true, playgroundEnabled == true]
  page := .byKey bySlug

/-- Principal-scoped: another owner's row reads as `none`, exactly like a missing row. -/
view% SavedUserRun from UserRun where
  fields := [id, hardware, dsl, manifest, source, output, createdAt]
  principal := owner
  page := .byId

end TSimApp
