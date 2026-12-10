// sudo reads the response from this helper's private stdout pipe.
import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
let dialog = NSAlert()
dialog.messageText = chinese ? "授权 Burrow 执行维护" : "Authorize Burrow"
let reason = ProcessInfo.processInfo.environment["BURROW_AUTH_REASON"] ?? ""
dialog.informativeText = reason + "\n\n" + (chinese ? "输入当前管理员账户的密码以继续：" : "Enter the password for administrator account ") + NSUserName()
let password = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
password.setAccessibilityLabel(chinese ? "账户密码" : "Account password")
dialog.accessoryView = password
dialog.addButton(withTitle: chinese ? "授权" : "Authorize")
dialog.addButton(withTitle: chinese ? "取消" : "Cancel").keyEquivalent = "\u{1b}"
dialog.window.initialFirstResponder = password
app.activate(ignoringOtherApps: true)
#if BURROW_SMOKE_TEST
// Exercise both controls with a disposable account. Release builds have no input driver.
DispatchQueue.main.async {
    guard dialog.accessoryView is NSSecureTextField, dialog.window.isVisible else { exit(2) }
    if CommandLine.arguments.contains("--answer-test"), let answer = readLine() {
        password.stringValue = answer
        dialog.buttons[0].performClick(nil)
    } else {
        dialog.buttons[1].performClick(nil)
    }
}
#endif
guard dialog.runModal() == .alertFirstButtonReturn else {
    FileHandle.standardError.write(Data("BURROW_AUTH_CANCELLED\n".utf8))
    exit(1)
}
FileHandle.standardOutput.write(Data((password.stringValue + "\n").utf8))
password.stringValue = ""
