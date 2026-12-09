// Drive the same review, confirmation sheet and retry controls used by the app.
const find = selector => document.querySelector(selector);
function wait(test, description) {
  return new Promise((resolve, reject) => {
    const observer = new MutationObserver(check);
    const timer = setTimeout(() => {
      if (check()) return;
      observer.disconnect();
      reject(new Error(description + " · " + find("#uninstall-status").textContent));
    }, 190000);
    function check() {
      const value = test();
      if (value) {
        observer.disconnect();
        clearTimeout(timer);
        resolve(value);
      }
      return value;
    }
    observer.observe(document.body, {attributes: true, childList: true, subtree: true});
    check();
  });
}
find('[data-page="apps"]').click();
await wait(() => find("#apps").dataset.state === "ready", "application inventory");
const search = find("#app-search");
search.value = uninstallFixture.split("/").pop().replace(/\.app$/, "");
search.dispatchEvent(new Event("input"));
const row = await wait(() => [...document.querySelectorAll("[data-uninstall-path]")]
  .find(el => el.dataset.uninstallPath === uninstallFixture), "protected input method");
row.click();
await wait(() => find("#uninstall-review").dataset.state === "idle" && !find("#uninstall-review").hidden, "select app");
find("#uninstall-keep-data").click();
async function review() {
  find("#uninstall-scan").click();
  await wait(() => find("#uninstall-review").dataset.state === "ready", "structured review");
  const paths = [...document.querySelectorAll("#uninstall-output .result-line")].map(el => el.textContent);
  if (paths.filter(path => path === uninstallFixture).length !== 1 ||
      !paths.some(path => path.includes("/Library/Preferences/org.example.burrow."))) {
    throw new Error("Expected the bundle exactly once and its selected personal preference: " + JSON.stringify(paths));
  }
}
for (const scenario of ["cancel", "incorrect", "authorize"]) {
  await review();
  if (scenario === "authorize") {
    await window.webkit.messageHandlers.burrow.postMessage({operation: "captureUninstall"});
  }
  find("#uninstall-confirm").click();
  const expected = scenario === "authorize" ? "done" : "error";
  await wait(() => find("#uninstall-review").dataset.state === expected, scenario);
  const reason = scenario === "cancel" ? "已取消授权" : "授权未通过";
  if (expected === "error" && !find("#uninstall-status").textContent.includes(reason)) {
    throw new Error("Expected an authorization result: " + find("#uninstall-status").textContent);
  }
}
return JSON.stringify({ok: true, tests: ["cancel", "incorrect", "authorize"]});
