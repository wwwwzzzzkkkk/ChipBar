#!/usr/bin/env python3
"""Probe the real monitor, Charts and panel with accelerated synthetic samples.

Uses temporary source copies and command-line defaults; does not change saved
settings or use hardware sensors. Opens a test panel in the current GUI session.
Memory is TASK_VM_INFO physical footprint, including compressed allocations.
"""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import statistics
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--seconds', type=int, default=180)
    parser.add_argument('--spacing-ms', type=int, default=20)
    parser.add_argument('--prefill', type=int, default=0, help='send initial samples rapidly before opening the panel')
    parser.add_argument('--chart-revision', help='read only Dashboard.swift from a Git ref, keeping the fixed reader')
    parser.add_argument('--legacy-material', action='store_true')
    parser.add_argument('--no-chart', action='store_true', help='omit only the trend in temporary test sources')
    parser.add_argument('--gaps', action='store_true', help='emit missing power metrics periodically for visual gap QA')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--cpu-compare', action='store_true',
                        help='Measure the real GUI probe process while Home is open/closed')
    parser.add_argument('--sidecar-motion', action='store_true',
                        help='Alternate power/application sidecards and measure main-run-loop stalls (not display FPS)')
    args = parser.parse_args()
    if args.seconds < 30 or args.spacing_ms < 1 or args.prefill < 0:
        parser.error('seconds must be >= 30 and spacing-ms >= 1')
    root = Path(__file__).resolve().parents[1]
    args.output = args.output.resolve()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='chipbar-ui-soak-') as directory:
        folder = Path(directory)
        core = sorted((root / 'Sources/ChipBarCore').glob('*.swift'))
        subprocess.run(['xcrun', 'swiftc', '-O', '-emit-library', '-emit-module',
                        '-module-name', 'ChipBarCore', *map(str, core),
                        '-Xlinker', '-install_name', '-Xlinker', '@rpath/libChipBarCore.dylib',
                        '-o', 'libChipBarCore.dylib'], cwd=folder, check=True)
        sources = []
        for source in sorted((root / 'Sources/ChipBar').glob('*.swift')):
            if source.name == 'App.swift':
                continue
            target = folder / source.name
            target.write_bytes(source.read_bytes())
            if args.chart_revision and source.name == 'Dashboard.swift':
                target.write_bytes(subprocess.check_output(['git', 'show', f'{args.chart_revision}:Sources/ChipBar/Dashboard.swift'], cwd=root))
            if args.no_chart and source.name == 'Dashboard.swift':
                target.write_text(target.read_text().replace('            trend\n', '            // trend omitted for the control probe\n'))
            sources.append(str(target))
        # Same-file extension can exercise private production lifecycle methods.
        # No accessibility automation, persistent defaults or product API changes.
        with (folder / 'MenuController.swift').open('a') as stream:
            stream.write('''
extension MenuController {
    func soakOpen() { if !panel.isVisible { togglePanel() } }
    func soakClose() { hidePanel(animated: false) }
    func soakSwitchSidecar(_ index: Int) {
        guard panel.isVisible else { return }
        let kind: DashboardSidePanelKind = index.isMultiple(of: 2) ? .power : .applications
        precondition(!NSScreen.screens.isEmpty)
        if index > 0 { precondition(sidePanelController?.isVisible == true) }
        dashboardState.sidePanel = kind
        precondition(sidePanelController?.isVisible == true)
        guard let power = dashboardState.sidePanelSourceY(for: .power, in: panel),
              let apps = dashboardState.sidePanelSourceY(for: .applications, in: panel),
              abs(power - apps) > 10 else { fatalError("Source cards must occupy distinct rows") }
        print("SOURCE power", power, "applications", apps)
        if let sidecar = sidePanelController {
            precondition(abs((sidecar.testOrigin ?? -99999) - (kind == .power ? power : apps)) < 1)
        }
    }
    var soakMounted: Bool { dashboardMounted }
    var soakVisible: Bool { panel.isVisible }
    func soakCapture(path: String) throws {
        try capture(view: panelMaterial, path: path + ".view.png")
        captureScreenWindow(path: path + ".window.png")
    }
}
''')
        with (folder / 'SidePanelController.swift').open('a') as stream:
            stream.write('\nextension ChipBarSidePanelController { var testOrigin: CGFloat? { revealOriginOnScreen } }\n')
        helper = folder / 'fixture-macmon'
        fixture = root / 'Tests/ChipBarCoreTests/Fixtures/m1-pro.json'
        helper.write_text('#!/usr/bin/python3\n' + f'''
import json, math, os, time
from pathlib import Path
data = json.loads(Path({str(fixture)!r}).read_text())
i = 0
while True:
    sample = dict(data)
    sample['all_power'] = 5 + 2 * math.sin(i / 20)
    if {args.gaps!r} and i % 200 < 10:
        for key in ('all_power', 'cpu_power', 'gpu_power', 'ane_power'): sample[key] = None
    os.write(1, json.dumps(sample).encode() + b'\\n')
    i += 1
    time.sleep(0.0001 if i < {args.prefill} else {args.spacing_ms / 1000!r})
''')
        helper.chmod(0o755)
        harness = folder / 'Probe.swift'
        harness.write_text('''import AppKit
import SwiftUI
@main enum Probe {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        UserDefaults.standard.register(defaults: [DashboardTileLayoutModel.orderKey: ["powerSupply", "applications", "cluster", "powerTrend"]])
        let monitor = Monitor()
        let controller = MenuController(monitor: monitor)
        let duration = Int(CommandLine.arguments[1])!
        let start = Date()
        var records: [[String: Any]] = []
        let exerciseSidecards = CommandLine.arguments.contains("--sidecar-motion")
        var switchIndex = 0
        var lastSwitchSecond = -1
        var switchCosts: [Double] = []
        var motionUntil: TimeInterval = 0
        var lastTick = ProcessInfo.processInfo.systemUptime
        var transitionGaps: [Double] = []
        // Measures main-run-loop responsiveness, NOT WindowServer FPS.
        // Scoped to opt-in motion probes, leaving existing CPU tests unchanged.
        let motionTimer: Timer? = exerciseSidecards
            ? Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let now = ProcessInfo.processInfo.systemUptime
                    if now < motionUntil { transitionGaps.append((now - lastTick) * 1000) }
                    lastTick = now
                }
            } : nil
        if let motionTimer { RunLoop.main.add(motionTimer, forMode: .common) }
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                let seconds = Int(Date().timeIntervalSince(start))
                let phase = seconds < duration * 2 / 3 ? "open" : seconds < duration * 5 / 6 ? "closed" : "reopened"
                if phase == "closed" { controller.soakClose() }
                else { controller.soakOpen() }
                if exerciseSidecards, phase == "open", seconds != lastSwitchSecond {
                    lastSwitchSecond = seconds
                    let before = ProcessInfo.processInfo.systemUptime
                    motionUntil = before + 0.55
                    controller.soakSwitchSidecar(switchIndex)
                    switchIndex += 1
                    switchCosts.append((ProcessInfo.processInfo.systemUptime - before) * 1000)
                }
                precondition(monitor.history.count <= 600, "history exceeds bound")
                precondition(controller.soakMounted == (phase != "closed"), "hidden dashboard remains mounted")
                if seconds % 5 == 0 || seconds >= duration {
                    var info = task_vm_info_data_t()
                    var size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
                    let result = withUnsafeMutablePointer(to: &info) { pointer in
                        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size)
                        }
                    }
                    precondition(result == KERN_SUCCESS)
                    let record: [String: Any] = ["seconds": seconds, "phase": phase,
                        "historyCount": monitor.history.count, "connected": monitor.connected,
                        "panelVisible": controller.soakVisible, "dashboardMounted": controller.soakMounted,
                        "footprintBytes": info.phys_footprint, "residentBytes": info.resident_size]
                    records.append(record)
                    print(String(data: try! JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), encoding: .utf8)!)
                    fflush(stdout)
                }
                if seconds >= duration {
                    try! controller.soakCapture(path: CommandLine.arguments[2])
                    if exerciseSidecards {
                        let gaps = transitionGaps.sorted()
                        let summary: [String: Any] = [
                            "switchCount": switchCosts.count,
                            "meanSwitchDispatchMS": switchCosts.reduce(0, +) / Double(max(1, switchCosts.count)),
                            "maxSwitchDispatchMS": switchCosts.max() ?? 0,
                            "runLoopGapSamples": gaps.count,
                            "p95RunLoopGapMS": gaps.isEmpty ? 0 : gaps[Int(Double(gaps.count - 1) * 0.95)],
                            "gapsOver33MS": gaps.filter { $0 > 33.3 }.count,
                            "method": "60Hz timer gaps during transitions; not display FPS"
                        ]
                        let data = try! JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys])
                        try! data.write(to: URL(fileURLWithPath: CommandLine.arguments[2] + ".motion.json"))
                        print("CHIPBAR_SIDECAR_MOTION=" + String(data: data, encoding: .utf8)!)
                    }
                    let data = try! JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys])
                    try! data.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
                    let success = exerciseSidecards ? (switchIndex >= 12 && !transitionGaps.isEmpty) : (monitor.connected && monitor.history.count > 0)
                    monitor.stop(forQuit: true)
                    exit(success ? 0 : 1)
                }
            }
        }
        withExtendedLifetime((monitor, controller, timer, motionTimer)) { app.run() }
    }
}
''')
        subprocess.run(['xcrun', 'swiftc', '-O', '-I', str(folder), '-L', str(folder),
                        '-lChipBarCore', '-Xlinker', '-rpath', '-Xlinker', str(folder),
                        *sources, str(harness), '-o', 'probe'], cwd=folder, check=True)
        command = [str(folder / 'probe'), str(args.seconds), str(args.output),
                   '-macmonPath', str(helper), '-interval', '1000']
        if args.legacy_material:
            command.append('--legacy-material')
        if args.sidecar_motion:
            command.append('--sidecar-motion')
        if args.cpu_compare:
            # ps reports per-process %CPU. Its exponentially smoothed value is
            # useful for open/closed comparison on the SAME hosted Mac, not a
            # claim about energy draw or a different Apple Silicon device.
            samples = []
            start = time.monotonic()
            probe = subprocess.Popen(command)
            try:
                while probe.poll() is None:
                    elapsed = time.monotonic() - start
                    phase = ('open' if elapsed < args.seconds * 2 / 3 else
                             'closed' if elapsed < args.seconds * 5 / 6 else 'reopened')
                    # Discard the first 2 seconds of every phase to exclude
                    # transition bursts and the startup page materialization.
                    phase_start = (0 if phase == 'open' else
                                   args.seconds * 2 / 3 if phase == 'closed' else
                                   args.seconds * 5 / 6)
                    try:
                        result = subprocess.run(
                            ['ps', '-p', str(probe.pid), '-o', '%cpu='],
                            text=True, capture_output=True, check=False)
                        value = float(result.stdout.strip())
                        if elapsed - phase_start >= 2:
                            samples.append({'second': round(elapsed, 2),
                                            'state': phase, 'cpu_percent': value})
                    except (ValueError, OSError):
                        pass
                    time.sleep(1)
                code = probe.wait(timeout=5)
            finally:
                if probe.poll() is None:
                    probe.kill()
                    probe.wait(timeout=5)
            summary = {}
            for state in ('open', 'closed', 'reopened'):
                values = [r['cpu_percent'] for r in samples if r['state'] == state]
                if values:
                    summary[state] = {
                        'samples': len(values), 'mean_cpu_percent': round(statistics.mean(values), 3),
                        'peak_cpu_percent': round(max(values), 3)
                    }
            profile = {'host': subprocess.getoutput('sw_vers -productVersion'),
                       'method': 'ps -p <probe_pid> -o %cpu=, 1 Hz; 2s phase warm-up excluded',
                       'workload': ('synthetic macmon; sidecard motion/open/closed/reopened' if args.sidecar_motion
                                    else 'local synthetic macmon; GUI panel open/closed/reopened'),
                       'summary': summary, 'samples': samples}
            result_path = args.output.with_suffix('.cpu.json')
            result_path.write_text(json.dumps(profile, indent=2))
            print('CHIPBAR_CPU_COMPARISON=' + json.dumps(summary, sort_keys=True), flush=True)
            print(f'CPU profile: {result_path}', flush=True)
            if code != 0:
                raise subprocess.CalledProcessError(code, command)
        else:
            subprocess.run(command, check=True, timeout=args.seconds + 30)
    print(f'Results: {args.output}')


if __name__ == '__main__':
    main()
