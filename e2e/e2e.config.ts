import type { E2EConfig } from 'e2e';
import { mobile } from '@e2e-dev/mobile';

// No agents and no model: every check is a locator with expect, which e2e runs locally.
// The device comes from --device (a throwaway simulator's UDID, from tools/e2e.sh or CI).
export default {
  tests: 'tests/**/*.e2e.ts',
  workers: 1,
  // agent-device builds its XCUITest runner on the first look at a new simulator, and that first
  // build fails on this setup while every later one works: one retry absorbs it (CI's default too).
  retries: 1,
  targets: [
    {
      name: 'ios',
      engine: mobile({ platform: 'ios' }),
      // English, whatever language the Mac (and so a new simulator) uses: the checks find rows by name.
      app: { bundleId: 'com.apple.Preferences', launchArguments: { AppleLanguages: ['en'], AppleLocale: 'en_US' } },
    },
  ],
} satisfies E2EConfig;
