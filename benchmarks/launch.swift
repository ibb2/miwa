import AppKit

// Measure only the process we launch. No window titles or content are collected.
func visible(_ pid: Int32) -> Bool {
  let windows =
    CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    as? [[String: Any]] ?? []
  return windows.contains { window in
    guard window[kCGWindowOwnerPID as String] as? Int32 == pid,
      window[kCGWindowLayer as String] as? Int == 0,
      let bounds = window[kCGWindowBounds as String] as? [String: CGFloat]
    else { return false }
    return (bounds["Width"] ?? 0) >= 400 && (bounds["Height"] ?? 0) >= 300
  }
}

func usage(_ pid: Int32) -> rusage_info_v4 {
  var info = rusage_info_v4()
  let result = withUnsafeMutablePointer(to: &info) {
    proc_pid_rusage(
      pid, RUSAGE_INFO_V4, UnsafeMutableRawPointer($0).assumingMemoryBound(to: rusage_info_t?.self))
  }
  precondition(result == 0)
  return info
}

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
let millisecondsPerTick = Double(timebase.numer) / Double(timebase.denom) / 1e6

let app = URL(fileURLWithPath: CommandLine.arguments[1])
guard let bundle = Bundle(url: app),
  bundle.bundleIdentifier?.hasPrefix("local.miwa.bench.") == true,
  let executable = bundle.executableURL
else { fatalError("Use an isolated benchmark copy") }
print("run,window_ms,cpu_2s_ms,cpu_2_to_5s_ms,footprint_5s_mib,resident_5s_mib")
for run in 0...Int(CommandLine.arguments[2])! {
  let process = Process()
  process.executableURL = executable
  process.standardOutput = FileHandle.standardError
  let start = ProcessInfo.processInfo.systemUptime
  func elapsed() -> Double { ProcessInfo.processInfo.systemUptime - start }
  try process.run()
  let pid = process.processIdentifier
  defer {
    if process.isRunning { process.terminate() }
    process.waitUntilExit()
  }
  while process.isRunning && elapsed() < 2 && !visible(pid) { usleep(4000) }
  let window = elapsed()
  guard window < 2, process.isRunning else { throw CocoaError(.executableLoad) }
  Thread.sleep(forTimeInterval: 2 - elapsed())
  let first = usage(pid)
  Thread.sleep(forTimeInterval: 5 - elapsed())
  guard visible(pid) else { throw CocoaError(.executableLoad) }
  let last = usage(pid)
  let cpu = first.ri_user_time + first.ri_system_time
  let values = [
    window * 1000, Double(cpu) * millisecondsPerTick,
    Double(last.ri_user_time + last.ri_system_time - cpu) * millisecondsPerTick,
    Double(last.ri_phys_footprint) / 1_048_576, Double(last.ri_resident_size) / 1_048_576,
  ]
  print(([String(run)] + values.map { String(format: "%.2f", $0) }).joined(separator: ","))
  fflush(stdout)
}
