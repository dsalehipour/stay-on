import SwiftUI
import AppKit

extension Engine {
    var controls: [String] {
        if confirmUpdate { return ["later","install"] }
        if !page {
            return ["settings","enabled","MonitorCodex","MonitorClaude"] + (updates.busy ? [] : ["update"]) + ["log","quit"]
        }
        var ids = ["back","login","schedule","reserveDown","reserveUp","heat","more"]
        if advanced { for k in ["inactive","check","guard"] { ids += [k+"Down",k+"Up"] } }
        return ids + ["export"]
    }
    func move(_ delta: Int) {
        let ids = controls
        let current = ids.firstIndex(of: focus ?? "") ?? (delta > 0 ? -1 : 0)
        focus = ids[(current + delta + ids.count) % ids.count]
    }
    func perform(_ id: String) {
        switch id {
        case "enabled": toggle()
        case "MonitorCodex","MonitorClaude": switchSource(id)
        case "settings": showSettings(true)
        case "back": showSettings(false)
        case "login": setLogin(!login)
        case "schedule": changeUpdateInterval()
        case "update":
            if updates.available {
                confirmUpdate = true
                focus = "later"
            } else { checkUpdates() }
        case "later": confirmUpdate = false; focus = "update"
        case "install": installUpdate()
        case "heat": set("ThermalLimit",settings["ThermalLimit"] == 1 ? 2 : 1)
        case "log": openLog()
        case "export": exportApp()
        case "quit": NSApp.terminate(nil)
        case "more": advanced.toggle(); resize?()
        default:
            let amount = id.hasSuffix("Down") ? -1 : 1
            let key = String(id.dropLast(amount == -1 ? 4 : 2))
            guard let option = choice(key) else { return }
            let current = min(option.range.upperBound, max(option.range.lowerBound, option.value))
            set(option.key, min(option.range.upperBound, max(option.range.lowerBound, current + amount)))
        }
    }
    struct Option {
        let key: String, value: Int, range: ClosedRange<Int>
    }
    func choice(_ key: String) -> Option? {
        switch key {
        case "reserve": return Option(key: "BatteryReservePercent", value: settings["BatteryReservePercent"] ?? 20, range: 1...100)
        case "inactive": return Option(key: "InactivityMinutes",value: settings["InactivityMinutes"] ?? 60,range: 1...Int(Int32.max))
        case "check": return Option(key: "CheckSeconds",value: settings["CheckSeconds"] ?? 2,range: 1...(min(11,max(2,settings["WatchdogSeconds"] ?? 15))-1))
        case "guard": return Option(key: "WatchdogSeconds",value: settings["WatchdogSeconds"] ?? 15,range: (min(10,max(1,settings["CheckSeconds"] ?? 2))+1)...60)
        default: return nil
        }
    }
}

private struct Interactive: ButtonStyle {
    let focused: Bool
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(configuration.isPressed ? 0.14 : (hover ? 0.075 : 0))))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor, lineWidth: focused ? 2 : 0))
            .onHover { inside in hover = inside; if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
            .onDisappear { if hover { NSCursor.pop(); hover = false } }
    }
}

struct Panel: View {
    @ObservedObject var engine: Engine
    @Environment(\.colorScheme) var scheme
    var reading: Reading { engine.reading }
    let tint = Color(red: 0.02, green: 0.57, blue: 0.49)
    var body: some View {
        VStack(alignment: .leading,spacing: 0) {
            if engine.confirmUpdate, case let .available(release) = engine.updates {
                updateConfirmation(release)
            } else if engine.page { settings } else { overview }
            if let error = engine.error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true).padding(.horizontal,12).padding(.vertical,8)
            }
        }
        .font(.system(size: 14))
        .padding(12)
        .frame(width: 380, alignment:.leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    func control<Label:View>(_ id:String, _ title:String, @ViewBuilder label: ()->Label) -> some View {
        Button(action: { engine.focus = nil;engine.perform(id) }, label:label)
            .buttonStyle(Interactive(focused:engine.focus == id))
            .accessibilityLabel(Text(title))
            .focusable(false)
    }
    func glyph(_ name:String, size:CGFloat = 16) -> some View {
        Image(systemName:name).font(.system(size:size,weight:.medium)).frame(width:22)
    }
    func toggle(_ value:Bool) -> some View {
        Capsule().fill(value ? tint : Color.secondary.opacity(0.50)).frame(width:38,height:23)
            .overlay(alignment:value ? .trailing : .leading) {
                Circle().fill(.white).frame(width:19,height:19).shadow(color:.black.opacity(0.17),radius:1,y:1).padding(2)
            }
            .animation(.easeOut(duration:0.15),value:value)
    }
    var accent: Color {
        switch reading.state {
        case .awake: return Color(red:0.38,green:1,blue:0.83)
        case .ready: return Color(red:0.55,green:0.85,blue:1)
        case .warning: return Color(red:1,green:0.78,blue:0.37)
        default: return .white
        }
    }
    var statusSymbol: String {
        switch reading.state {
        case .awake: return "sparkle"
        case .ready: return "moon.stars.fill"
        case .paused: return "pause.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .pending: return "ellipsis"
        }
    }
    var status: some View {
        HStack(spacing:13) {
            Image(systemName:statusSymbol)
                .font(.system(size:22, weight:.semibold))
                .foregroundStyle(accent)
                .frame(width:43,height:43)
                .background(accent.opacity(0.12), in: Circle())
            VStack(alignment:.leading,spacing:5) {
                Text(reading.title).font(.system(size:19,weight:.semibold)).foregroundStyle(.white)
                Text(reading.detail).font(.system(size:14)).foregroundStyle(Color.white.opacity(0.89))
                    .fixedSize(horizontal:false,vertical:true).lineSpacing(1)
            }
            Spacer(minLength:0)
        }
        .padding(.horizontal,16).padding(.vertical,16)
        .frame(maxWidth:.infinity, minHeight:101,alignment:.leading)
        .background(LinearGradient(colors: [reading.active ? Color(red:0.015,green:0.32,blue:0.33) : Color(red:0.17,green:0.25,blue:0.32),Color(red:0.035,green:0.12,blue:0.21)], startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:16,style:.continuous))
    }
    func info(_ icon:String,_ label:String,_ detail:String) -> some View {
        HStack(spacing:9) {
            glyph(icon).foregroundStyle(.secondary)
            Text(label)
            Spacer()
            Text(detail).foregroundStyle(Color.primary.opacity(0.78)).monospacedDigit()
        }.padding(.horizontal,10).frame(height:31)
    }
    var batterySymbol: String {
        if reading.ac { return "powerplug" }
        if reading.percent < 0 { return "battery.0" }
        let level = Int((Double(reading.percent) / 25).rounded()) * 25
        return "battery.\(level)percent"
    }
    var batteryString:String {
        if reading.percent < 0 { return "Unknown" }
        return String(reading.percent) + (reading.ac ? "% · Plugged in" : "% · On battery")
    }
    func sourceRow(_ name: String,_ count:Int) -> some View {
        let id = "Monitor" + name
        let on = engine.monitors(id)
        let checking = engine.toggleEnabled && on && reading.reason != "paused" && reading.reason != "starting"
        let text = !on ? "Off" : (!engine.toggleEnabled ? "Paused" : (!checking ? "Checking…" :
                   (count < 0 ? "Unavailable" : (count == 0 ? "Idle" : "\(count) running"))))
        let running = checking && count > 0
        return control(id,"Monitor " + name) {
            HStack(spacing:9) {
                glyph(name == "Codex" ? "terminal" : "asterisk",size:15)
                    .foregroundStyle(.secondary)
                Text(name)
                Spacer()
                if running { Circle().fill(tint).frame(width:7,height:7) }
                Text(text).monospacedDigit().foregroundStyle(Color.primary.opacity(0.78))
                toggle(on).padding(.leading,4)
            }.padding(.horizontal,10).frame(height:37)
        }
        .accessibilityValue(text + (on ? ", enabled" : ", disabled"))
        .help(name == "Claude" ? "Follow local Claude Code tasks, including scheduled runs in Claude Desktop." :
              "Follow local Codex tasks.")
    }
    var overview: some View {
        Group {
            HStack(spacing:8) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:40,height:40)
                Text(Engine.appName).font(.system(size:17, weight:.semibold))
                Spacer()
                control("settings","Settings") {
                    glyph("gearshape",size:18).frame(width:34,height:34)
                }.help("Settings  ⌘,")
            }.padding(.horizontal,4).padding(.bottom,10)
            status
            control("enabled", "Stay awake during tasks") {
                HStack(spacing:9) {
                    Text("Stay awake during tasks").fontWeight(.medium)
                    Spacer()
                    toggle(engine.toggleEnabled)
                }.padding(.horizontal,10).frame(height:45)
            }
            .accessibilityValue(engine.toggleEnabled ? "On" : "Off")
            .padding(.top,5)
            Divider().padding(.horizontal,9).padding(.bottom,6)
            sourceRow("Codex",reading.codex)
            sourceRow("Claude",reading.claude)
            Divider().padding(.horizontal,9).padding(.vertical,6)
            info(batterySymbol,"Power",batteryString)
            info("thermometer.medium","Temperature",reading.thermalText)
            info("moon","Battery reserve","\(engine.settings["BatteryReservePercent"] ?? 20)%")
            Divider().padding(.horizontal,9).padding(.vertical,7)
            updateRow
            HStack(spacing:0) {
                control("log","Open activity log") {
                    HStack(spacing:7) { glyph("clock.arrow.circlepath",size:14);Text("Activity Log") }
                        .padding(.horizontal,9).frame(height:33)
                }
                Spacer()
                control("quit","Quit " + Engine.appName) {
                    HStack(spacing:6) { Text("Quit");Text("⌘Q").foregroundStyle(.secondary) }
                        .padding(.horizontal,10).frame(height:33)
                }
            }
        }
    }
    var updateRow: some View {
        let state = engine.updates
        return VStack(alignment: .leading, spacing: 0) {
            control("update", state.action) {
                HStack(spacing:9) {
                    if state.busy {
                        ProgressView().controlSize(.small).frame(width:22)
                    } else {
                        glyph(state.available ? "arrow.down.circle.fill" : "arrow.triangle.2.circlepath",size:16)
                    }
                    Text(state.action).fontWeight(state.available ? .semibold : .regular)
                    Spacer(minLength:4)
                    if state.available {
                        glyph("chevron.right",size:12)
                    } else if state == .current {
                        Image(systemName:"checkmark.circle.fill").foregroundStyle(tint)
                        Text("Up to date").foregroundStyle(.secondary)
                    } else if !state.busy {
                        Text("v"+engine.version).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal,9).frame(minHeight:38)
            }
            .disabled(state.busy)
            .background(state.available ? tint.opacity(0.14) : Color.clear,in:RoundedRectangle(cornerRadius:9))
            .help("Stay On " + String(Engine.installedTag.dropFirst()) + " · GitHub updates  ⌘U")
            if case let .failed(reason) = state {
                Text(reason).fixedSize(horizontal:false,vertical:true)
                    .foregroundStyle(.secondary).padding(.horizontal,10).padding(.bottom,6)
            }
        }
    }
    func updateConfirmation(_ release: AppRelease) -> some View {
        VStack(alignment:.leading, spacing:14) {
            HStack(spacing:10) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:48,height:48)
                VStack(alignment:.leading, spacing:3) {
                    Text("Update Stay On?").font(.system(size:18,weight:.semibold))
                    Text(String(Engine.installedTag.dropFirst()) + " → " + release.label).foregroundStyle(.secondary)
                }
            }
            Text("Keep the lid open. Stay On will briefly pause while it restarts. Your settings will stay the same.")
                .fixedSize(horizontal:false,vertical:true).lineSpacing(2)
            HStack(spacing:10) {
                control("later","Later") {
                    Text("Later").frame(maxWidth:.infinity,minHeight:38)
                }.background(Color.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:9))
                control("install","Update and restart") {
                    Text("Update & Restart").fontWeight(.semibold).foregroundStyle(.white)
                        .frame(width:176,height:38)
                }.background(Color(red:0.0,green:0.43,blue:0.37),in:RoundedRectangle(cornerRadius:9))
                .disabled(engine.exporting)
            }
        }.padding(9)
    }
    func step(_ id:String,_ label:String,_ unit:String) -> some View {
        let option = engine.choice(id)!
        return HStack(spacing:5) {
            Text(label)
            Spacer()
            Text("\(option.value)\(unit)").monospacedDigit().foregroundStyle(.secondary)
            HStack(spacing:0) {
                control(id+"Down","Decrease "+label) { glyph("minus",size:12).frame(width:33,height:30) }
                    .disabled(option.value <= option.range.lowerBound)
                Divider().frame(height:16)
                control(id+"Up","Increase "+label) { glyph("plus",size:12).frame(width:33,height:30) }
                    .disabled(option.value >= option.range.upperBound)
            }.background(Color.primary.opacity(scheme == .dark ? 0.12 : 0.065),in:RoundedRectangle(cornerRadius:9))
        }.padding(.horizontal,9).frame(height:39)
    }
    var settings: some View {
        Group {
            HStack {
                control("back","Back to status") {
                    HStack(spacing:7) { glyph("chevron.left",size:14);Text("Settings").font(.system(size:17,weight:.semibold)) }
                        .padding(.horizontal,5).frame(height:36)
                }
                Spacer()
                Text(Engine.installedTag).foregroundStyle(.secondary).padding(.trailing,10)
            }.padding(.bottom,6)
            Divider().padding(.horizontal,9)
            control("login","Open at login") {
                HStack { Text("Open at login"); Spacer();toggle(engine.login) }.padding(.horizontal,9).frame(height:42)
            }.accessibilityValue(engine.login ? "On" : "Off")
            control("schedule","Check for updates") {
                HStack {
                    Text("Check for updates")
                    Spacer()
                    Text(engine.updateInterval).foregroundStyle(.secondary)
                    Image(systemName:"arrow.left.arrow.right").foregroundStyle(.secondary)
                }.padding(.horizontal,9).frame(height:39)
            }.accessibilityValue(engine.updateInterval)
                .help("Switch between hourly, daily, weekly and manual GitHub checks.")
            step("reserve","Battery reserve","%")
            control("heat","Temperature limit") {
                HStack {
                    Text("Temperature limit")
                    Spacer()
                    Text(engine.settings["ThermalLimit"] == 1 ? "Warm" : "Serious").foregroundStyle(.secondary)
                    Image(systemName:"arrow.left.arrow.right").foregroundStyle(.secondary)
                }.padding(.horizontal,9).frame(height:39)
            }.help("Switch between Warm and Serious")
            Text("Normal sleep resumes at either limit. Keep your Mac out of a bag while it’s awake.")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).padding(.horizontal,9).padding(.vertical,8)
            Divider().padding(.horizontal,9).padding(.vertical,4)
            control("more","Advanced settings") {
                HStack {
                    Text("Advanced").fontWeight(.medium)
                    Spacer()
                    glyph(engine.advanced ? "chevron.up" : "chevron.down",size:12)
                }.padding(.horizontal,9).frame(height:36)
            }
            if engine.advanced {
                step("inactive","Task inactivity"," min")
                step("check","Check for tasks every"," sec")
                step("guard","Helper timeout"," sec")
                Text("Tasks with no updates stop keeping your Mac awake. If the helper stops responding, the timeout releases the hold.")
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).padding(.horizontal,9).padding(.vertical,8)
            }
            Divider().padding(.horizontal,9).padding(.vertical,4)
            control("export","Export app as ZIP") {
                HStack(spacing:9) {
                    glyph("square.and.arrow.up",size:15)
                    Text(engine.exporting ? "Creating ZIP…" : "Export App as ZIP")
                    Spacer()
                    glyph("arrow.up.right",size:12).foregroundStyle(.secondary)
                }.padding(.horizontal,9).frame(height:36)
            }.disabled(engine.exporting || engine.updates == .installing).help("Show a portable copy in Finder. Settings and logs stay on this Mac.")
        }
    }
}
