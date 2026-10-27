#!/usr/bin/python3
"""Background-only CLI admission for the existing FSearch daemon.

The original signed binary is preserved, not modified. No daemon is launched
while the existing recovery hold is present or macOS memory pressure is not
normal. Source-level limits cover the daemon itself after its next build.
"""
import os
import hashlib
from pathlib import Path
import subprocess
import sys

PAUSE_RELATIVE = Path('.local/state/automation-run/paused/fsearch')
# This is the rebuilt native helper, not the quarantined pre-guard binary.
BINARY_RELATIVE = Path('Projects/findersearch/vendor/fsearch/target/release/fsearch')
RUNNER_RELATIVE = Path('Projects/agent-tools-wt/ledger-main/bin/automation-run')
TEMPORARY_FAILURE = 75
# Populated only by an atomic deployment of a successfully built guarded
# native helper. Both bounded builds were cancelled; old helpers stay blocked.
EXPECTED_NATIVE_SHA256 = None


def admission_error(home, pressure):
    if (Path(home) / PAUSE_RELATIVE).exists():
        return 'FSearch is paused during workstation recovery; do not remove the recovery hold or retry automatically.'
    if pressure != 1:
        return 'FSearch deferred: macOS memory pressure is not normal or could not be measured; do not retry automatically.'
    return None


def memory_pressure():
    try:
        probe = subprocess.run(
            ['/usr/sbin/sysctl', '-n', 'kern.memorystatus_vm_pressure_level'],
            capture_output=True, text=True, timeout=2, check=True)
        return int(probe.stdout.strip())
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def native_is_guarded(binary):
    if not EXPECTED_NATIVE_SHA256:
        return False
    try:
        return hashlib.sha256(Path(binary).read_bytes()).hexdigest() == EXPECTED_NATIVE_SHA256
    except OSError:
        return False


def main(args=None):
    args = sys.argv[1:] if args is None else args
    # Native install would overwrite this safety entry point with an
    # unsupervised executable; deployments must preserve the managed shim.
    if args and args[0] == "install":
        print("fsearch: native install is managed by the guarded deployment; temporarily paused.", file=sys.stderr)
        return TEMPORARY_FAILURE
    home = Path.home()
    # A hold must fail before any probe or original-binary execution.
    if (home / PAUSE_RELATIVE).exists():
        error = admission_error(home, None)
    else:
        error = admission_error(home, memory_pressure())
    if error:
        print('fsearch: ' + error, file=sys.stderr)
        return TEMPORARY_FAILURE
    binary = home / BINARY_RELATIVE
    if not binary.is_file() or not os.access(binary, os.X_OK):
        print('fsearch: rebuilt native helper missing; leave recovery hold in place.', file=sys.stderr)
        return TEMPORARY_FAILURE
    if not native_is_guarded(binary):
        print('fsearch: verified guarded native helper unavailable; temporarily paused. Do not retry automatically.', file=sys.stderr)
        return TEMPORARY_FAILURE
    os.environ['MallocSpaceEfficient'] = '1'
    os.environ['RAYON_NUM_THREADS'] = '2'
    try:
        os.setpriority(os.PRIO_PROCESS, 0, max(15, os.getpriority(os.PRIO_PROCESS, 0)))
        if args and args[0] in ('serve', 'bench'):
            runner = home / RUNNER_RELATIVE
            if not runner.is_file():
                print('fsearch: resource supervisor missing; temporarily paused.', file=sys.stderr)
                return TEMPORARY_FAILURE
            label = ('com.andrewfuller.fsearch-index' if args[0] == 'serve'
                     else 'com.andrewfuller.fsearch-bench')
            # Native serve stays in the supervised process group. It does not
            # call the shim again, and no FSearch daemon is auto-resumed here.
            command = ['/usr/sbin/taskpolicy', '-b', '/bin/sh', str(runner), label,
                       '--class', 'local_batch', '--', str(binary)] + args
        else:
            command = ['/usr/sbin/taskpolicy', '-b', str(binary)] + args
        os.execv(command[0], command)
    except OSError as error:
        print('fsearch: safe launch failed: ' + str(error), file=sys.stderr)
        return TEMPORARY_FAILURE


if __name__ == '__main__':
    raise SystemExit(main())
