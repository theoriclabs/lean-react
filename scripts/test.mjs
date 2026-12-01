import { run } from './process.mjs';
import { projectRoot } from './build.mjs';

const cwd = projectRoot;
await run('node', ['scripts/check-boundaries.mjs'], { cwd });
await run('lake', ['env', 'lean', '--run', 'tests/Run.lean', 'compiler'], { cwd });
await run('bash', ['tests/runtime/check-lean.sh'], { cwd });
await run('lake', ['env', 'lean', '--run', 'tests/integration/Queries.lean'], { cwd });
await run('lake', ['env', 'lean', '--run', 'tests/integration/Cells.lean'], { cwd });
await run('node', ['--test', 'tests/runtime/*.test.mjs'], { cwd });
await run('lake', ['env', 'lean', '-R', 'examples/lean', 'examples/lean/Examples/Smoke.lean'], { cwd });
await run('lake', ['env', 'lean', '-R', 'examples/lean', 'examples/lean/Examples/GenerateDomain.lean'], { cwd });
await run('lake', ['env', 'lean', '-R', 'examples/lean', 'examples/lean/Examples/Generate.lean'], { cwd });
await run('lake', ['env', 'lean', '--run', 'examples/lean/Examples/GenerateClient.lean'], { cwd });
await run('lake', ['env', 'lean', '-R', 'examples/lean', 'examples/lean/Examples/GenerateComposability.lean'], { cwd });
await run('lake', ['env', 'lean', '-R', 'examples/lean', 'examples/lean/Examples/GenerateApp.lean'], { cwd, env: { ...process.env, LEAN_NUM_THREADS: '1' } });
await run('node', ['--test', 'tests/integration/*.test.mjs'], { cwd });
// What the generated example modules carry (LeanJS size report).
await run('node', ['scripts/size-report.mjs', 'examples/generated/tickets.manifest.json', 'examples/generated/smoke.manifest.json', 'examples/generated/collections.manifest.json', '--top', '8'], { cwd });
await run('node', ['tests/domain/check.mjs'], { cwd });
// LeanJS output is byte-identical across Lean processes and thread counts (THE-293).
await run('node', ['scripts/check-determinism.mjs'], { cwd });
await run('node', ['node_modules/typescript/bin/tsc', '--noEmit'], { cwd });
await run('node', ['scripts/check-manifests.mjs'], { cwd });
await run('node', ['scripts/check-versions.mjs'], { cwd });
