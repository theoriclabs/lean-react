import { defineConfig } from '@playwright/test';

export default defineConfig({
  testDir: './tests/browser',
  testMatch: ['tickets.spec.mjs', 'composability.spec.mjs', 'showcase.spec.mjs', 'forms.spec.mjs', 'handles.spec.mjs', 'router.spec.mjs', 'svg.spec.mjs', 'large.spec.mjs', 'declarative.spec.mjs'],
  workers: 1,
  use: {
    baseURL: 'http://127.0.0.1:4173',
    viewport: { width: 1360, height: 1000 },
    launchOptions: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH
      ? { executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH } : {},
  },
  webServer: [{
    command: 'node scripts/dev.mjs --no-build',
    url: 'http://127.0.0.1:4173',
    timeout: 15_000,
  }, {
    // The LR-2 declarative pages (`declarative.spec.mjs`), built by `node scripts/build-declarative.mjs`.
    command: 'node tests/browser/declarative/server.mjs',
    url: 'http://127.0.0.1:4174/__e2e/state',
    timeout: 15_000,
  }],
});
