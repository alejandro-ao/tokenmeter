import SwiftUI
import TokenCore

struct TokenmeterApp: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate

    var body: some Scene {
        MenuBarExtra {
            MenuPanel().environment(delegate.model)
        } label: {
            MenuLabel().environment(delegate.model)
        }
        .menuBarExtraStyle(.window)

        Window("Tokenmeter", id: "dashboard") {
            Dashboard()
                .environment(delegate.model)
                // A Dock icon only while the window is open.
                .onDisappear { NSApp.setActivationPolicy(.accessory) }
        }
        .defaultSize(width: 1120, height: 800)
        .defaultLaunchBehavior(.suppressed)
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    @MainActor let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        // Show the window when opened by hand, stay quiet when started at login.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !atLogin { DispatchQueue.main.async { self.model.openDashboard() } }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        model.openDashboard()
        return false
    }
}

struct MenuLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "chart.bar.fill")
            Text(compact(model.value(model.todayRows)))
        }
        .onAppear { 
            model.openDashboard = {
                // Become a regular app first, or Stage Manager parks the new window in its side strip.
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                DispatchQueue.main.async {
                    openWindow(id: "dashboard")
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
        }
    }
}

struct MenuPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        let week = (0..<7).reversed().map { (key: model.dayKey(ago: $0), value: model.total(day: model.dayKey(ago: $0))) }
        let top = max(1, week.map(\.value).max() ?? 1)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Today").font(.subheadline).foregroundStyle(.secondary)
                Text(compact(model.value(model.todayRows))).font(.system(size: 32, weight: .semibold))
                    .contentTransition(.numericText())
                Text("\(compact(week.reduce(0) { $0 + $1.value } / 7)) daily average this week")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.todayRows.isEmpty {
                Text("No usage yet today").font(.callout).foregroundStyle(.secondary)
            } else {
                AgentBars(rows: model.todayRows, nameWidth: 84)
            }
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(week, id: \.key) { day in
                    VStack(spacing: 4) {
                        UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                            .fill(day.key == model.today ? Palette.series[0] : Palette.muted)
                            .frame(width: 22, height: max(2, 46 * CGFloat(day.value) / CGFloat(top)))
                        Text(Days.date(day.key)?.formatted(.dateTime.weekday(.narrow)) ?? "").font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .bottom)
                    .help("\(day.key): \(compact(day.value))")
                }
            }
            .frame(height: 66, alignment: .bottom)
            Divider()
            Picker("Count", selection: $model.metric) { ForEach(Metric.allCases) { Text($0.name).tag($0) } }
            Toggle("Open at login", isOn: $model.launchesAtLogin)
            HStack {
                Button("Open dashboard") { dismiss(); model.openDashboard() }.buttonStyle(.borderedProminent)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            StatusLine()
        }
        .padding(16)
        .frame(width: 300)
    }
}
