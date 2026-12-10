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
  while (true) {
    const el = find(selector);
    if (el && predicate(el)) return el;
    if (el?.dataset.state === "error") {
      const notice = el.querySelector(".notice:not([hidden])");
      throw new Error(selector + " failed: " + (notice?.firstElementChild?.textContent ?? el.querySelector("pre")?.textContent ?? ""));
    }
    if (performance.now() >= end) break;
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  const page = find("#workspace-scroll > section.page:not([hidden])");
  const notice = page?.querySelector(".notice:not([hidden])");
  throw new Error("Timed out waiting for " + selector + " [" + (page?.id ?? "") + "/" +
    (page?.dataset.state ?? "") + "] " + (notice?.firstElementChild?.textContent ?? ""));
}

function ready(page, timeout) {
  return waitFor("#" + page, el => !el.hidden && el.dataset.state === "ready", timeout);
}

// Native test windows can be occluded by other apps or by the CI desktop.
// Exercise the foreground sampling path without stealing focus in those environments.
Object.defineProperty(document, "hidden", { configurable: true, get: () => false });
document.dispatchEvent(new Event("visibilitychange"));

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
await ready("storage");
check(find("#scan-path").textContent === "/", "Storage did not open the filesystem root by default");
check(find("#scan-back").disabled, "The filesystem root should have no previous folder");
click("#choose-folder");
await waitFor("#scan-path", el => el.textContent === fixture);
await ready("storage");
check(find('#entry-rows tr[data-entry="Project α"]'), "CLI scan omitted the fixture directory");
check(find("#scan-total").textContent !== "—", "CLI scan returned no measured size");
check(!find("#scan-root").hidden, "No direct route back to the filesystem root");
click('#entry-rows tr[data-entry="Project α"] button');
await waitFor("#scan-path", el => el.textContent.endsWith("/Project α"));
check(find('#entry-rows tr[data-entry="sample.bin"]'), "CLI scan omitted the nested file");
click("#scan-back");
await waitFor("#scan-path", el => el.textContent === fixture);
await ready("storage");
click("#view-largest");
check(find("#view-largest").getAttribute("aria-pressed") === "true", "Largest files view did not activate");
click("#view-entries");
click('#entry-rows tr[data-entry="Project α"] .trash-link');
await waitFor("#entry-rows", el => !el.querySelector('[data-entry="Project α"]'));
check(find('#entry-rows tr[data-entry="note.txt"]'), "Trashing a folder removed its sibling");
tests.push("default root, folder picker jump, navigation and confirmed Trash move");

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
check(find('[data-run-maintenance="clean"]').disabled, "Cleanup should require an explicit selection");
const filter = find("#plan-search");
filter.value = "Burrow-Selection-";
filter.dispatchEvent(new Event("input"));
const choices = Array.from(document.querySelectorAll(".plan-item"));
const selectedFixture = choices.find(label => label.querySelector(".item-label small")?.textContent === selectedFixturePath);
const retainedFixture = choices.find(label => label.querySelector(".item-label small")?.textContent === keptFixturePath);
check(selectedFixture && retainedFixture, "Missing cleanup fixtures: " + find("#preview-output").textContent.slice(0, 800));
selectedFixture.querySelector("input").click();
check(!retainedFixture.querySelector("input").checked, "Selecting one candidate also selected its sibling");
click('[data-plan-scope="review"]');
check(find('[data-plan-scope="review"]').getAttribute("aria-pressed") === "true", "Review filter did not switch");
check(!Array.from(document.querySelectorAll(".plan-item input")).some(input => !input.disabled), "Review-only files became selectable");
click('[data-plan-scope="all"]');
check(!find('[data-run-maintenance="clean"]').disabled, "Changing filter dropped the previous selection");
filter.value = "burrowsmokeleftover";
filter.dispatchEvent(new Event("input"));
const leftovers = Array.from(document.querySelectorAll(".plan-item"));
const leftoverRows = path => leftovers.filter(row => row.querySelector(".item-label small")?.textContent === path);
check(leftoverRows(leftoverFixturePath).length === 1 && leftoverRows(keptLeftoverFixturePath).length === 1,
  "Missing or duplicate leftover fixtures: " + find("#preview-output").textContent.slice(0, 800));
check(find("#select-visible").disabled && leftovers.every(row => row.dataset.scope === "leftover" && !row.querySelector("input").checked),
  "Leftovers must start unchecked and excluded from regular batch selection");
click('[data-plan-scope="leftover"]');
const leftoverRowsInScope = Array.from(document.querySelectorAll(".plan-item"));
check(leftoverRowsInScope.length === 2, "The leftover scope must show both test resources");
leftoverRowsInScope.find(row => row.querySelector(".item-label small")?.textContent === leftoverFixturePath).querySelector("input").click();
check(leftoverRowsInScope.filter(row => row.querySelector("input").checked).length === 1, "Leftovers must be individually selectable");
filter.value = "";
filter.dispatchEvent(new Event("input"));
await window.webkit.messageHandlers.burrow.postMessage({operation: "captureCleanup"});
click('[data-run-maintenance="clean"]');
await waitFor("#maintenance", el => el.dataset.state === "result", 300000);
check(find("#preview-output").textContent.includes(selectedFixturePath), "Missing selected cleanup result");
check(Array.from(find("#preview-output").querySelectorAll(".result-line")).some(row =>
  row.querySelector(".item-label")?.textContent === leftoverFixturePath && row.querySelector(".chip")?.textContent === t("trashed")),
"Missing Trash outcome for the selected leftover");
click("#maintenance-home");
click('[data-preview="optimize"]');
await ready("maintenance", 185000);
check(find("#preview-output").textContent.length > 0, "Optimization dry run returned no output");
check(!find('[data-run-maintenance="optimize"]').hidden, "Reviewed optimization is missing its in-app action");
tests.push("selective permanent cleanup, optional leftovers moved to Trash, and optimization task review");

click('[data-page="history"]');
await ready("history", 25000);
check(find("#history-rows").children.length > 0, "History did not show the actual dry-run sessions");
tests.push("operation history");

click('[data-page="overview"]');
await waitFor("#connection-dot", el => el.dataset.live === "true", 50000);
return JSON.stringify({ ok: true, tests }, null, 2);
