// This script runs inside the packaged AppKit window using its real CLI bridge.
const tests = [];
const find = selector => document.querySelector(selector);

function check(condition, message) {
  if (!condition) throw new Error(message);
}

function click(selector) {
  const el = find(selector);
  check(el && el.getClientRects().length && !el.disabled, "Control is not available: " + selector);
  el.click();
}

async function waitFor(selector, predicate, timeout = 30000) {
  const end = performance.now() + timeout;
  while (performance.now() < end) {
    const el = find(selector);
    if (el && predicate(el)) return el;
    if (el?.dataset.state === "error") {
      const notice = el.querySelector(".notice:not([hidden])");
      throw new Error(selector + " failed: " + (notice?.firstElementChild?.textContent ?? el.querySelector("pre")?.textContent ?? ""));
    }
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  const page = find("#main > .content > section.page:not([hidden])");
  const notice = page?.querySelector(".notice:not([hidden])");
  throw new Error("Timed out waiting for " + selector + " [" + (page?.id ?? "") + "/" +
    (page?.dataset.state ?? "") + "] " + (notice?.firstElementChild?.textContent ?? ""));
}

function ready(page, timeout) {
  return waitFor("#" + page, el => !el.hidden && el.dataset.state === "ready", timeout);
}

await ready("overview", 50000);
check(/^\d{1,3}$/.test(find("#health-score").textContent), "Expected a numeric health score from mo status");
check(find("#cpu-usage").textContent.includes("%"), "CPU usage is missing");
await waitFor("#download", el => el.textContent.includes("/s"));
tests.push("status and live network sampling");
await waitFor("#overview", el => Number(el.dataset.processCount) >= 31, 50000);
check(find("#process-rows").children.length === 10, "Expected ten initial process rows");
click("#show-processes");
check(find("#process-rows").children.length === 20, "Expected a second page of ten process rows");
click("#show-processes");
check(find("#process-rows").children.length === 30, "Expected a third page of ten process rows");
tests.push("process list pagination");

click('[data-page="storage"]');
click("#choose-first-folder");
await ready("storage");
check(find("#scan-path").textContent === fixture, "Analyze did not scan the chosen fixture");
check(find('#entry-rows tr[data-entry="Project α"]'), "CLI scan omitted the fixture directory");
check(find("#scan-total").textContent !== "—", "CLI scan returned no measured size");
click('#entry-rows tr[data-entry="Project α"] button');
await waitFor("#scan-path", el => el.textContent.endsWith("/Project α"));
check(find('#entry-rows tr[data-entry="sample.bin"]'), "CLI scan omitted the nested file");
click("#scan-back");
check(find("#scan-path").textContent === fixture, "Back did not restore the parent scan");
click("#view-largest");
check(find("#view-largest").getAttribute("aria-pressed") === "true", "Largest files view did not activate");
tests.push("disk scan, drill-down, back, and largest-file view");

click('[data-page="apps"]');
await ready("apps", 95000);
const firstApp = find("#app-rows strong");
check(firstApp?.textContent, "Mole returned no installed applications");
find("#app-search").value = "burrow-no-app-matches-this-query";
find("#app-search").dispatchEvent(new Event("input"));
check(find("#app-rows").children.length === 0 && !find("#apps-empty").hidden, "App search failed");
find("#app-search").value = firstApp.textContent;
find("#app-search").dispatchEvent(new Event("input"));
check(find("#app-rows").children.length > 0, "Expected a match for a listed app");
tests.push("installed applications and search");
find("#app-search").value = "Burrow Smoke Fixture";
find("#app-search").dispatchEvent(new Event("input"));
const removeFixture = Array.from(document.querySelectorAll("[data-uninstall-path]"))
  .find(button => button.dataset.uninstallPath === uninstallFixture);
check(removeFixture, "The uninstall fixture was missing from the inventory");
removeFixture.click();
await waitFor("#uninstall-review", el => !el.hidden && el.dataset.state === "idle");
click("#uninstall-scan");
await waitFor("#uninstall-review", el => el.dataset.state === "ready", 185000);
check(find("#uninstall-output").textContent.includes("Burrow Smoke Fixture"), "Uninstall preview omitted the selected app");
click("#uninstall-confirm");
await waitFor("#uninstall-review", el => el.dataset.state === "done", 185000);
await ready("apps", 95000);
check(!Array.from(document.querySelectorAll("[data-uninstall-path]")).some(button =>
  button.dataset.uninstallPath === uninstallFixture), "Uninstalled app still appears in the inventory");
tests.push("in-app uninstall to Trash");

click('[data-page="maintenance"]');
click('[data-preview="clean"]');
await ready("maintenance", 185000);
check(/Dry Run Mode|Potential space:/i.test(find("#preview-output").textContent), "Cleanup output did not identify the dry run");
check(!find('[data-run-maintenance="clean"]').hidden, "Reviewed cleanup is missing its in-app action");
click('[data-run-maintenance="clean"]');
await waitFor('[data-run-maintenance="clean"]', el => !el.disabled);
check(find("#maintenance").dataset.state === "ready", "Cancelling cleanup confirmation changed the preview state");
click('[data-preview="optimize"]');
await ready("maintenance", 185000);
check(find("#preview-output").textContent.length > 0, "Optimization dry run returned no output");
check(!find('[data-run-maintenance="optimize"]').hidden, "Reviewed optimization is missing its in-app action");
tests.push("cleanup and optimization dry runs");

click('[data-page="history"]');
await ready("history", 25000);
check(find("#history-rows").children.length > 0, "History did not show the actual dry-run sessions");
tests.push("operation history");

click('[data-page="overview"]');
await waitFor("#connection-dot", el => el.dataset.live === "true", 50000);
return JSON.stringify({ ok: true, tests }, null, 2);
