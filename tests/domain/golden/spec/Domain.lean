import LeanDb.Model
import LeanApi.Core

/-! The ubiquitous language of tsim-app. Each type exists once; impl/ never redefines one. -/
namespace TSimApp
open LeanDb.Model LeanApi.Core

inductive Hardware where
  | H200 | B200 | B300 | GB300
  deriving Domain, BEq

def Hardware.calibrated : Hardware → Bool
  | .H200 | .B200 | .B300 => true
  | .GB300 => false

inductive KernelDsl where
  | cuda | triton | ptx | cute
  deriving Domain, BEq
inductive KernelFamily where
  | rmsnorm | layernorm | gemm | attention | softmax | rope | swiglu | activation
  | reduction | elementwise | moe | quant | multiOp | other
  deriving Domain, BEq
inductive KernelOrigin where
  | inRepo | kernelbench | liger | flashinfer | vllm | sglang | flaggems | cutlass
  | thunderkittens | deepgemm | community
  deriving Domain, BEq
/-- What archived silicon evidence establishes. -/
inductive BenchmarkEvidence where
  | exactBytes | allclose | archivedTiming | archivedTimingSum
  deriving Domain, BEq
inductive RunStatus where
  | verified | simOnly | refused | compileFailed
  deriving Domain, BEq
/-- Progress streamed by `SimulateKernel`. -/
inductive SimStage where
  | queued | compiling | executing | profiling
  deriving Domain, BEq

/-! Profiler leaf records: frozen, shared by every `StoredProfilerOutput` version. -/
structure Stall where
  cause : String
  bps : Nat
  deriving Domain
structure Hotspot where
  pc : String
  opcode : String
  stallCycles : Nat
  deriving Domain
structure ResourceUse where
  registersPerThread : Nat
  occupancyBps : Nat
  deriving Domain
structure Profile where
  caseId : String
  cycles : Option Nat
  predictedPs : Option Nat
  resources : Option ResourceUse
  stalls : List Stall
  hotspots : List Hotspot
  deriving Domain

/-- Frozen v1 shape. Never edit a published version; add the next one. -/
structure ProfilerOutputV1 where
  status : String
  simulatorVersion : String
  profiles : List Profile
  deriving Domain
structure ProfilerOutput where
  status : RunStatus
  simulatorSha : String
  profiles : List Profile
  deriving Domain

/-- Crack B: every persisted simulator output stays decodable forever. -/
inductive StoredProfilerOutput where
  | v1 (output : ProfilerOutputV1)
  | v2 (output : ProfilerOutput)
  deriving Versioned

/-- Exhaustive: adding `.v3` fails here until every older version maps forward. -/
def StoredProfilerOutput.latest : StoredProfilerOutput → ProfilerOutput
  | .v1 o => { status := if o.status == "verified" then .verified else .simOnly,
               simulatorSha := o.simulatorVersion, profiles := o.profiles }
  | .v2 o => o

/-- Authored launch-manifest JSON. `SimEngine` checks its semantics. -/
inductive StoredManifest where
  | v1 (json : String)
  deriving Versioned

def StoredManifest.latest : StoredManifest → String
  | .v1 json => json

/-- Every way a simulation can fail. Payload variants get their codec when published. -/
inductive SimError where
  | sourceSize | manifestTooLarge | secretInInput
  | uncalibrated (hardware : Hardware)
  | invalidManifest (detail : String)
  | compileFailed (detail : String) (line : Option Nat)
  | refused (code : String)
  | forbidden | tosRequired | rateLimited
  | timedOut | cancelled | engineUnavailable

/-- The engine's own closed failures, mapped totally into `SimError`. -/
inductive EngineFailure where
  | invalidManifest (detail : String)
  | compileFailed (detail : String) (line : Option Nat)
  | refused (code : String)
  | rateLimited | unavailable

def SimError.ofEngine : EngineFailure → SimError
  | .invalidManifest d => .invalidManifest d
  | .compileFailed d line => .compileFailed d line
  | .refused code => .refused code
  | .rateLimited => .rateLimited
  | .unavailable => .engineUnavailable

/-- Gateway-verified identity (Clerk at the edge). No local password table. Only the runtime
    builds one, and `Subject` has no wire codec, so it can never arrive as request input. -/
structure Viewer where
  private mk ::
  subject : Subject
  allowed : Bool
  emailVerified : Bool
  deriving ExternalPrincipal

/-- Crack A: a rule names its failure in its type. -/
def Viewer.mayRun (v : Viewer) : Rule SimError (v.allowed = true ∧ v.emailVerified = true) :=
  Rule.check _ .forbidden

def maxSourceBytes : Nat := 64 * 1024
def maxManifestBytes : Nat := 24 * 1024
structure RunDraft where
  hardware : Hardware
  dsl : KernelDsl
  manifest : String
  source : String
  deriving Domain, BEq

namespace RunDraft
def sourceFits (d : RunDraft) :
    Rule SimError (0 < d.source.utf8ByteSize ∧ d.source.utf8ByteSize ≤ maxSourceBytes) :=
  Rule.check _ .sourceSize
def manifestFits (d : RunDraft) : Rule SimError (d.manifest.utf8ByteSize ≤ maxManifestBytes) :=
  Rule.check _ .manifestTooLarge
def calibrated (d : RunDraft) : Rule SimError (d.hardware.calibrated = true) :=
  Rule.check _ (.uncalibrated d.hardware)
def noSecrets (d : RunDraft) :
    Rule SimError ((d.source.contains "tsim_live_" || d.manifest.contains "tsim_live_") = false) :=
  Rule.check _ .secretInInput
/-- The same rules, live in the browser (`useDraft`) and enforced by `SimulateKernel`. -/
def problems (d : RunDraft) : List SimError :=
  [d.sourceFits.error?, d.manifestFits.error?, d.calibrated.error?, d.noSecrets.error?].filterMap id
end RunDraft

/-- Signed simulator error against silicon, in percent with two decimals (`-4.30`). -/
def pctError (actual simulated : Option (ScaledInt 3)) : Option (ScaledInt 2) := do
  let bps ← (← simulated).basisPoints (← actual)
  (ScaledInt.ofRaw bps).toOption

end TSimApp
