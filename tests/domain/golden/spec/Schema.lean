import spec.Domain

/-! Persistence. `benchmarks_*` tables hold verified evidence, written only by impl/Seed;
    `app_*` tables hold user data, written only by published operations. -/
namespace TSimApp
open LeanDb.Model LeanApi.Core

partition% Benchmarks as "benchmarks" (published := .readOnly)
partition% AppData as "app"

namespace Benchmarks
structure Kernel where
  slug : String
  title : String
  dsl : KernelDsl
  family : KernelFamily
  origin : KernelOrigin
  dtype : String
  upstreamRepo : String
  sourceUrl : String
  sourceCode : String
  defaultManifest : StoredManifest
  publishOnWeb : Bool
  playgroundEnabled : Bool
  deriving Entity
constraint Kernel.bySlug : unique slug
index Kernel.byPublished    : (publishOnWeb, slug)
index Kernel.byFamily       : (publishOnWeb, family, slug)
index Kernel.byOrigin       : (publishOnWeb, origin, slug)
index Kernel.byFamilyOrigin : (publishOnWeb, family, origin, slug)

structure BenchmarkCampaign where
  campaignKey : String
  hardware : Hardware
  simulatorSha : String
  sourceSha256 : String
  reproCommand : Option String
  deriving Entity
constraint BenchmarkCampaign.byKey : unique campaignKey

structure KernelRun where
  runKey : String
  kernel : Ref Kernel
  campaign : Ref BenchmarkCampaign
  hardware : Hardware
  shapeLabel : String
  actualNs : Option (ScaledInt 3)
  simulatedNs : Option (ScaledInt 3)
  /-- Sort key only. Displays use the derived, never-stale `errorPct`. -/
  absErrorBps : Option (ScaledInt 2)
  evidence : Option BenchmarkEvidence
  status : RunStatus
  profile : Option StoredProfilerOutput
  publishOnWeb : Bool
  isLatest : Bool
  deriving Entity
constraint KernelRun.byKey : unique runKey
index KernelRun.byError     : (hardware, publishOnWeb, isLatest, status, absErrorBps)
index KernelRun.byActual    : (hardware, publishOnWeb, isLatest, status, actualNs)
index KernelRun.bySimulated : (hardware, publishOnWeb, isLatest, status, simulatedNs)
index KernelRun.byKernel    : (kernel, publishOnWeb, isLatest, hardware)

end Benchmarks

namespace AppData
structure UserRun where
  owner : Subject
  hardware : Hardware
  dsl : KernelDsl
  manifest : StoredManifest
  source : String
  output : StoredProfilerOutput
  createdAt : Time
  deriving Entity
index UserRun.byOwner : (owner, createdAt)

structure TosAcceptance where
  owner : Subject
  version : String
  acceptedAt : Time
  deriving Entity
constraint TosAcceptance.byOwnerVersion : unique (owner, version)

end AppData
end TSimApp

/-! lean-react fixture shim (not part of the golden spec): LeanDB v0.11.1 realizes an entity's
generated operations (`insert`, `find`, constraint lookups) only in the entity's own module, so
the operations `spec/Api.lean` and the test seeder call are realized here, once. -/
namespace TSimApp.Fixture
open TSimApp.Benchmarks TSimApp.AppData
def realizedOperations :=
  (@Kernel.insert, @BenchmarkCampaign.insert, @KernelRun.insert, @UserRun.insert,
   @TosAcceptance.insert, @TosAcceptance.byOwnerVersion.find)
end TSimApp.Fixture
