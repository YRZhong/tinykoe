// Renders og.html to ../public/img/og.png (1200x630 at 2x).
import { chromium } from "../video/node_modules/playwright-core/index.mjs";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
function findChromium() {
  if (process.env.CHROMIUM) return process.env.CHROMIUM;
  const cache = path.join(process.env.HOME, "Library/Caches/ms-playwright");
  const dir = fs.readdirSync(cache).filter(d => d.startsWith("chromium_headless_shell-")).sort().reverse()[0];
  const root = path.join(cache, dir);
  const sub = fs.readdirSync(root).find(s => fs.existsSync(path.join(root, s, "chrome-headless-shell")));
  return path.join(root, sub, "chrome-headless-shell");
}
const browser = await chromium.launch({ executablePath: findChromium() });
const page = await browser.newPage({ viewport: { width: 1200, height: 630 }, deviceScaleFactor: 2 });
await page.goto("file://" + path.join(here, "og.html"));
await page.evaluate(async () => { await document.fonts.ready; await Promise.all([...document.images].map(i => i.decode())); });
const out = path.join(here, "../public/img/og.png");
await page.screenshot({ path: out });
await browser.close();
console.log("wrote", out);
