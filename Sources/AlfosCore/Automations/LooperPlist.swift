import Foundation

extension LooperEngine {

    /// (Re)generate the launchd LaunchAgent plist for `name` from its loop JSON.
    /// Port of the bash `gen_plist`: launchd fires `alfos auto-run <name>` in the
    /// user's GUI session (was `/bin/bash run-loop.sh <name>`). Schedule maps to
    /// StartInterval (interval) or StartCalendarInterval (calendar = one dict,
    /// hours = array of dicts). Written via PropertyListSerialization so escaping
    /// is handled for us.
    static func writePlist(for automation: Automation) throws {
        ensureLayout()
        let logPath = logsDir.appendingPathComponent("\(automation.name).launchd.log").path

        var dict: [String: Any] = [
            "Label": launchdLabel(automation.name),
            "ProgramArguments": [alfosBinaryForLaunchd, "auto-run", automation.name],
            "RunAtLoad": false,
            "ProcessType": "Interactive",
            "StandardOutPath": logPath,
            "StandardErrorPath": logPath,
        ]

        switch automation.schedule {
        case .interval(let minutes):
            dict["StartInterval"] = max(1, minutes) * 60
        case .calendar(let hour, let minute):
            dict["StartCalendarInterval"] = ["Hour": hour, "Minute": minute]
        case .hours(let hours, let minute):
            dict["StartCalendarInterval"] = hours.map { ["Hour": $0, "Minute": minute] }
        case .weekly(let weekday, let hour, let minute):
            dict["StartCalendarInterval"] = ["Weekday": weekday, "Hour": hour, "Minute": minute]
        }

        let data = try PropertyListSerialization.data(
            fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: plistURL(automation.name), options: .atomic)
    }
}
