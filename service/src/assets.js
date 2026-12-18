const fs = require("fs");
const path = require("path");
const { spawn } = require("child_process");
const net = require("net");

const ASSET_ROOT = path.resolve(path.join(__dirname, "..", "..", "assets", "creatures"));
const BLENDER_CANDIDATES = [
  process.env.BLENDER_PATH,
  "/Applications/Blender.app/Contents/MacOS/Blender",
  "/Applications/Blender 4.5.1.LTS.app/Contents/MacOS/Blender",
].filter(Boolean);

const SLUG = /^[a-z0-9](?:[a-z0-9_-]{0,30}[a-z0-9])?$/;
const MESHY_KEY_HINT = "set MESHY_API_KEY in service/.env";

const jobs = new Map();
const inflight = new Map();

function blenderPath() {
  return BLENDER_CANDIDATES.find((candidate) => fs.existsSync(candidate)) || "";
}

function portOpen(port) {
  return new Promise((resolve) => {
    const socket = net.connect({ host: "127.0.0.1", port }, () => {
      socket.end();
      resolve(true);
    });
    socket.on("error", () => resolve(false));
    socket.setTimeout(400, () => {
      socket.destroy();
      resolve(false);
    });
  });
}

function hasMeshyKey() {
  return Boolean(process.env.MESHY_API_KEY && String(process.env.MESHY_API_KEY).trim());
}

async function runtimeStatus() {
  return {
    meshy_key: hasMeshyKey(),
    meshy_key_hint: MESHY_KEY_HINT,
    blender: blenderPath(),
    blender_mcp: await portOpen(9876),
  };
}

function safeAssetId(id) {
  const value = String(id || "").trim().toLowerCase();
  if (!SLUG.test(value)) return "";
  return value;
}

function jobDir(id) {
  const slug = safeAssetId(id);
  if (!slug) throw new Error("invalid asset id");
  const dir = path.resolve(ASSET_ROOT, slug);
  if (dir !== ASSET_ROOT && !dir.startsWith(ASSET_ROOT + path.sep)) {
    throw new Error("invalid asset id");
  }
  return dir;
}

function cachedPaths(id) {
  const dir = jobDir(id);
  return {
    dir,
    source: path.join(dir, "meshy.glb"),
    blend: path.join(dir, "creature.blend"),
    glb: path.join(dir, "creature.glb"),
    sprites: path.join(dir, "sprites.png"),
    preview: path.join(dir, "preview.png"),
  };
}

function publicJob(job) {
  return {
    id: job.id,
    status: job.status,
    stage: job.stage,
    error: job.error || "",
    glb: job.glb || "",
    blend: job.blend || "",
    sprites: job.sprites || "",
    preview: job.preview || "",
  };
}

function logAsset(id, message) {
  console.log("[nemesis asset] " + id + " " + message);
}

function usefulError(error, stage) {
  const message = error && error.message ? String(error.message) : String(error || "unknown error");
  const prefix = stage ? stage + ": " : "";
  return (prefix + message).slice(0, 500);
}

async function meshy(pathname, options = {}) {
  if (!hasMeshyKey()) throw new Error("MESHY_API_KEY is not set. " + MESHY_KEY_HINT);
  const response = await fetch("https://api.meshy.ai" + pathname, {
    ...options,
    headers: {
      Authorization: "Bearer " + process.env.MESHY_API_KEY,
      "Content-Type": "application/json",
      ...(options.headers || {}),
    },
  });
  const text = await response.text();
  if (!response.ok) throw new Error("Meshy HTTP " + response.status + ": " + text.slice(0, 300));
  if (!text) return {};
  try {
    return JSON.parse(text);
  } catch (error) {
    throw new Error("Meshy returned invalid JSON: " + text.slice(0, 200));
  }
}

async function waitForTask(taskId) {
  if (!taskId) throw new Error("Meshy did not return a task id");
  for (let attempt = 0; attempt < 90; attempt += 1) {
    const task = await meshy("/openapi/v2/tasks/" + taskId);
    if (task.status === "SUCCEEDED") return task;
    if (task.status === "FAILED") {
      throw new Error((task.task_error && task.task_error.message) || "Meshy task failed");
    }
    await new Promise((resolve) => setTimeout(resolve, 5000));
  }
  throw new Error("Meshy task timed out");
}

function runBlender(source, blend, glb, sprites, preview) {
  const blender = blenderPath();
  if (!blender) return Promise.reject(new Error("Blender was not found"));
  const script = path.join(__dirname, "..", "blender", "refine_creature.py");
  const args = ["--background", "--python", script, "--", source, blend, glb];
  if (sprites && preview) args.push(sprites, preview);
  return new Promise((resolve, reject) => {
    const child = spawn(blender, args, {
      stdio: ["ignore", "pipe", "pipe"],
    });
    let log = "";
    child.stdout.on("data", (chunk) => { log += chunk; });
    child.stderr.on("data", (chunk) => { log += chunk; });
    child.on("error", reject);
    child.on("close", (code) => {
      if (log.trim()) console.log(log.trim().split("\n").slice(-12).join("\n"));
      if (code === 0 && fs.existsSync(glb) && (!sprites || fs.existsSync(sprites))) resolve();
      else reject(new Error("Blender refine failed: " + log.slice(-400)));
    });
  });
}

function markBlocked(job) {
  job.status = "blocked";
  job.stage = "needs_meshy_key";
  job.error = "MESHY_API_KEY is not set. " + MESHY_KEY_HINT;
  job.glb = "";
}

function markCached(job, paths) {
  job.status = "ready";
  job.stage = "cached";
  job.error = "";
  job.glb = paths.glb;
  job.blend = fs.existsSync(paths.blend) ? paths.blend : "";
  job.sprites = fs.existsSync(paths.sprites) ? paths.sprites : "";
  job.preview = fs.existsSync(paths.preview) ? paths.preview : "";
}

function visualsReady(paths) {
  return fs.existsSync(paths.glb) && fs.existsSync(paths.sprites) && fs.existsSync(paths.preview);
}

async function runJob(job, prompt) {
  const paths = cachedPaths(job.id);
  try {
    if (visualsReady(paths)) {
      markCached(job, paths);
      logAsset(job.id, "cached model, sprite sheet, and preview");
      return;
    }
    fs.mkdirSync(paths.dir, { recursive: true });
    job.blend = paths.blend;
    job.glb = paths.glb;
    job.sprites = paths.sprites;
    job.preview = paths.preview;
    if (!fs.existsSync(paths.glb)) {
      if (!hasMeshyKey()) {
        markBlocked(job);
        return;
      }
      job.stage = "meshy";
      logAsset(job.id, "starting Meshy generation");
      const created = await meshy("/openapi/v2/text-to-3d", {
        method: "POST",
        body: JSON.stringify({
          prompt: String(prompt || "").slice(0, 800),
          should_texture: true,
          texture_model: "meshy-7",
          target_formats: ["glb"],
        }),
      });
      const taskId = created.id || created.result;
      const task = await waitForTask(taskId);
      const url = task.output && task.output.model_urls && task.output.model_urls.glb;
      if (!url) throw new Error("Meshy finished without a GLB");
      const download = await fetch(url);
      if (!download.ok) throw new Error("GLB download failed: HTTP " + download.status);
      fs.writeFileSync(paths.source, Buffer.from(await download.arrayBuffer()));
      logAsset(job.id, "Meshy GLB saved");
    }
    job.stage = "blender";
    const source = fs.existsSync(paths.source) ? paths.source : paths.glb;
    logAsset(job.id, "refining model and baking sprite sheet");
    await runBlender(source, paths.blend, paths.glb, paths.sprites, paths.preview);
    if (!fs.existsSync(paths.glb)) throw new Error("Blender finished without creature.glb");
    if (!fs.existsSync(paths.sprites)) throw new Error("Blender finished without sprites.png");
    job.status = "ready";
    job.stage = "ready";
    job.error = "";
    job.glb = paths.glb;
    job.blend = paths.blend;
    job.sprites = paths.sprites;
    job.preview = paths.preview;
    logAsset(job.id, "ready glb=" + paths.glb + " sprites=" + paths.sprites + " preview=" + paths.preview);
  } catch (error) {
    job.status = "failed";
    job.error = usefulError(error, job.stage);
  } finally {
    inflight.delete(job.id);
  }
}

function startAsset(id, prompt) {
  const slug = safeAssetId(id);
  if (!slug) throw new Error("invalid asset id");
  const existing = jobs.get(slug);
  if (existing && (existing.status === "running" || existing.status === "ready" || inflight.has(slug))) {
    return publicJob(existing);
  }
  const paths = cachedPaths(slug);
  if (visualsReady(paths)) {
    const job = {
      id: slug,
      status: "ready",
      stage: "cached",
      glb: paths.glb,
      blend: fs.existsSync(paths.blend) ? paths.blend : "",
      sprites: paths.sprites,
      preview: paths.preview,
      error: "",
    };
    jobs.set(slug, job);
    logAsset(slug, "serving cached visuals");
    return publicJob(job);
  }
  const job = {
    id: slug,
    status: "running",
    stage: "queued",
    glb: "",
    blend: "",
    sprites: "",
    preview: "",
    error: "",
  };
  jobs.set(slug, job);
  if (!hasMeshyKey() && !fs.existsSync(paths.glb)) {
    markBlocked(job);
    return publicJob(job);
  }
  logAsset(slug, "queued");
  const pending = runJob(job, prompt);
  inflight.set(slug, pending);
  return publicJob(job);
}

function getAsset(id) {
  const slug = safeAssetId(id);
  if (!slug) return null;
  const job = jobs.get(slug);
  if (job) return publicJob(job);
  const paths = cachedPaths(slug);
  if (visualsReady(paths)) {
    return {
      id: slug,
      status: "ready",
      stage: "cached",
      error: "",
      glb: paths.glb,
      blend: fs.existsSync(paths.blend) ? paths.blend : "",
      sprites: paths.sprites,
      preview: paths.preview,
    };
  }
  return null;
}

module.exports = { runtimeStatus, startAsset, getAsset, safeAssetId, MESHY_KEY_HINT };
