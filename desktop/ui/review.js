"use strict";

const zhGroups = {
  "User essentials": "用户缓存与日志", "App caches": "应用缓存", "Browsers": "浏览器",
  "Cloud & Office": "云盘与办公软件", "Developer tools": "开发工具", "Apps & utilities": "应用与实用工具",
  "Virtualization": "虚拟化工具", "Application Support": "应用支持文件", "App leftovers": "卸载残留",
  "Device backups & firmware": "设备备份与固件", "Time Machine": "时间机器", "Large files": "大文件",
  "Project artifacts": "项目构建产物", "System": "系统缓存与日志", "Other": "其他",
  "User app cache": "应用缓存", "User app logs": "应用日志", "Diagnostic reports": "诊断报告",
  "Crash reporter data": "崩溃报告", "Geod temp files": "定位服务临时文件",
  "macOS Help system cache": "系统帮助缓存", "Maps geo tile cache": "地图图块缓存",
  "Apple Media Services cache": "Apple 媒体服务缓存"
};
const zhTasks = {
  cache_refresh: "刷新访达缓存", saved_state_cleanup: "清理旧应用状态", fix_broken_configs: "修复损坏的偏好设置",
  network_optimization: "刷新 DNS 缓存", sqlite_vacuum: "整理应用数据库", prevent_network_dsstore: "网络卷访达设置",
  legacy_overrides_audit: "检查旧版系统设置", network_stack_optimize: "刷新网络栈", disk_permissions_repair: "修复磁盘权限",
  spotlight_index_optimize: "优化聚焦索引", spotlight_orphan_rules_cleanup: "清理失效的聚焦规则", periodic_maintenance: "系统定期维护",
  shared_file_list_repair: "修复共享文件列表", disk_verify: "验证磁盘", login_items_audit: "检查登录项",
  quarantine_cleanup: "整理隔离记录", launch_agents_cleanup: "检查启动代理", notification_cleanup: "整理通知数据", coreduet_cleanup: "整理 CoreDuet 数据"
};

function groupLabel(group) { return chinese ? zhGroups[group] || group : group; }

function optimizeItems(output, executed) {
  const fragment = document.createDocumentFragment();
  for (const line of output.split("\n")) {
    if (!line.startsWith("BURROW_OPTIMIZE\t")) continue;
    const [, id, name, status] = line.split("\t");
    const row = element("div", "result-line");
    const outcome = status === "applied" && !executed ? "planned" : status;
    row.append(element("strong", "", chinese ? zhTasks[id] || name : name), outcomeChip(outcome));
    fragment.append(row);
  }
  return fragment;
}

function scopeOf(item) {
  return item.leftover ? "leftover" : !item.selectable ? "review" : item.system ? "system" : "regular";
}

function setPlanScope(scope) {
  state.planScope = scope;
  for (const control of document.querySelectorAll("[data-plan-scope]")) {
    control.setAttribute("aria-pressed", String(control.dataset.planScope === scope));
  }
}

function outcomeChip(outcome) {
  const chip = element("span", "chip", t(outcome));
  if (["applied", "removed", "trashed"].includes(outcome)) chip.dataset.tone = "positive";
  else if (["failed", "attention", "changed"].includes(outcome)) chip.dataset.tone = "warning";
  return chip;
}

function cleanMatches(plan) {
  const query = $("plan-search").value.trim().toLocaleLowerCase(locale);
  return plan.items.filter(item => (state.planScope === "all" || state.planScope === scopeOf(item)) &&
    [item.path, groupLabel(item.group), groupLabel(item.family)].some(text => text.toLocaleLowerCase(locale).includes(query)));
}

function batchEligible(item) {
  return scopeOf(item) === "regular";
}

function updateSelection(plan) {
  const selected = [...plan.selected].map(id => plan.items[id]);
  const permanent = selected.filter(item => !item.leftover);
  const leftovers = selected.length - permanent.length;
  const size = permanent.reduce((sum, item) => sum + (item.bytes || 0), 0);
  const estimate = (permanent.some(item => item.bytes == null) ? "≥ " : "") + bytes(size);
  $("selection-size").textContent = estimate;
  const system = selected.filter(item => item.system).length;
  const outsideFilter = plan.visibleIDs ? selected.filter(item => !plan.visibleIDs.has(item.id)).length : 0;
  $("selection-total").textContent = selected.length ? [
    t("selected") + " " + count(selected.length, "entries"),
    leftovers ? count(leftovers, "selectedLeftovers") : "",
    system ? count(system, "selectedSystem") : "",
    outsideFilter ? count(outsideFilter, "outsideFilter") : "",
    t("estimatedSpace")
  ].filter(Boolean).join(" · ") : t("nothingSelected");
  document.querySelector('[data-run-maintenance="clean"]').disabled = !selected.length || state.maintenancePending;
  $("clear-selected").disabled = !selected.length || state.maintenancePending;
}

function cleanGroups(plan) {
  if (!plan || plan.executed || plan.kind !== "clean") return;
  const matches = cleanMatches(plan);
  plan.visibleIDs = new Set(matches.map(item => item.id));
  const groups = new Map();
  for (const item of matches) {
    const family = !item.leftover && item.family && !item.family.startsWith("/") ? item.family : item.group;
    if (!groups.has(family)) groups.set(family, []);
    groups.get(family).push(item);
  }
  const container = $("preview-output");
  const opened = new Set([...container.querySelectorAll("details[open]")].map(el => el.dataset.group));
  container.replaceChildren();
  if (!matches.length) container.append(element("p", "table-empty", t(
    state.planScope === "leftover" && !$("plan-search").value.trim() ? "noLeftovers" : plan.items.length ? "noMatches" : "nothingToClean"
  )));
  const bySize = [...groups].map(([group, items]) => ({
    group, items, size: items.reduce((n, item) => n + (item.selectable ? item.bytes || 0 : 0), 0)
  })).sort((a, b) => b.size - a.size || a.group.localeCompare(b.group, locale));
  const fragment = document.createDocumentFragment();
  for (const {group, items, size} of bySize) {
    const section = element("details", "plan-group");
    section.dataset.group = group;
    const summary = element("summary");
    const eligible = items.filter(item => item.selectable);
    const toggle = element("input");
    toggle.type = "checkbox";
    toggle.disabled = !eligible.length || state.maintenancePending;
    toggle.setAttribute("aria-label", t("selectGroup") + " " + groupLabel(group));
    const info = element("span", "group-label");
    const subtitle = items[0].leftover ? t("leftoverDescription") : groupLabel(items[0].group);
    info.append(element("strong", "", groupLabel(group)), element("small", "", subtitle + " · " + count(items.length, "entries")));
    const scopes = new Set(items.map(scopeOf));
    summary.append(toggle, info);
    if (scopes.size === 1 && !scopes.has("regular")) {
      const scope = scopeOf(items[0]);
      const badge = element("span", "chip", t(scope === "leftover" ? "leftoverAction" : scope + "Scope"));
      if (scope === "review") badge.dataset.tone = "warning";
      summary.append(badge);
    }
    const groupSize = (eligible.some(item => item.bytes == null) ? "≥ " : "") + bytes(size);
    summary.append(element("span", "group-size", eligible.length ? groupSize : "—"), element("span", "chevron", "⌄"));
    const content = element("div", "plan-children");
    const sync = () => {
      const n = eligible.filter(item => plan.selected.has(item.id)).length;
      toggle.checked = n > 0 && n === eligible.length;
      toggle.indeterminate = n > 0 && n !== eligible.length;
    };
    const populate = () => {
      if (content.childElementCount) return;
      for (const item of items) {
        const label = element("label", "plan-item");
        const scope = scopeOf(item);
        label.dataset.scope = scope;
        const box = element("input");
        box.type = "checkbox";
        box.checked = plan.selected.has(item.id);
        box.disabled = !item.selectable || state.maintenancePending;
        box.dataset.item = String(item.id);
        const names = element("span", "item-label");
        names.append(element("strong", "", item.path.split("/").pop()), element("small", "", item.path));
        if (!item.selectable) names.append(element("small", "", t("reviewOnly")));
        box.addEventListener("change", () => {
          if (box.checked) plan.selected.add(item.id);
          else plan.selected.delete(item.id);
          sync();
          updateSelection(plan);
        });
        label.append(box, names);
        if (scope !== "regular") {
          const badge = element("span", "chip", t(scope + "Scope"));
          if (scope === "review") badge.dataset.tone = "warning";
          label.append(badge);
        }
        label.append(element("span", "group-size", bytes(item.bytes)));
        content.append(label);
      }
    };
    toggle.addEventListener("change", () => {
      for (const item of eligible) {
        if (toggle.checked) plan.selected.add(item.id);
        else plan.selected.delete(item.id);
      }
      for (const box of content.querySelectorAll("input")) box.checked = plan.selected.has(Number(box.dataset.item));
      sync();
      updateSelection(plan);
    });
    section.append(summary, content);
    section.open = opened.has(group) || state.planScope === "leftover" || !!$("plan-search").value;
    if (section.open) populate();
    section.addEventListener("toggle", () => { if (section.open) populate(); });
    fragment.append(section);
    sync();
  }
  container.append(fragment);
  $("select-visible").disabled = state.maintenancePending || !matches.some(batchEligible);
  updateSelection(plan);
}

function resultPaths(rows) {
  const group = element("div");
  for (const item of rows) {
    const row = element("div", "result-line");
    row.append(element("span", "item-label", item.path), outcomeChip(item.status));
    group.append(row);
  }
  return group;
}
