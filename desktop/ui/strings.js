"use strict";

const chinese = /^zh\b/i.test(window.burrowLanguage || navigator.language);
const locale = chinese ? "zh-CN" : "en";
const copy = chinese ? {
  navigation: "主要页面", overview: "系统概览", storage: "磁盘分析", apps: "应用管理", maintenance: "清理与优化", history: "操作记录",
  overviewDescription: "查看本机的资源使用与运行状态", storageDescription: "查看目录大小，定位占用空间最多的文件",
  appsDescription: "查找应用、查看占用并定位安装位置", maintenanceDescription: "先查看维护计划，再决定是否执行",
  historyDescription: "查看 Mole 记录的清理与维护操作",
  connecting: "正在读取状态", live: "状态实时更新", paused: "概览更新已暂停", disconnected: "状态暂不可用",
  chooseFolder: "选择文件夹…", uninstall: "卸载…", refresh: "刷新", health: "健康评分", waitingForStatus: "正在等待本机数据…",
  healthy: "运行平稳", attention: "有项目值得留意", needsAttention: "建议检查资源使用", uptime: "已运行",
  network: "网络速率", recentSamples: "最近采样", download: "下载", upload: "上传",
  cpuUsage: "CPU 使用率", memory: "内存", memoryUsage: "内存使用率", diskFree: "可用存储", diskUsage: "磁盘使用率",
  cores: " 个逻辑核心", used: "已用", of: " / ", processes: "活跃进程", processDescription: "来自最近一次进程采样",
  staleProcesses: "进程采样暂未更新，显示上次结果", noProcesses: "当前采样没有进程数据", name: "名称", showMore: "显示更多", showLess: "收起",
  cancel: "取消", pickScanTitle: "选择要分析的文件夹", pickScanDescription: "查看目录的已测量大小和大文件。可继续打开子目录。",
  back: "返回", reveal: "在 Finder 中显示", measuredSize: "已测量大小", folderContents: "目录内容", allEntries: "当前目录", largestFiles: "最大文件",
  size: "大小", actions: "操作", open: "打开", other: "其他", partial: "部分测量", unknown: "未知", scanWorking: "正在扫描", scanCancelled: "已取消扫描",
  emptyFolder: "此目录暂无可显示的条目", noLargeFiles: "未找到达到阈值的大文件", entries: " 个条目", files: " 个文件", scanFailed: "无法扫描此目录",
  installedApps: "已安装的应用", searchApps: "搜索应用", sortApps: "应用排序", sortName: "按名称", sortSize: "按大小", sortSource: "按来源",
  application: "应用", source: "来源", nativeApp: "应用", appsCount: " 个应用", appsWorking: "正在读取应用列表…", noApps: "应用列表为空", noMatches: "没有匹配的应用",
  clean: "清理", cleanDescription: "扫描可回收的缓存和其他临时文件，查看 CLI 估算的空间和候选项。",
  optimize: "优化", optimizeDescription: "检查 CLI 提供的系统维护项目，查看哪些项目可执行、跳过或不可用。",
  previewClean: "扫描清理项目", previewOptimize: "预览优化", runMaintenance: "在 Burrow 中执行…", previewLog: "预览输出",
  previewWorking: "正在生成预览…", previewCancelled: "已取消预览", previewFailed: "预览未完成",
  previewCompleted: "预览已完成。实际执行时 CLI 会重新检查。", cleanPreview: "清理预览", optimizePreview: "优化预览",
  estimatedSpace: "预计可回收", candidateItems: "候选项", plannedTasks: "预计执行任务",
  copy: "复制输出", copied: "已复制", showTenMore: "再加载 10 个", maintenanceRunning: "正在执行维护…", maintenanceDone: "维护已结束，请查看执行结果。", maintenanceFailed: "维护未完整完成", maintenanceResult: "执行结果", keepAppData: "保留个人应用数据", reviewUninstall: "预览卸载", moveToTrash: "移到废纸篓…", uninstallReady: "请核对待移除文件。更改数据选项后需要重新预览。", uninstallWorking: "正在检查应用及相关文件…", uninstallDone: "应用已移到废纸篓。", uninstallLimited: "当前可卸载无需管理员权限的普通应用。", uninstallError: "卸载未完成", close: "关闭",
  recentRuns: "最近的运行", historyWorking: "正在读取操作记录…", noHistory: "暂无操作记录", runs: " 次运行", command: "命令",
  startedAt: "开始时间", operations: "操作数", failedTasks: "失败任务", preview: "预览",
  unavailable: "暂时不可用", desktopOnly: "请从 Burrow 应用打开此界面。", requestFailed: "读取失败"
} : {
  navigation: "Sections", overview: "Overview", storage: "Storage", apps: "Applications", maintenance: "Maintenance", history: "Activity",
  overviewDescription: "System health and resource use on this Mac", storageDescription: "Explore directory sizes and find files using the most space",
  appsDescription: "Find applications, check their sizes, and reveal them in Finder", maintenanceDescription: "Review a maintenance preview before making changes",
  historyDescription: "Review the cleanup and maintenance runs recorded by Mole",
  connecting: "Connecting to this Mac", live: "Live system metrics", paused: "Overview paused", disconnected: "Metrics unavailable",
  chooseFolder: "Choose folder…", uninstall: "Uninstall…", refresh: "Refresh", health: "Health score", waitingForStatus: "Waiting for a system snapshot…",
  healthy: "Running smoothly", attention: "Some readings need attention", needsAttention: "Check resource use", uptime: "Uptime",
  network: "Network throughput", recentSamples: "Recent samples", download: "Download", upload: "Upload",
  cpuUsage: "CPU use", memory: "Memory", memoryUsage: "Memory use", diskFree: "Available storage", diskUsage: "Disk use",
  cores: " logical cores", used: "used", of: " of ", processes: "Active processes", processDescription: "From the latest process sample",
  staleProcesses: "Process sampling has stalled. Showing the latest available results.", noProcesses: "No process data in this sample", name: "Name", showMore: "Show more", showLess: "Show less",
  cancel: "Cancel", pickScanTitle: "Choose a folder to analyze", pickScanDescription: "See measured sizes and large files, then open individual directories.",
  back: "Back", reveal: "Reveal in Finder", measuredSize: "Measured size", folderContents: "Folder contents", allEntries: "Current folder", largestFiles: "Largest files",
  size: "Size", actions: "Actions", open: "Open", other: "Other", partial: "Partially measured", unknown: "Unknown", scanWorking: "Scanning", scanCancelled: "Scan cancelled",
  emptyFolder: "No items to show in this folder", noLargeFiles: "No files above the large-file threshold", entries: " items", files: " files", scanFailed: "Could not scan this folder",
  installedApps: "Installed applications", searchApps: "Search apps", sortApps: "Sort apps", sortName: "By name", sortSize: "By size", sortSource: "By source",
  application: "Application", source: "Source", nativeApp: "App", appsCount: " apps", appsWorking: "Reading installed applications…", noApps: "No applications listed", noMatches: "No matching applications",
  clean: "Clean", cleanDescription: "Scan reclaimable caches and other temporary files. Review the space estimate and candidates from the CLI.",
  optimize: "Optimize", optimizeDescription: "Review which system maintenance tasks are available and which will be skipped.",
  previewClean: "Scan for cleanup", previewOptimize: "Preview optimization", runMaintenance: "Run in Burrow…", previewLog: "Preview transcript",
  previewWorking: "Generating a preview…", previewCancelled: "Preview cancelled", previewFailed: "Preview did not finish",
  previewCompleted: "Preview complete. The CLI checks the system again when you run it.", cleanPreview: "Cleanup preview", optimizePreview: "Optimization preview",
  estimatedSpace: "Estimated reclaimable space", candidateItems: "Candidate items", plannedTasks: "Applicable tasks",
  copy: "Copy output", copied: "Copied", showTenMore: "Load 10 more", maintenanceRunning: "Running maintenance…", maintenanceDone: "Maintenance finished. See the results below.", maintenanceFailed: "Maintenance did not finish", maintenanceResult: "Results", keepAppData: "Keep personal app data", reviewUninstall: "Review uninstall", moveToTrash: "Move to Trash…", uninstallReady: "Review the files below. Review again after changing the data option.", uninstallWorking: "Checking the app and related files…", uninstallDone: "The app was moved to the Trash.", uninstallLimited: "Burrow can uninstall ordinary apps that do not require administrator access.", uninstallError: "Uninstall did not finish", close: "Close",
  recentRuns: "Recent runs", historyWorking: "Reading activity…", noHistory: "No recorded activity", runs: " runs", command: "Command",
  startedAt: "Started", operations: "Operations", failedTasks: "Failed tasks", preview: "Preview",
  unavailable: "Unavailable", desktopOnly: "Open this interface from the Burrow app.", requestFailed: "Could not read data"
};

function t(key) {
  return copy[key] ?? key;
}

Object.assign(copy, chinese ? {
  cleanDescription: "按类别检查缓存和临时文件，勾选想要清理的项目。", optimizeDescription: "检查系统维护任务，查看可执行项目和处理结果。",
  uninstallInProgress: "请在确认窗口中继续。需要管理员权限时，Burrow 会弹出授权窗口。",
  remainingFiles: "仍在原处的关联文件", uninstallLimited: "先核对应用和关联文件。需要管理员权限时，Burrow 会请求授权。",
  brewManaged: "此应用由 Homebrew 管理。", adminAfterReview: "确认后将申请管理员授权。",
  authRetry: "授权未通过，已保留你的选择。可以重新授权，或取消勾选系统项目。",
  includeSystem: "包含系统项目（需授权）", cleanSelected: "清理所选…", filterItems: "按名称或路径筛选", selectVisible: "选择筛选结果",
  clear: "清除选择", chooseItems: "展开类别查看文件。只有勾选的项目会被永久清理。", selected: "已选", selectGroup: "选择类别",
  reviewOnly: "仅供查看 · 请单独检查目录内容或交由所属工具管理", nothingToClean: "本次扫描没有发现候选项目。",
  removed: "已清理", retained: "已保留", changed: "项目已变动", missing: "已不存在", removedCount: " 项已清理", retainedCount: " 项已保留",
  partialCompletion: "部分项目未执行，请查看结果。", trashed: "已移到废纸篓", noTaskResults: "未收到任务结果。",
  uninstall_application: "应用本体", uninstall_related: "关联文件", uninstall_system: "系统文件", uninstall_review: "仅供检查",
  uninstall_kept: "保留的个人数据", uninstall_personal: "移除的个人数据", details: "查看诊断详情",
  applied: "已执行", planned: "可执行", unchanged: "无需更改", skipped: "已跳过", attention: "需检查", failed: "失败"
} : {
  cleanDescription: "Review caches and temporary files by category, then choose what to clean.",
  uninstallInProgress: "Continue in the confirmation sheet. Burrow will ask for a password if needed.",
  remainingFiles: "Associated files still present", uninstallLimited: "Review the app and its associated files. Burrow will ask for administrator access when needed.",
  brewManaged: "Homebrew manages this application.", adminAfterReview: "Administrator authorization follows confirmation.",
  authRetry: "Authorization was declined. Your selection is saved. Retry or uncheck system items.",
  includeSystem: "Include system items (authorization required)", cleanSelected: "Clean selected…", filterItems: "Filter by name or path",
  selectVisible: "Select matches", clear: "Clear selection", chooseItems: "Expand a category to review files. Only checked items will be permanently cleaned.",
  selected: "Selected", selectGroup: "Select group", reviewOnly: "Review only · inspect nested items or manage with the owning tool",
  nothingToClean: "This scan found no cleanup candidates.", removed: "Cleaned", retained: "Kept", changed: "Changed since scan", missing: "No longer present",
  removedCount: " cleaned", retainedCount: " kept", partialCompletion: "Some items were not completed. Review the results.",
  trashed: "Moved to Trash", noTaskResults: "No task results received.", uninstall_application: "Application bundle",
  uninstall_related: "Associated files", uninstall_system: "System files", uninstall_review: "For review",
  uninstall_kept: "Personal data to keep", uninstall_personal: "Personal data to remove", details: "Diagnostic details",
  applied: "Applied", planned: "Available", unchanged: "Up to date", skipped: "Skipped", attention: "Needs attention", failed: "Failed"
});

Object.assign(copy, chinese ? {
  overview: "概览", storage: "存储", apps: "应用", maintenance: "维护", history: "活动",
  overviewDescription: "查看 Mac 的系统指标与进程采样。", storageDescription: "浏览目录占用及大文件。",
  appsDescription: "查找已安装应用，卸载前核对关联文件。", maintenanceDescription: "先扫描并审阅，再决定是否执行。",
  historyDescription: "查看清理、维护与预览记录。", maintainMac: "维护 Mac", goMaintenance: "前往维护",
  scanThenDecide: "先扫描，然后决定保留哪些内容。", returnRoot: "返回根目录", storageView: "存储视图",
  scanReadOnly: "扫描不会删除文件", findReclaimable: "查找可重新生成的内容", systemTasks: "系统优化任务",
  reviewBeforeRun: "执行前审阅任务", backToMaintenance: "返回维护", previewClean: "扫描 Mac", previewOptimize: "预览优化任务",
  cleanReviewDescription: "仅清理你审阅并勾选的项目。", optimizeReviewDescription: "逐项核对任务和授权范围。",
  optimizeAuthorization: "确认后将请求管理员授权。", runMaintenance: "审阅后执行…",
  liveSample: "实时采样", workingStatus: "处理中", scanComplete: "扫描完成", inventoryReady: "本机清单",
  historyReady: "本机记录", reviewReady: "待审阅", reviewApp: "审阅",
  candidateScope: "候选项目范围", allScopes: "全部", regularScope: "常规", systemScope: "系统", reviewScope: "仅供查看",
  noMatches: "没有匹配的项目", recentRuns: "最近会话", viewRun: "查看", endedAt: "结束时间",
  selectVisible: "选择常规匹配项", nothingSelected: "未选择任何项目", selectedSystem: " 项属系统范围", outsideFilter: " 项不在当前筛选中"
} : {
  overviewDescription: "See system readings and process samples for this Mac.",
  storageDescription: "Explore folder sizes and large files.", appsDescription: "Find installed apps and review their files before uninstalling.",
  maintenanceDescription: "Scan and review before deciding what to run.", historyDescription: "See cleanup, maintenance, and preview runs.",
  maintainMac: "Maintain this Mac", goMaintenance: "Go to Maintenance", scanThenDecide: "Scan first, then decide what to keep.",
  returnRoot: "Back to root", storageView: "Storage view", scanReadOnly: "Scanning does not delete files",
  findReclaimable: "Find files that can be regenerated", systemTasks: "System optimization tasks", reviewBeforeRun: "Review tasks before running",
  backToMaintenance: "Back to Maintenance", previewClean: "Scan Mac", previewOptimize: "Preview optimization",
  cleanReviewDescription: "Review and select only the items you want to clean.",
  optimizeReviewDescription: "Review the tasks and their authorization requirements.",
  optimizeAuthorization: "Administrator authorization follows confirmation.", runMaintenance: "Review and run…",
  liveSample: "Live sample", workingStatus: "Working", scanComplete: "Scan complete", inventoryReady: "Local inventory",
  historyReady: "Local history", reviewReady: "Ready to review", reviewApp: "Review",
  candidateScope: "Candidate scope", allScopes: "All", regularScope: "Regular", systemScope: "System", reviewScope: "Review only",
  noMatches: "No matching items", recentRuns: "Recent sessions", viewRun: "View", endedAt: "Ended",
  selectVisible: "Select regular matches", nothingSelected: "Nothing selected", selectedSystem: " system items", outsideFilter: " outside this filter"
});
