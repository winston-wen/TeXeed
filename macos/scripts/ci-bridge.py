"""Run independent Bridge regressions and keep each probe's diagnostics together."""

from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path
import subprocess
import sys
from time import monotonic


def run(script, bridge):
    start = monotonic()
    result = subprocess.run([sys.executable, script, bridge],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    return result.returncode, result.stdout, monotonic() - start


def main(bridge, probes):
    # Each script has a private project and TEXEED_HOME. Keep its individual
    # requests sequential, including tests for process loss and state recovery.
    failures = []
    with ThreadPoolExecutor(max_workers=3) as pool:
        tasks = {pool.submit(run, path, bridge): path.name for path in probes}
        for task in as_completed(tasks):
            name = tasks[task]
            status, log, seconds = task.result()
            print(f"{name} ({seconds:.1f}s, exit {status})", flush=True)
            sys.stdout.buffer.write(log)
            sys.stdout.buffer.flush()
            if status:
                failures.append(name)
    if failures:
        raise SystemExit("Failed: " + ", ".join(failures))


if __name__ == "__main__":
    if len(sys.argv) < 3:
        raise SystemExit("Expected a Bridge executable and at least one test script")
    main(sys.argv[1], [Path(path) for path in sys.argv[2:]])
