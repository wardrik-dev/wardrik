// Takes screenshots and recordings of a page for wardrik-app-screenshot and wardrik-app-record.
const { execFileSync } = require("node:child_process");
const { createRequire } = require("node:module");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const USAGE = `Usage:
  wardrik-app-screenshot URL FILE.png [--full] [--size WIDTHxHEIGHT] [STEP...]
  wardrik-app-record URL FILE.gif|FILE.webm [--size WIDTHxHEIGHT] [STEP...]

Opens URL in Chromium, runs each STEP in order, and saves FILE. A pull request plays a .gif in
place, and shows a .webm as a link. A .gif needs ffmpeg.

Steps. TARGET is a Playwright locator, such as 'text=Add one' or '#count':
  --click TARGET         click it
  --hover TARGET         move the mouse over it
  --fill TARGET TEXT     type TEXT in a field
  --press KEY            press a key, such as Enter
  --wait MS              wait for MS milliseconds
  --see TARGET           wait until it can be seen

Fails if the page doesn't load, or a TARGET isn't there within 10 seconds.`;

const STEPS = {
  "--click": [1, (page, target) => page.locator(target).first().click()],
  "--hover": [1, (page, target) => page.locator(target).first().hover()],
  "--fill": [2, (page, target, text) => page.locator(target).first().fill(text)],
  "--press": [1, (page, key) => page.keyboard.press(key)],
  "--wait": [1, (page, ms) => page.waitForTimeout(Number(ms))],
  "--see": [1, (page, target) => page.locator(target).first().waitFor()],
};

function fail(message) {
  console.error(message);
  process.exit(1);
}

function parse([mode, ...args]) {
  if (args.includes("--help") || args.length === 0) {
    console.log(USAGE);
    process.exit(0);
  }

  const options = { mode, size: { width: 1280, height: 720 }, full: false, steps: [], places: [] };
  while (args.length > 0) {
    const arg = args.shift();
    if (arg === "--full") options.full = true;
    else if (arg === "--size") options.size = parseSize(args.shift());
    else if (STEPS[arg]) options.steps.push([arg, take(arg, args)]);
    else if (arg.startsWith("--")) fail(`There's no option ${arg}.\n\n${USAGE}`);
    else options.places.push(arg);
  }

  if (options.places.length !== 2) fail(`Give one URL and one file.\n\n${USAGE}`);
  const [url, file] = options.places;
  const kinds = mode === "record" ? [".gif", ".webm"] : [".png"];
  if (!kinds.includes(path.extname(file))) fail(`The file must end in ${kinds.join(" or ")}.`);
  return { ...options, url, file: path.resolve(file) };
}

function parseSize(text) {
  const match = /^(\d+)x(\d+)$/.exec(text || "");
  if (!match) fail("--size takes a width and height, such as 1280x720.");
  return { width: Number(match[1]), height: Number(match[2]) };
}

function take(step, args) {
  const values = args.splice(0, STEPS[step][0]);
  if (values.length < STEPS[step][0]) fail(`${step} needs ${STEPS[step][0]} value(s).`);
  if (step === "--wait" && !/^\d+$/.test(values[0])) fail("--wait takes milliseconds.");
  return values;
}

// The project in the current directory may have a Playwright whose browser isn't installed, so each
// Playwright found is tried.
async function launch() {
  const errors = [];
  for (const directory of listDirectories()) {
    try {
      const { chromium } = createRequire(path.join(directory, "x.js"))("playwright");
      return await chromium.launch();
    } catch (error) {
      errors.push(error.message.split("\n")[0]);
    }
  }
  fail(
    `This needs Playwright with Chromium. Run: npm install playwright && npx playwright install --with-deps chromium\n${errors.join("\n")}`,
  );
}

function listDirectories() {
  const directories = [process.cwd()];
  const saved = path.join(__dirname, "..", "directory");
  if (fs.existsSync(saved)) directories.push(fs.readFileSync(saved, "utf8").trim());
  try {
    const root = execFileSync("npm", ["root", "-g"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] });
    directories.push(root.trim());
  } catch {}
  return directories;
}

async function run(options) {
  const recording = options.mode === "record";
  if (options.file.endsWith(".gif")) checkFfmpeg();
  const browser = await launch();
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "wardrik-"));
  const context = await browser.newContext({
    viewport: options.size,
    ...(recording && { recordVideo: { dir: temporary, size: options.size } }),
  });
  context.setDefaultTimeout(10_000);
  const page = await context.newPage();
  const problems = watch(page);

  try {
    await open(page, options.url);
    if (recording) await page.waitForTimeout(700);
    for (const [step, values] of options.steps) {
      await runStep(page, step, values);
      if (recording && step !== "--wait") await page.waitForTimeout(700);
    }
    fs.mkdirSync(path.dirname(options.file), { recursive: true });
    if (!recording) await page.screenshot({ path: options.file, fullPage: options.full });
    await context.close();
    if (recording) save(await page.video().path(), options.file);
  } finally {
    await browser.close();
    fs.rmSync(temporary, { recursive: true, force: true });
  }
  report(options, problems);
}

function watch(page) {
  const problems = [];
  page.on("pageerror", (error) => problems.push(error.message));
  page.on("console", (message) => {
    if (message.type() === "error") problems.push(message.text());
  });
  return problems;
}

async function open(page, url) {
  const response = await page.goto(url, { waitUntil: "load" });
  if (response && response.status() >= 400) throw new Error(`${url} answered ${response.status()}.`);
}

async function runStep(page, step, values) {
  try {
    await STEPS[step][1](page, ...values);
  } catch (error) {
    throw new Error(`${step} ${values.join(" ")} failed: ${error.message.split("\n")[0]}`);
  }
}

function checkFfmpeg() {
  try {
    execFileSync("ffmpeg", ["-version"], { stdio: "ignore" });
  } catch {
    fail("A .gif needs ffmpeg, which isn't installed here. Install it, or save a .webm.");
  }
}

function save(video, file) {
  if (file.endsWith(".webm")) return fs.copyFileSync(video, file);
  const filter =
    "fps=12,scale='min(800,iw)':-1:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse";
  execFileSync("ffmpeg", ["-v", "error", "-y", "-i", video, "-vf", filter, file]);
}

function report(options, problems) {
  console.log(`Saved ${options.file} (${fs.statSync(options.file).size} bytes).`);
  if (problems.length === 0) return console.log("The page logged no errors.");
  console.log(`The page logged ${problems.length} error(s):\n${problems.slice(0, 10).join("\n")}`);
}

run(parse(process.argv.slice(2))).catch((error) => fail(error.message));
