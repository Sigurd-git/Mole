"use strict";

const $ = id => document.getElementById(id);
const native = window.webkit?.messageHandlers?.burrow;
const pageNames = ["overview", "storage", "apps", "maintenance", "history"];
const formatNumber = new Intl.NumberFormat(locale, { maximumFractionDigits: 1 });
const state = {
  page: "overview",
  watching: false,
  snapshot: null,
  samples: [],
  processSort: "cpu",
  processAscending: false,
  processLimit: 10,
  scan: null,
  scanStack: [],
  scanJob: null,
  storageStartPath: null,
  trashBusy: false,
  folderPickerOpen: false,
  largest: false,
  entryLimit: 60,
  apps: null,
  loadingApps: false,
  history: null,
  loadingHistory: false,
  preview: null,
  planScope: "all",
  previewJob: null,
  maintenancePending: false,
  uninstall: null,
  uninstallBusy: false
};

document.documentElement.lang = locale;
for (const el of document.querySelectorAll("[data-text]")) el.textContent = t(el.dataset.text);
for (const el of document.querySelectorAll("[data-label]")) el.setAttribute("aria-label", t(el.dataset.label));
for (const el of document.querySelectorAll("[data-placeholder]")) el.placeholder = t(el.dataset.placeholder);
for (const el of document.querySelectorAll("[data-page]")) el.setAttribute("aria-label", t(el.dataset.page));

function element(tag, className, text) {
  const el = document.createElement(tag);
  if (className) el.className = className;
  if (text !== undefined) el.textContent = text;
  return el;
}

function button(label, handler) {
  const el = element("button", "row-link", label);
  el.type = "button";
  el.addEventListener("click", handler);
  return el;
}

function cellName(name, detail, icon) {
  const cell = element("td");
  const row = element("div", "cell-name");
  const mark = element("span", "cell-icon");
  mark.setAttribute("aria-hidden", "true");
  if (icon) mark.append(element("span", "icon icon-" + icon));
  else mark.textContent = Array.from(name)[0]?.toLocaleUpperCase(locale) ?? "·";
  const labels = element("div");
  const title = element("strong", "", name);
  title.title = name;
  labels.append(title);
  if (detail) {
    const secondary = element("small", "", detail);
    secondary.title = detail;
    labels.append(secondary);
  }
  row.append(mark, labels);
  cell.append(row);
  return cell;
}

function notice(page, message, tone = "info") {
  const panel = $(page + "-notice");
  panel.hidden = !message;
  panel.dataset.tone = tone;
  panel.firstElementChild.textContent = message ?? "";
  const cancel = panel.querySelector("button");
  if (cancel) cancel.hidden = tone !== "working";
}

function errorText(error) {
  return String(error?.message ?? error ?? t("requestFailed"));
}

async function request(operation, args = {}) {
  if (!native) throw new Error(t("desktopOnly"));
  return native.postMessage({ operation, ...args });
}

async function json(operation, args) {
  return JSON.parse(await request(operation, args));
}

function bytes(value) {
  if (!Number.isFinite(value) || value < 0) return "—";
  let unit = 0;
  const units = ["B", "KB", "MB", "GB", "TB", "PB"];
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return formatNumber.format(value) + " " + units[unit];
}

function percent(value) {
  return Number.isFinite(value) ? formatNumber.format(value) + "%" : "—";
}

function count(value, label) {
  return formatNumber.format(value) + t(label);
}

function uptime(seconds) {
  if (!Number.isFinite(seconds)) return "—";
  const mins = Math.floor(seconds / 60);
  const days = Math.floor(mins / 1440);
  const hours = Math.floor((mins % 1440) / 60);
  if (chinese) return days ? days + " 天 " + hours + " 小时" : hours + " 小时 " + mins % 60 + " 分钟";
  return days ? days + "d " + hours + "h" : hours + "h " + mins % 60 + "m";
}

function humanSize(value, scanStatus) {
  if (scanStatus === "unavailable" || scanStatus === "unknown" || !(value >= 0)) return t("unknown");
  return (scanStatus === "partial" ? "≥ " : "") + bytes(value);
}

function updateHeaderActions() {
  $("choose-folder").hidden = state.page !== "storage";
  $("choose-folder").disabled = state.trashBusy || state.folderPickerOpen;
  $("choose-first-folder").disabled = $("choose-folder").disabled;
  $("scan-root").disabled = !!state.scanJob || $("choose-folder").disabled;
  const maintenance = state.page === "maintenance";
  const plan = maintenance ? state.preview : null;
  $("scan-mac").hidden = !maintenance || plan?.kind === "optimize";
  $("maintenance-home").hidden = !plan;
  $("maintenance-home").disabled = !!state.previewJob || state.maintenancePending;
  $("refresh").hidden = maintenance;
  $("refresh").disabled = (state.page === "storage" && (!!state.scanJob || state.trashBusy || state.folderPickerOpen)) ||
    (state.page === "apps" && state.loadingApps) || (state.page === "history" && state.loadingHistory);
}

function navigate(page, focusTitle = true) {
  if (!pageNames.includes(page)) return;
  const changed = state.page !== page;
  state.page = page;
  for (const name of pageNames) $(name).hidden = name !== page;
  for (const tab of document.querySelectorAll("[data-page]")) {
    if (tab.dataset.page === page) tab.setAttribute("aria-current", "page");
    else tab.removeAttribute("aria-current");
  }
  $("page-title").textContent = t(page);
  $("page-description").textContent = t(page + "Description");
  if (page === "maintenance") renderPreview();
  else {
    $("plan-footer").hidden = $("optimize-footer").hidden = true;
    updatePageStatus();
  }
  if (changed) {
    $("workspace-scroll").scrollTop = 0;
    if (focusTitle) $("page-title").focus({ preventScroll: true });
  }
  updateHeaderActions();
  syncWatch();
  if (page === "storage" && state.storageStartPath === null) scan("/", "new");
  if (page === "apps" && state.apps === null && $("apps").dataset.state === "idle") loadApps();
  if (page === "history" && state.history === null && $("history").dataset.state === "idle") loadHistory();
}

function updatePageStatus() {
  const badge = $("page-status");
  const phase = $(state.page).dataset.state;
  let label, tone;
  if (phase === "loading" || (state.page === "maintenance" && state.maintenancePending)) label = "workingStatus";
  else if (phase === "error") { label = "unavailable"; tone = "warning"; }
  else if (phase === "result") { label = "maintenanceResult"; if (state.preview?.ok) tone = "positive"; }
  else if (phase === "ready") {
    label = {overview: "liveSample", apps: "inventoryReady", history: "historyReady", maintenance: "reviewReady"}[state.page];
    if (state.page === "storage") label = state.scan?.scan_status === "partial" ? "partial" : "scanComplete";
    if (label !== "partial") tone = "positive";
  }
  badge.hidden = !label;
  const text = label ? t(label) : "";
  if (badge.textContent !== text) badge.textContent = text;
  badge.dataset.tone = tone ?? "";
}

function setConnection(label, live = false) {
  $("connection-dot").dataset.live = String(live);
  $("connection-status").textContent = t(label);
}

async function syncWatch() {
  const shouldWatch = state.page === "overview" && !document.hidden;
  if (shouldWatch === state.watching) return;
  state.watching = shouldWatch;
  if (!shouldWatch) {
    setConnection("paused");
    try { await request("watchStop"); } catch {}
    return;
  }
  setConnection("connecting");
  notice("overview", state.snapshot ? "" : t("waitingForStatus"));
  try {
    await request("watchStart");
  } catch (error) {
    if (state.watching) statusError(errorText(error));
  }
}

function statusError(message) {
  setConnection("disconnected");
  $("overview").dataset.state = "error";
  updatePageStatus();
  notice("overview", message, "error");
}

function sparkline() {
  const canvas = $("network-chart");
  const width = canvas.clientWidth;
  const height = canvas.clientHeight;
  if (!width || !height) return;
  const scale = window.devicePixelRatio || 1;
  canvas.width = Math.round(width * scale);
  canvas.height = Math.round(height * scale);
  const ctx = canvas.getContext("2d");
  ctx.scale(scale, scale);
  const palette = getComputedStyle(canvas);
  ctx.strokeStyle = palette.getPropertyValue("--border").trim();
  ctx.lineWidth = 1;
  for (const level of [0.15, 0.5, 0.85]) {
    const y = Math.round(height * level) + 0.5;
    ctx.beginPath();
    ctx.moveTo(0, y);
    ctx.lineTo(width, y);
    ctx.stroke();
  }

  const points = state.samples;
  if (points.length === 0) return;
  const peak = Math.max(0.001, ...points.flatMap(point => [point.rx, point.tx]));
  const range = Math.max(1, points.length - 1);
  function line(key, color, glow) {
    const xy = points.map((point, index) => [
      points.length === 1 ? width - 3 : index / range * (width - 4) + 2,
      height * (0.85 - 0.71 * point[key] / peak)
    ]);
    if (xy.length === 1) {
      ctx.fillStyle = color;
      ctx.beginPath();
      ctx.arc(xy[0][0], xy[0][1], 2, 0, Math.PI * 2);
      ctx.fill();
      return;
    }

    ctx.beginPath();
    for (const [index, [x, y]] of xy.entries()) {
      if (index === 0) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    }
    ctx.strokeStyle = color;
    ctx.lineWidth = 2;
    ctx.lineJoin = "round";
    ctx.stroke();
    if (glow) {
      ctx.lineTo(xy[xy.length - 1][0], height);
      ctx.lineTo(xy[0][0], height);
      ctx.closePath();
      const fill = ctx.createLinearGradient(0, 0, 0, height);
      fill.addColorStop(0, color + "32");
      fill.addColorStop(1, color + "00");
      ctx.fillStyle = fill;
      ctx.fill();
    }
  }
  line("rx", palette.getPropertyValue("--green").trim(), true);
  line("tx", palette.getPropertyValue("--metric-blue").trim(), false);
}

function metric(id, value, detail) {
  $(id + "-usage").textContent = percent(value);
  $(id + "-meter").value = value ?? 0;
  $(id + "-detail").textContent = detail ?? "—";
}

function statusSnapshot(raw) {
  if (!state.watching) return;
  let snapshot;
  try { snapshot = JSON.parse(raw); } catch { return; }
  const cpu = snapshot?.cpu;
  const memory = snapshot?.memory;
  const disk = (snapshot?.disks ?? []).find(item => item.mount === "/" && item.total > 0);
  if (!(cpu?.logical_cpu || memory?.total || disk?.total || snapshot?.process_collected_at)) return;
  state.snapshot = snapshot;
  $("overview").dataset.state = "ready";
  setConnection("live", true);
  updatePageStatus();
  notice("overview");
  $("device-model").textContent = snapshot.hardware?.model || snapshot.hardware?.cpu_model || snapshot.host || "Mac";
  $("device-os").textContent = snapshot.hardware?.os_version || snapshot.platform || "macOS";
  const score = snapshot.health_score;
  $("health-score").textContent = Number.isFinite(score) ? score : "—";
  $("health-message").textContent = Number.isFinite(score)
    ? t(score >= 85 ? "healthy" : score >= 65 ? "attention" : "needsAttention") : t("unavailable");
  $("uptime").textContent = uptime(snapshot.uptime_seconds);
  metric("cpu", cpu?.logical_cpu > 0 ? cpu.usage : null, cpu?.logical_cpu > 0 ? count(cpu.logical_cpu, "cores") : null);
  metric("memory", memory?.total > 0 ? memory.used_percent : null, memory?.total > 0 ? bytes(memory.used) + t("of") + bytes(memory.total) : null);
  $("disk-free").textContent = disk ? bytes(Math.max(0, disk.total - disk.used)) : "—";
  $("disk-meter").value = disk?.used_percent ?? 0;
  $("disk-detail").textContent = disk ? t("used") + " " + bytes(disk.used) + t("of") + bytes(disk.total) : "—";

  const rx = snapshot.network_history?.rx_history;
  const tx = snapshot.network_history?.tx_history;
  const download = rx?.[rx.length - 1];
  const upload = tx?.[tx.length - 1];
  if (Number.isFinite(download) && Number.isFinite(upload)) {
    state.samples.push({ rx: download, tx: upload });
    if (state.samples.length > 24) state.samples.shift();
    $("download").textContent = bytes(download * 1048576) + "/s";
    $("upload").textContent = bytes(upload * 1048576) + "/s";
  }
  sparkline();
  renderProcesses();
}

function renderProcesses() {
  const list = [...(state.snapshot?.top_processes ?? [])];
  function value(process) {
    if (state.processSort === "cpu") return process.cpu ?? 0;
    const totalMemory = state.snapshot?.memory?.total;
    if (!(totalMemory > 0)) return process.memory ?? 0;
    return process.memory_bytes ?? (process.memory ?? 0) * totalMemory / 100;
  }
  const direction = state.processAscending ? 1 : -1;
  list.sort((a, b) => direction * (value(a) - value(b)));
  const rows = list.slice(0, state.processLimit).map(process => {
    const row = element("tr");
    row.append(cellName(process.name || String(process.pid), "", null),
      element("td", "number", percent(process.cpu)),
      element("td", "number", process.memory_bytes != null ? bytes(process.memory_bytes) : percent(process.memory)),
      element("td", "number", String(process.pid)));
    return row;
  });
  $("process-rows").replaceChildren(...rows);
  $("process-empty").hidden = rows.length !== 0;
  $("process-empty").textContent = t(state.snapshot ? "noProcesses" : "waitingForStatus");
  $("process-note").textContent = t(state.snapshot?.process_stale ? "staleProcesses" : "processDescription");
  $("process-footer").hidden = list.length <= state.processLimit;
  $("overview").dataset.processCount = String(list.length);
  for (const sort of ["cpu", "memory"]) {
    const header = $("sort-process-" + sort);
    if (sort === state.processSort) header.setAttribute("aria-sort", state.processAscending ? "ascending" : "descending");
    else header.removeAttribute("aria-sort");
  }
}

async function pickFolder() {
  if (state.folderPickerOpen || state.trashBusy) return;
  state.folderPickerOpen = true;
  updateHeaderActions();
  try {
    const path = await request("chooseFolder");
    if (path) {
      const activeScan = state.scanJob;
      if (activeScan) {
        await stopScan();
        await activeScan.done;
      }
      await scan(path, "new");
    }
  } catch (error) {
    notice("storage", errorText(error), "error");
  } finally {
    state.folderPickerOpen = false;
    updateHeaderActions();
  }
}

async function scan(path, mode) {
  if (state.scanJob || state.trashBusy) return;
  let finish;
  const done = new Promise(resolve => { finish = resolve; });
  const job = { cancelled: false, done };
  if (mode === "new") {
    state.storageStartPath = path;
    state.scan = null;
    state.scanStack = [];
  }
  state.scanJob = job;
  $("storage").dataset.state = "loading";
  notice("storage", t("scanWorking") + " · " + path, "working");
  updateHeaderActions();
  renderStorage();
  try {
    const data = await json("scan", { path });
    if (job.cancelled) return;
    if (!Array.isArray(data.entries) || typeof data.path !== "string") throw new Error(t("scanFailed"));
    if (mode === "deeper" && state.scan) state.scanStack.push(state.scan);
    if (mode === "back") state.scanStack.pop();
    state.scan = data;
    resetStorageList();
    $("storage").dataset.state = "ready";
    notice("storage");
  } catch (error) {
    if (!job.cancelled) {
      $("storage").dataset.state = "error";
      notice("storage", t("scanFailed") + " · " + errorText(error), "error");
    }
  } finally {
    state.scanJob = null;
    if (job.cancelled) {
      $("storage").dataset.state = state.scan ? "ready" : "idle";
      notice("storage", t("scanCancelled"));
    }
    finish();
    renderStorage();
    updateHeaderActions();
  }
}

async function stopScan() {
  if (!state.scanJob || state.scanJob.cancelled) return;
  state.scanJob.cancelled = true;
  $("stop-scan").disabled = true;
  try { await request("cancel", { job: "scan" }); }
  finally { $("stop-scan").disabled = false; }
}

function resetStorageList() {
  state.largest = false;
  state.entryLimit = 60;
}

function scanBack() {
  if (state.scanJob || state.trashBusy || !state.scanStack.length) return;
  scan(state.scanStack[state.scanStack.length - 1].path, "back");
}

function showScanDistribution(entries) {
  const known = entries.filter(entry => entry.size > 0);
  const segments = known.slice(0, 5).map(entry => ({ name: entry.name, size: entry.size }));
  const rest = known.slice(5).reduce((sum, entry) => sum + entry.size, 0);
  if (rest > 0) segments.push({ name: t("other"), size: rest });
  const sum = segments.reduce((total, entry) => total + entry.size, 0);
  const bars = [];
  const legend = [];
  for (const [index, item] of segments.entries()) {
    const bar = element("span", "segment-" + index);
    bar.style.flexGrow = String(item.size / sum);
    bars.push(bar);
    const label = element("span", "segment-" + index);
    label.title = item.name + " · " + bytes(item.size);
    label.append(element("b", "", item.name));
    legend.push(label);
  }
  $("scan-strip").replaceChildren(...bars);
  $("scan-legend").replaceChildren(...legend);
}

function renderStorage() {
  updatePageStatus();
  $("storage-empty").hidden = !!state.scan || !!state.scanJob;
  $("storage-results").hidden = !state.scan;
  if (!state.scan) return;
  const data = state.scan;
  const entries = [...data.entries].sort((a, b) => b.size - a.size);
  const source = state.largest ? (data.large_files ?? []) : entries;
  $("scan-back").disabled = !state.scanStack.length || !!state.scanJob || state.trashBusy;
  $("scan-root").hidden = data.path === "/";
  $("scan-path").textContent = data.path;
  $("scan-path").title = data.path;
  $("scan-total").textContent = humanSize(data.total_size, data.scan_status);
  $("scan-summary").textContent = [
    data.total_files > 0 ? count(data.total_files, "files") : count(entries.length, "entries"),
    data.scan_status === "partial" ? t("partial") : null
  ].filter(Boolean).join(" · ");
  showScanDistribution(entries);
  $("view-entries").setAttribute("aria-pressed", String(!state.largest));
  $("view-largest").setAttribute("aria-pressed", String(state.largest));
  $("entry-count").textContent = count(source.length, "entries");
  $("entry-footer").hidden = source.length <= state.entryLimit;
  $("entry-empty").hidden = source.length > 0;
  $("entry-empty").textContent = t(state.largest ? "noLargeFiles" : "emptyFolder");
  const rows = source.slice(0, state.entryLimit).map(item => {
    const row = element("tr");
    row.dataset.entry = item.name;
    const action = element("td", "row-action");
    const control = button(t(item.is_dir ? "open" : "reveal"), () => item.is_dir ? scan(item.path, "deeper") : reveal(item.path, "storage"));
    control.disabled = !!state.scanJob || state.trashBusy;
    control.setAttribute("aria-label", control.textContent + " " + item.name);
    const trash = button(t("moveToTrash"), () => trashItem(item));
    trash.setAttribute("aria-label", t("moveToTrash") + " " + item.name);
    trash.disabled = control.disabled || item.scan_status === "unavailable";
    trash.classList.add("trash-link");
    action.append(control, trash);
    row.append(cellName(item.name, state.largest ? item.path : "", item.is_dir ? "folder" : "file"),
      element("td", "number", humanSize(item.size, item.scan_status)), action);
    return row;
  });
  $("entry-rows").replaceChildren(...rows);
}

function invalidateHistory() {
  state.history = null;
  $("history").dataset.state = "idle";
}

async function trashItem(item) {
  if (state.trashBusy || state.scanJob) return;
  state.trashBusy = true;
  renderStorage();
  updateHeaderActions();
  try {
    const warning = await request("trash", { path: item.path });
    if (warning === false) return;
    invalidateHistory();
    state.trashBusy = false;
    await scan(state.scan.path, "reload");
    if ($("storage").dataset.state !== "error") notice("storage", t("trashed") + " · " + item.name + (warning ? " · " + warning : ""));
  } catch (error) {
    notice("storage", errorText(error), "error");
  } finally {
    state.trashBusy = false;
    renderStorage();
    updateHeaderActions();
  }
}

async function reveal(path, page) {
  try { await request("reveal", { path }); }
  catch (error) { notice(page, errorText(error), "error"); }
}

async function loadApps() {
  if (state.loadingApps) return;
  state.loadingApps = true;
  $("apps").dataset.state = "loading";
  updatePageStatus();
  notice("apps", t("appsWorking"), "working");
  updateHeaderActions();
  try {
    const list = await json("apps");
    if (!Array.isArray(list)) throw new Error(t("requestFailed"));
    state.apps = list;
    $("apps").dataset.state = "ready";
    notice("apps");
  } catch (error) {
    $("apps").dataset.state = "error";
    notice("apps", errorText(error), "error");
  } finally {
    state.loadingApps = false;
    updateHeaderActions();
    renderApps();
  }
}

function sizeOrder(value) {
  const parsed = /^([\d.]+)\s*([kmgtp]?i?b)\b/i.exec(value ?? "");
  if (!parsed) return -1;
  const power = ["", "k", "m", "g", "t", "p"].indexOf(parsed[2].toLowerCase().replace(/i?b$/, ""));
  return power < 0 ? -1 : Number(parsed[1]) * (1024 ** power);
}

function renderApps() {
  updatePageStatus();
  const list = state.apps ?? [];
  const query = $("app-search").value.trim().toLocaleLowerCase(locale);
  const sort = $("app-sort").value;
  const matches = list.filter(app => [app.name, app.bundle_id, app.source, app.path].some(value =>
    String(value ?? "").toLocaleLowerCase(locale).includes(query)
  ));
  matches.sort((a, b) => {
    if (sort === "size") return sizeOrder(b.size) - sizeOrder(a.size) || a.name.localeCompare(b.name, locale);
    if (sort === "source") return a.source.localeCompare(b.source, locale) || a.name.localeCompare(b.name, locale);
    return a.name.localeCompare(b.name, locale);
  });
  $("app-count").textContent = state.apps ? count(matches.length, "appsCount") : "";
  $("apps-empty").hidden = !state.apps || matches.length > 0;
  $("apps-empty").textContent = t(query ? "noMatches" : "noApps");
  $("app-rows").replaceChildren(...matches.map(app => {
    const row = element("tr");
    const action = element("td", "row-action");
    const control = button(t("reveal"), () => reveal(app.path, "apps"));
    control.setAttribute("aria-label", control.textContent + " " + app.name);
    action.append(control);
    if (app.bundle_id && app.bundle_id !== "io.github.sigurd-git.burrow") {
      const remove = button(t("reviewApp"), () => selectUninstall(app));
      remove.setAttribute("aria-controls", "uninstall-review");
      remove.setAttribute("aria-expanded", String(state.uninstall?.path === app.path));
      row.toggleAttribute("data-reviewing", state.uninstall?.path === app.path);
      remove.setAttribute("aria-label", remove.textContent + " " + app.name);
      remove.dataset.uninstallPath = app.path;
      action.append(remove);
    }
    row.append(cellName(app.name, app.bundle_id || app.path, null),
      element("td", "", app.source === "App" ? t("nativeApp") : app.source),
      element("td", "number", app.size || t("unknown")), action);
    return row;
  }));
}

function plainTranscript(text) {
  return text.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "").replace(/\r\n/g, "\n")
    .replace(/\r/g, "\n").replace(/[\x00-\x08\x0b-\x1f\x7f]/g, "").trim();
}

function renderPreview() {
  const plan = state.preview;
  const busy = !!state.previewJob || state.maintenancePending;
  for (const el of document.querySelectorAll("[data-preview], #system-clean")) el.disabled = busy;
  for (const el of document.querySelectorAll("[data-run-maintenance]")) {
    el.hidden = plan?.kind !== el.dataset.runMaintenance || !!plan?.executed;
    el.disabled = busy;
  }
  $("preview-results").hidden = !plan;
  $("copy-preview").hidden = plan?.kind !== "optimize" || !!plan?.executed;
  const active = state.page === "maintenance";
  const review = !!plan && !plan.executed;
  $("maintenance-options").hidden = !!plan;
  $("plan-bar").hidden = !review || plan.kind !== "clean";
  $("plan-footer").hidden = !active || $("plan-bar").hidden;
  $("optimize-footer").hidden = !active || !review || plan.kind !== "optimize";
  if (active) {
    $("page-title").textContent = t(plan ? (plan.kind === "clean" ? "cleanPreview" : "optimize") : "maintenance");
    $("page-description").textContent = t(plan ? (plan.kind === "clean" ? "cleanReviewDescription" : "optimizeReviewDescription") : "maintenanceDescription");
  }
  updateHeaderActions();
  updatePageStatus();
  $("plan-search").disabled = busy;
  for (const control of $("plan-filters").children) control.disabled = busy;
  if (!plan) return;
  $("preview-title").textContent = t(plan.executed ? "maintenanceResult" : plan.kind + "Preview");
  $("preview-summary").textContent = t(plan.executed ? (plan.ok ? "maintenanceDone" : "partialCompletion")
    : plan.kind === "clean" ? "chooseItems" : "previewCompleted");
  if (plan.kind === "clean") {
    if (plan.executed) {
      const n = plan.outcomes.filter(row => row.status === "removed").length;
      const moved = plan.outcomes.filter(row => row.status === "trashed").length;
      $("preview-summary").textContent = [
        count(n, "removedCount"), moved ? count(moved, "trashedCount") : "",
        count(plan.outcomes.length - n - moved, "retainedCount")
      ].filter(Boolean).join(" · ");
      $("preview-output").replaceChildren(resultPaths(plan.outcomes));
    } else cleanGroups(plan);
  } else {
    $("preview-output").replaceChildren(optimizeItems(plan.output, plan.executed));
    if (!$("preview-output").childElementCount) $("preview-output").append(element("p", "table-empty", t("noTaskResults")));
  }
}

async function preview(kind) {
  if (state.previewJob || state.maintenancePending) return;
  const job = { cancelled: false };
  state.previewJob = job;
  state.preview = null;
  $("maintenance").dataset.state = "loading";
  renderPreview();
  notice("maintenance", t("previewWorking"), "working");
  try {
    const response = await request("preview", { kind, system: $("system-clean").checked });
    if (!job.cancelled) {
      $("plan-search").value = "";
      setPlanScope("all");
      $("preview-output").replaceChildren();
      state.preview = kind === "clean" ? { kind, token: response.token, items: response.items.map((item, id) => ({...item, id})), selected: new Set() }
        : { kind, output: plainTranscript(response) };
      $("maintenance").dataset.state = "ready";
      notice("maintenance");
    }
  } catch (error) {
    if (!job.cancelled) {
      $("maintenance").dataset.state = "error";
      notice("maintenance", t("previewFailed") + " · " + errorText(error), "error");
    }
  } finally {
    state.previewJob = null;
    if (job.cancelled) {
      $("maintenance").dataset.state = "idle";
      notice("maintenance", t("previewCancelled"));
    }
    renderPreview();
    if (!job.cancelled && state.page === "maintenance" && state.preview) $("page-title").focus();
  }
}

async function stopPreview() {
  if (!state.previewJob || state.previewJob.cancelled) return;
  state.previewJob.cancelled = true;
  $("stop-preview").disabled = true;
  try { await request("cancel", { job: "preview" }); }
  finally { $("stop-preview").disabled = false; }
}

async function runMaintenance(kind) {
  if (state.maintenancePending || state.preview?.kind !== kind) return;
  state.maintenancePending = true;
  renderPreview();
  notice("maintenance", t("maintenanceRunning"), "working");
  $("stop-preview").hidden = true;
  try {
    const result = await request("runMaintenance", { kind, token: state.preview.token, selected: [...(state.preview.selected ?? [])] });
    if (result === false) {
      notice("maintenance");
      return;
    }
    if (result.denied) {
      notice("maintenance", t("authRetry"), "error");
      return;
    }
    const ok = kind === "clean" ? !result.message && result.outcomes.every(row => ["removed", "trashed"].includes(row.status)) : result.ok;
    state.preview = { kind, output: plainTranscript(result.output || ""), outcomes: result.outcomes, executed: true, ok };
    invalidateHistory();
    $("maintenance").dataset.state = "result";
    notice("maintenance", ok ? "" : t("partialCompletion") + " " + (result.message || ""), ok ? "info" : "error");
  } catch (error) {
    state.preview = null;
    notice("maintenance", t("maintenanceFailed") + " · " + errorText(error), "error");
  } finally {
    state.maintenancePending = false;
    renderPreview();
  }
}

function renderUninstall() {
  const app = state.uninstall;
  $("uninstall-review").hidden = !app;
  if (!app) return;
  $("uninstall-review").dataset.state = app.phase;
  $("uninstall-title").textContent = t("reviewApp") + " · " + app.name;
  $("uninstall-path").textContent = app.path;
  for (const control of $("app-rows").querySelectorAll("[data-uninstall-path]")) {
    const reviewing = control.dataset.uninstallPath === app.path;
    control.setAttribute("aria-expanded", String(reviewing));
    control.closest("tr").toggleAttribute("data-reviewing", reviewing);
  }
  $("uninstall-keep-data").disabled = state.uninstallBusy || app.phase === "done";
  $("uninstall-scan").disabled = state.uninstallBusy || app.phase === "ready";
  $("uninstall-scan").hidden = app.phase === "done";
  $("uninstall-confirm").hidden = app.phase !== "ready";
  $("uninstall-confirm").disabled = state.uninstallBusy;
  $("uninstall-close").disabled = state.uninstallBusy;
  $("uninstall-close").textContent = t(app.phase === "done" ? "close" : "cancel");
  $("uninstall-status").textContent = app.message;
  const details = $("uninstall-output");
  details.replaceChildren();
  const showPlan = app.phase === "ready" || app.phase === "confirming";
  details.hidden = !showPlan && !(app.phase === "done" && app.remaining?.length);
  if (app.phase === "done" && app.remaining?.length) {
    details.append(element("strong", "group-label", t("remainingFiles")));
    for (const path of app.remaining) {
      const row = element("div", "result-line");
      row.append(element("span", "", path), button(t("reveal"), () => reveal(path, "apps")));
      details.append(row);
    }
  }
  if (showPlan) {
    for (const [key, paths] of Object.entries(app.groups || {})) {
      const section = element("details", "plan-group");
      section.open = key === "application";
      const title = element("summary");
      title.append(element("strong", "group-label", t("uninstall_" + key)), element("span", "chip", String(paths.length)));
      section.append(title, ...paths.map(path => element("div", "result-line", path)));
      details.append(section);
    }
  }
}

async function closeUninstall(restoreFocus = true) {
  const path = state.uninstall?.path;
  if (state.uninstallBusy) return;
  if (state.uninstall?.phase === "ready") {
    await request("uninstallCancel");
  }
  state.uninstall = null;
  renderUninstall();
  if (!path) return;
  for (const control of $("app-rows").querySelectorAll("[data-uninstall-path]")) control.setAttribute("aria-expanded", "false");
  $("app-rows").querySelector("[data-reviewing]")?.removeAttribute("data-reviewing");
  if (restoreFocus) {
    const trigger = [...$("app-rows").querySelectorAll("[data-uninstall-path]")].find(control => control.dataset.uninstallPath === path);
    (trigger ?? $("app-search")).focus();
  }
}

async function selectUninstall(app) {
  if (state.uninstallBusy) return;
  try { await closeUninstall(false); }
  catch (error) { notice("apps", errorText(error), "error"); return; }
  state.uninstall = { ...app, phase: "idle", message: t("uninstallLimited") };
  $("uninstall-keep-data").checked = true;
  renderUninstall();
  $("uninstall-title").focus();
}

async function reviewUninstall() {
  const app = state.uninstall;
  if (!app || state.uninstallBusy || app.phase === "ready") return;
  state.uninstallBusy = true;
  app.phase = "loading";
  app.message = t("uninstallWorking");
  renderUninstall();
  try {
    const plan = await request("uninstallPreview", {
      path: app.path, bundleID: app.bundle_id, keepData: $("uninstall-keep-data").checked
    });
    app.phase = "ready";
    app.groups = plan.groups;
    app.message = [t("uninstallReady"), plan.brewManaged ? t("brewManaged") : "", plan.requiresAdmin ? t("adminAfterReview") : ""].filter(Boolean).join(" ");
  } catch (error) {
    app.phase = "error";
    app.message = errorText(error) || t("uninstallError");
  } finally {
    state.uninstallBusy = false;
    renderUninstall();
    if (state.page === "apps") $(app.phase === "ready" ? "uninstall-confirm" : "uninstall-scan").focus();
  }
}

async function resetUninstallReview() {
  const app = state.uninstall;
  if (app?.phase !== "ready" || state.uninstallBusy) return;
  state.uninstallBusy = true;
  try {
    await request("uninstallCancel");
    app.phase = "idle";
    app.groups = null;
    app.message = t("uninstallLimited");
  } catch (error) { app.message = errorText(error); }
  finally { state.uninstallBusy = false; renderUninstall(); }
}

async function confirmUninstall() {
  const app = state.uninstall;
  if (app?.phase !== "ready" || state.uninstallBusy) return;
  state.uninstallBusy = true;
  const reviewedMessage = app.message;
  app.phase = "confirming";
  app.message = t("uninstallInProgress");
  renderUninstall();
  try {
    const result = await request("uninstallConfirm");
    if (result === false) {
      app.phase = "ready";
      app.message = reviewedMessage;
      return;
    }
    invalidateHistory();
    app.phase = "done";
    app.remaining = result.remaining || [];
    app.message = t("uninstallDone");
    state.apps = (state.apps || []).filter(item => item.path !== app.path);
    renderApps();
    void loadApps();
  } catch (error) {
    app.phase = "error";
    app.message = errorText(error) || t("uninstallError");
  } finally {
    state.uninstallBusy = false;
    renderUninstall();
  }
}

async function copyPreview() {
  if (!state.preview) return;
  try {
    await request("copyPreview");
    $("copy-preview").textContent = t("copied");
  } catch (error) { notice("maintenance", errorText(error), "error"); }
}

function readableDate(value) {
  if (!value) return "—";
  const date = new Date(value.replace(" ", "T"));
  return Number.isFinite(date.valueOf()) ? new Intl.DateTimeFormat(locale, {
    dateStyle: "medium", timeStyle: "short"
  }).format(date) : value;
}

function renderHistory() {
  updatePageStatus();
  const sessions = state.history ?? [];
  $("history-count").textContent = state.history ? count(sessions.length, "runs") : "";
  $("history-empty").hidden = !state.history || sessions.length > 0;
  $("history-empty").textContent = t("noHistory");
  $("history-rows").replaceChildren(...sessions.map(session => {
    const disclosure = element("details", "activity-row");
    const summary = element("summary");
    const labels = element("span", "group-label");
    const dryRun = session.command.endsWith("-dry-run");
    const command = session.command.replace(/-dry-run$/, "");
    labels.append(element("strong", "", ({clean: t("clean"), optimize: t("optimize"), uninstall: t("uninstall").replace(/…$/, "")})[command] ?? command),
      element("small", "", readableDate(session.started_at)));
    summary.append(labels);
    if (dryRun) summary.append(outcomeChip("preview"));
    if (session.actions?.failed > 0 || session.failed_tasks > 0) summary.append(outcomeChip("failed"));
    else if (!dryRun && session.actions?.skipped > 0) summary.append(outcomeChip("skipped"));
    summary.append(element("span", "activity-view", t("viewRun")));
    const details = element("dl", "activity-details");
    const fields = [
      ["command", session.command], ["endedAt", readableDate(session.ended_at)],
      ["operations", session.operation_count], ["failedTasks", session.failed_tasks],
      ["removed", session.actions?.removed], ["trashed", session.actions?.trashed],
      ["skipped", session.actions?.skipped], ["failed", session.actions?.failed],
      ["applied", session.actions?.rebuilt]
    ];
    for (const [label, value] of fields) {
      if (value == null) continue;
      const pair = element("div");
      pair.append(element("dt", "", t(label)), element("dd", "", String(value)));
      details.append(pair);
    }
    disclosure.append(summary, details);
    return disclosure;
  }));
}

async function loadHistory() {
  if (state.loadingHistory) return;
  state.loadingHistory = true;
  $("history").dataset.state = "loading";
  updatePageStatus();
  notice("history", t("historyWorking"), "working");
  updateHeaderActions();
  try {
    const data = await json("history");
    if (!Array.isArray(data.sessions)) throw new Error(t("requestFailed"));
    state.history = data.sessions;
    $("history").dataset.state = "ready";
    notice("history");
  } catch (error) {
    $("history").dataset.state = "error";
    notice("history", errorText(error), "error");
  } finally {
    state.loadingHistory = false;
    updateHeaderActions();
    renderHistory();
  }
}

async function refresh() {
  if (state.page === "overview") {
    state.watching = true;
    try { await request("watchRefresh"); }
    catch (error) { statusError(errorText(error)); }
  } else if (state.page === "storage") {
    const path = state.scan?.path ?? state.storageStartPath;
    if (path) scan(path, "reload");
  } else if (state.page === "apps") loadApps();
  else if (state.page === "history") loadHistory();
}

for (const el of document.querySelectorAll("[data-page]")) el.addEventListener("click", () => navigate(el.dataset.page));
for (const el of document.querySelectorAll("[data-preview]")) el.addEventListener("click", () => preview(el.dataset.preview));
for (const el of document.querySelectorAll("[data-run-maintenance]")) el.addEventListener("click", () => runMaintenance(el.dataset.runMaintenance));
$("go-maintenance").addEventListener("click", () => navigate("maintenance"));
$("maintenance-home").addEventListener("click", () => {
  if (state.previewJob || state.maintenancePending) return;
  state.preview = null;
  $("maintenance").dataset.state = "idle";
  notice("maintenance");
  renderPreview();
  $("workspace-scroll").scrollTop = 0;
  $("page-title").focus();
});
$("uninstall-close").addEventListener("click", () => closeUninstall().catch(error => notice("apps", errorText(error), "error")));
$("uninstall-scan").addEventListener("click", reviewUninstall);
$("uninstall-keep-data").addEventListener("change", resetUninstallReview);
$("uninstall-confirm").addEventListener("click", confirmUninstall);
for (const el of document.querySelectorAll("[data-process-sort]")) el.addEventListener("click", () => {
  const sort = el.dataset.processSort;
  state.processAscending = state.processSort === sort ? !state.processAscending : false;
  state.processSort = sort;
  renderProcesses();
});
$("show-processes").addEventListener("click", () => {
  state.processLimit += 10;
  renderProcesses();
});
$("choose-folder").addEventListener("click", pickFolder);
$("choose-first-folder").addEventListener("click", pickFolder);
$("scan-root").addEventListener("click", () => { if (!state.folderPickerOpen) scan("/", "new"); });
$("scan-back").addEventListener("click", scanBack);
$("stop-scan").addEventListener("click", stopScan);
$("reveal-folder").addEventListener("click", () => reveal(state.scan.path, "storage"));
$("view-entries").addEventListener("click", () => { resetStorageList(); renderStorage(); });
$("view-largest").addEventListener("click", () => { state.largest = true; state.entryLimit = 60; renderStorage(); });
$("show-entries").addEventListener("click", () => { state.entryLimit += 60; renderStorage(); });
$("refresh").addEventListener("click", refresh);
$("app-search").addEventListener("input", renderApps);
$("app-sort").addEventListener("change", renderApps);
for (const control of document.querySelectorAll("[data-plan-scope]")) control.addEventListener("click", () => {
  setPlanScope(control.dataset.planScope);
  cleanGroups(state.preview);
});
$("plan-search").addEventListener("input", () => cleanGroups(state.preview));
$("select-visible").addEventListener("click", () => {
  for (const item of cleanMatches(state.preview)) if (batchEligible(item)) state.preview.selected.add(item.id);
  cleanGroups(state.preview);
});
$("clear-selected").addEventListener("click", () => { state.preview.selected.clear(); cleanGroups(state.preview); });
$("stop-preview").addEventListener("click", stopPreview);
$("copy-preview").addEventListener("click", copyPreview);
document.addEventListener("visibilitychange", syncWatch);
document.addEventListener("keydown", event => {
  if (event.key === "Escape" && $("uninstall-review").contains(document.activeElement) && !state.uninstallBusy) {
    event.preventDefault();
    closeUninstall().catch(error => notice("apps", errorText(error), "error"));
  }
  if (event.metaKey && event.key.toLowerCase() === "r") {
    event.preventDefault();
    if (!$("refresh").disabled && !$("refresh").hidden) refresh();
  }
});
window.addEventListener("burrow:cleanup-stage", event => {
  if (state.previewJob || state.maintenancePending) {
    notice("maintenance", t(state.maintenancePending ? "maintenanceRunning" : "previewWorking") + " · " + groupLabel(event.detail), "working");
    $("stop-preview").hidden = state.maintenancePending;
  }
});
window.addEventListener("burrow:status", event => statusSnapshot(event.detail));
window.addEventListener("burrow:status-error", event => {
  if (state.watching) statusError(event.detail);
});
new ResizeObserver(sparkline).observe($("network-chart"));

renderProcesses();
navigate("overview", false);
