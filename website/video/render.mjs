// Renders scene.html to tinykoe-promo.mp4: one screenshot per frame, piped to ffmpeg.
//   node render.mjs [out.mp4] [--stills 1.0,7.5,...]
import { chromium } from "playwright-core";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";
import os from "node:os";
import fs from "node:fs";

const here = path.dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const stillsAt = args.includes("--stills") ? args[args.indexOf("--stills") + 1].split(",").map(Number) : null;
const out = path.resolve(args.find((a) => a.endsWith(".mp4")) ?? path.join(here, "silent.mp4"));
const FPS = 30;

// Use a Chromium that Playwright already downloaded, or $CHROMIUM.
function findChromium() {
  if (process.env.CHROMIUM) return process.env.CHROMIUM;
  const cache = path.join(os.homedir(), "Library/Caches/ms-playwright");
  const dirs = fs.readdirSync(cache).filter((d) => d.startsWith("chromium_headless_shell-")).sort().reverse();
  for (const d of dirs) {
    const root = path.join(cache, d);
    for (const sub of fs.readdirSync(root)) {
      const bin = path.join(root, sub, "chrome-headless-shell");
      if (fs.existsSync(bin)) return bin;
    }
  }
  throw new Error("No Chromium found; set CHROMIUM=/path/to/chrome");
}

const browser = await chromium.launch({ executablePath: findChromium() });
const page = await browser.newPage({ viewport: { width: 1920, height: 1080 }, deviceScaleFactor: 1 });
await page.goto("file://" + path.join(here, "scene.html"));
await page.evaluate(() => document.fonts.ready);
await page.waitForFunction(() => [...document.images].every((i) => i.complete));

if (stillsAt) {
  for (const t of stillsAt) {
    await page.evaluate((t) => window.render(t), t);
    await page.screenshot({ path: path.join(here, `still-${t}.png`) });
  }
  console.log("stills written");
  await browser.close();
  process.exit(0);
}

const duration = await page.evaluate(() => window.DURATION);
const ff = spawn("ffmpeg", ["-y", "-loglevel", "error", "-f", "image2pipe", "-framerate", String(FPS), "-c:v", "mjpeg", "-i", "-",
  "-c:v", "libx264", "-preset", "slow", "-crf", "18", "-pix_fmt", "yuv420p", "-movflags", "+faststart", out], { stdio: ["pipe", "inherit", "inherit"] });
const frames = Math.round(duration * FPS);
for (let i = 0; i < frames; i++) {
  await page.evaluate((t) => window.render(t), i / FPS);
  const buf = await page.screenshot({ type: "jpeg", quality: 95 });
  if (!ff.stdin.write(buf)) await new Promise((r) => ff.stdin.once("drain", r));
  if (i % 150 === 0) console.log(`frame ${i}/${frames}`);
}
ff.stdin.end();
await new Promise((r) => ff.on("close", r));
await browser.close();
console.log("wrote", out);
