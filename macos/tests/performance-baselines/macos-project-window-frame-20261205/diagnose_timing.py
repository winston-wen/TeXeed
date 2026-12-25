#!/usr/bin/env python3
"""Recompile a captured project-window run with timing at the bridge and AppKit boundaries."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from statistics import median
import json
import runpy
import subprocess

root = Path(__file__).resolve().parents[3]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('run', type=Path, help='Evidence directory printed by project_window_frame_native/run.py')
parent = parser.parse_args().run.resolve()
run = parent / 'diagnostics'
run.mkdir()
probe = root / 'tests/TeXeed.Mac.Tests/project_window_frame_native/Probe.swift'
helper = runpy.run_path(str(probe.with_name('run.py')))
text = probe.read_text()
text = text.replace('            let previous = heap()','            FrameTrace.openBridge = 0\n            FrameTrace.cachedBridge = 0\n            FrameTrace.placement = 0\n            FrameTrace.persistence = 0\n            let previous = heap()',1)
text = text.replace('"outerFrame": rectangle(window.frame)]','"outerFrame": rectangle(window.frame), "openBridgeMs": FrameTrace.openBridge,\n                             "cachedBridgeMs": FrameTrace.cachedBridge, "frameRestoreMs": FrameTrace.placement,\n                             "firstPersistMs": FrameTrace.persistence]',1)
text += '''
@MainActor enum FrameTrace {
    static var openBridge = 0.0
    static var cachedBridge = 0.0
    static var placement = 0.0
    static var persistence = 0.0
    static func elapsed(from start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }
}
'''
probe = run / 'Probe.swift'
probe.write_text(text)

def build(name):
    work = run / name
    work.mkdir(exist_ok=True)
    for file in (parent / name).glob('*.swift'):
        text = file.read_text()
        if file.name == 'Workspace.swift':
            text = text.replace('                let project: Project = try await Bridge.required(request)', '                let openBridgeStart = DispatchTime.now().uptimeNanoseconds\n                let project: Project = try await Bridge.required(request)\n                FrameTrace.openBridge = FrameTrace.elapsed(from: openBridgeStart)',1)
            text = text.replace('                if let preview: CachedPreview = try await Bridge.optional(cached) {', '                let cachedBridgeStart = DispatchTime.now().uptimeNanoseconds\n                defer { FrameTrace.cachedBridge = FrameTrace.elapsed(from: cachedBridgeStart) }\n                if let preview: CachedPreview = try await Bridge.optional(cached) {',1)
        if file.name == 'AppDelegate.swift':
            text = text.replace('                window.restoreProjectWindowPlacement(placement)', '                let restoreStart = DispatchTime.now().uptimeNanoseconds\n                window.restoreProjectWindowPlacement(placement)\n                FrameTrace.placement = FrameTrace.elapsed(from: restoreStart)',1)
            text = text.replace('        persistView()\n        let cleaned = URL(fileURLWithPath: path)', '        let persistStart = DispatchTime.now().uptimeNanoseconds\n        persistView()\n        FrameTrace.persistence = FrameTrace.elapsed(from: persistStart)\n        let cleaned = URL(fileURLWithPath: path)',1)
        (work / file.name).write_text(text)
    flags = ['-D', 'PROJECT_FRAME_CANDIDATE'] if name == 'candidate' else []
    executable = work / 'probe'
    subprocess.run(['swiftc','-swift-version','5','-O','-j','6','-parse-as-library',*flags,*sorted(work.glob('*.swift')),probe,'-o',executable],check=True,timeout=180)
    return executable

with ThreadPoolExecutor(max_workers=2) as pool:
    binaries = dict(zip(('before', 'candidate'), pool.map(build, ('before', 'candidate'))))
print('Diagnostic probes ready', flush=True)
bridge = parent / 'Runtime/TeXeed.Mac.Bridge'
pairs = []
for i in range(6):
    pair = {}
    for name in (binaries if i % 2 == 0 else reversed(binaries)):
        profile = run / f'{i}-{name}'
        env = helper['prepare'](profile, bridge)
        try:
            pair[name] = helper['execute'](binaries[name], env, profile / 'probe.log', '--measure')
        finally:
            helper['discard_preferences'](env)
    if i:
        pairs.append(pair)
    print('Diagnostic pair', i, flush=True)
stages = ('firstSharedProject','reopenA','reopenB','reopenSameFolderMain','reopenSameFolderIndependent')
for pair in pairs:
    for name in pair:
        pair[name] = {key: pair[name][key] for key in stages}
metrics = ('readyMs','openBridgeMs','cachedBridgeMs','frameRestoreMs','firstPersistMs')
changes = {stage:{metric:median(p['candidate'][stage][metric]-p['before'][stage][metric] for p in pairs) for metric in metrics} for stage in stages}
(run / 'diagnostic.json').write_text(json.dumps({'method':'Timing around two bridge awaits, departing persistView and AppKit placement restore with same operations, optimizations and fixture as primary run; one warm-up and five alternating pairs. Copies instrumented by diagnose_timing.py.', 'pairs':pairs,'pairedMedianChange':changes},indent=2)+'\n')
print(json.dumps(changes,indent=2))
