import { execFileSync } from 'node:child_process';
import { resolve } from 'node:path';
import { test, expect } from 'e2e';

// simpane sends the input, through the fake terminal that plays Ghostty's part (tools/drive.py);
// e2e reads the result from the device's accessibility tree. No agent and no model.
const root = resolve(import.meta.dirname, '../..');
const binary = process.env.SIMPANE_BINARY ?? resolve(root, '.build/release/simpane');
const udid = process.env.SIMPANE_UDID ?? '';

function drive(...args: string[]) {
  execFileSync('python3', [resolve(root, 'tools/drive.py'), binary, udid, ...args], { stdio: 'inherit', timeout: 60_000 });
}

type Box = { x: number; y: number; width: number; height: number };
// boundingBox() and viewport() are in points; drive.py wants 0...1 across the phone's screen.
function centre(box: Box, size: { width: number; height: number }) {
  return [String((box.x + box.width / 2) / size.width), String((box.y + box.height / 2) / size.height)];
}

test.beforeAll(() => {
  if (!udid) throw new Error('Set SIMPANE_UDID to a throwaway simulator: the suite sends it real touches.');
});

test('a click in simpane taps the row under it', async ({ app, device, screen }) => {
  await app.open();
  const general = (await screen.getByText('General', { exact: true }).boundingBox())!;
  drive('tap', ...centre(general, await device.viewport()));
  await expect(screen.getByText('About', { exact: true })).toBeVisible();
});

test('keys typed in simpane reach the focused field', async ({ app, device, screen }) => {
  await app.restart();
  const search = (await screen.getByRole('textbox').first().boundingBox())!;
  drive('tap', ...centre(search, await device.viewport()));
  // A new simulator takes the Mac's keyboard, so on a Japanese Mac the letters turn into kana:
  // what matters here is that simpane's keys reached the field.
  drive('type', 'Wallpaper');
  await expect(screen.getByRole('textbox').first()).toHaveValue(/\S/, { timeout: 15_000 });
});

test('the wheel in simpane scrolls the list', async ({ app, screen }) => {
  await app.restart();
  const before = (await screen.getByText('General', { exact: true }).boundingBox())!;
  drive('scroll', '0.5', '0.6', '12');
  const after = await screen.getByText('General', { exact: true }).boundingBox();
  expect(after === null || after.y < before.y - 50).toBe(true);
});
