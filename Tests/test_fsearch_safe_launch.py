import importlib.util
from pathlib import Path
import subprocess
import unittest
from unittest import mock

path = Path(__file__).resolve().parents[1] / 'scripts/fsearch-safe-launch.py'
spec = importlib.util.spec_from_file_location('fsearch_safe_launch', path)
safe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(safe)


class SafeLaunchTests(unittest.TestCase):
    def test_hold_is_checked_before_pressure_or_exec(self):
        with mock.patch.object(Path, 'exists', return_value=True), \
                mock.patch.object(safe, 'memory_pressure') as probe, \
                mock.patch.object(safe.os, 'execv') as execute:
            self.assertEqual(safe.main(['serve']), 75)
            probe.assert_not_called()
            execute.assert_not_called()

    def test_warning_critical_unknown_pressure_fail_closed(self):
        with mock.patch.object(Path, 'exists', return_value=False):
            for level in [None, 0, 2, 4, 99]:
                self.assertIsNotNone(safe.admission_error('/fixture', level))
            self.assertIsNone(safe.admission_error('/fixture', 1))

    def test_probe_failure_is_not_treated_as_safe(self):
        with mock.patch.object(subprocess, 'run', side_effect=subprocess.TimeoutExpired('sysctl', 2)):
            self.assertIsNone(safe.memory_pressure())

    def test_normal_probe_and_bounded_background_exec(self):
        result = subprocess.CompletedProcess([], 0, stdout='1\n')
        with mock.patch.object(subprocess, 'run', return_value=result):
            self.assertEqual(safe.memory_pressure(), 1)
        with mock.patch.object(Path, 'exists', return_value=False), \
                mock.patch.object(Path, 'is_file', return_value=True), \
                mock.patch.object(safe, 'memory_pressure', return_value=1), \
                mock.patch.object(safe.os, 'access', return_value=True), \
                mock.patch.object(safe, 'native_is_guarded', return_value=True), \
                mock.patch.object(safe.os, 'getpriority', return_value=0), \
                mock.patch.object(safe.os, 'setpriority') as nice, \
                mock.patch.object(safe.os, 'execv') as execute, \
                mock.patch.dict(safe.os.environ, {}, clear=False):
            safe.main(['mcp'])
            nice.assert_called_once_with(safe.os.PRIO_PROCESS, 0, 15)
            command = execute.call_args[0][1]
            self.assertEqual(command[:2], ['/usr/sbin/taskpolicy', '-b'])
            self.assertEqual(command[-1], 'mcp')
            self.assertEqual(safe.os.environ['RAYON_NUM_THREADS'], '2')
            self.assertEqual(safe.os.environ['MallocSpaceEfficient'], '1')

    def test_existing_lower_priority_is_not_promoted(self):
        with mock.patch.object(Path, 'exists', return_value=False), \
                mock.patch.object(Path, 'is_file', return_value=True), \
                mock.patch.object(safe, 'memory_pressure', return_value=1), \
                mock.patch.object(safe.os, 'access', return_value=True), \
                mock.patch.object(safe, 'native_is_guarded', return_value=True), \
                mock.patch.object(safe.os, 'getpriority', return_value=19), \
                mock.patch.object(safe.os, 'setpriority') as nice, \
                mock.patch.object(safe.os, 'execv'), \
                mock.patch.dict(safe.os.environ, {}, clear=False):
            safe.main(['serve'])
            nice.assert_called_once_with(safe.os.PRIO_PROCESS, 0, 19)

class SupervisedDaemonTests(unittest.TestCase):
    def launch_patches(self, command):
        stack = __import__('contextlib').ExitStack()
        stack.enter_context(mock.patch.object(Path, 'exists', return_value=False))
        stack.enter_context(mock.patch.object(Path, 'is_file', return_value=True))
        stack.enter_context(mock.patch.object(safe, 'memory_pressure', return_value=1))
        stack.enter_context(mock.patch.object(safe.os, 'access', return_value=True))
        stack.enter_context(mock.patch.object(safe, 'native_is_guarded', return_value=True))
        stack.enter_context(mock.patch.object(safe.os, 'getpriority', return_value=0))
        stack.enter_context(mock.patch.object(safe.os, 'setpriority'))
        execute = stack.enter_context(mock.patch.object(safe.os, 'execv'))
        stack.enter_context(mock.patch.dict(safe.os.environ, {}, clear=False))
        with stack:
            safe.main(command)
        return execute

    def test_serve_uses_existing_aggregate_supervisor(self):
        execute = self.launch_patches(['serve'])
        command = execute.call_args[0][1]
        self.assertEqual(command[:3], ['/usr/sbin/taskpolicy', '-b', '/bin/sh'])
        self.assertTrue(command[3].endswith('/Projects/agent-tools-wt/ledger-main/bin/automation-run'))
        self.assertEqual(command[4:8], ['com.andrewfuller.fsearch-index', '--class', 'local_batch', '--'])
        self.assertTrue(command[8].endswith('/vendor/fsearch/target/release/fsearch'))
        self.assertEqual(command[9:], ['serve'])
        self.assertNotIn('/.local/bin/fsearch', command[8])

    def test_bench_is_heavy_and_queries_stay_light(self):
        execute = self.launch_patches(['bench', 'fixture'])
        self.assertEqual(execute.call_args[0][1][4], 'com.andrewfuller.fsearch-bench')
        execute = self.launch_patches(['fixture', '--json'])
        self.assertEqual(execute.call_args[0][1][:2], ['/usr/sbin/taskpolicy', '-b'])

    def test_missing_supervisor_never_falls_back_to_native_serve(self):
        native = Path.home() / safe.BINARY_RELATIVE
        with mock.patch.object(Path, 'exists', return_value=False), \
                mock.patch.object(Path, 'is_file', lambda path: path == native), \
                mock.patch.object(safe, 'memory_pressure', return_value=1), \
                mock.patch.object(safe.os, 'access', return_value=True), \
                mock.patch.object(safe, 'native_is_guarded', return_value=True), \
                mock.patch.object(safe.os, 'getpriority', return_value=0), \
                mock.patch.object(safe.os, 'setpriority'), \
                mock.patch.object(safe.os, 'execv') as execute:
            self.assertEqual(safe.main(['serve']), 75)
            execute.assert_not_called()


class ManagedInstallTests(unittest.TestCase):
    def test_native_install_cannot_overwrite_the_safe_entry_point(self):
        with mock.patch.object(safe, 'memory_pressure') as probe, \
                mock.patch.object(safe.os, 'execv') as execute:
            self.assertEqual(safe.main(['install', '--login']), 75)
            probe.assert_not_called()
            execute.assert_not_called()


class PoolCapContractTests(unittest.TestCase):
    def test_secondary_scan_and_relist_pools_cannot_restore_full_fanout(self):
        src = Path(__file__).resolve().parents[1] / 'vendor/fsearch/src'
        self.assertIn('let threads = threads.clamp(1, crate::safety::MAX_WORKERS);', (src / 'walk.rs').read_text())
        live = (src / 'live.rs').read_text()
        self.assertIn('.num_threads(crate::safety::MAX_WORKERS)', live)
        self.assertNotIn('.num_threads(12)', live)


class NativeDeploymentLatchTests(unittest.TestCase):
    def test_unbuilt_or_unverified_native_cannot_run_when_recovery_marker_is_removed(self):
        with mock.patch.object(safe, 'EXPECTED_NATIVE_SHA256', None), \
                mock.patch.object(Path, 'read_bytes') as read:
            self.assertFalse(safe.native_is_guarded('/fixture'))
            read.assert_not_called()
    def test_native_hash_must_match_verified_deployment(self):
        data = b'fixture only; not executable'
        digest = __import__('hashlib').sha256(data).hexdigest()
        with mock.patch.object(Path, 'read_bytes', return_value=data), \
                mock.patch.object(safe, 'EXPECTED_NATIVE_SHA256', digest):
            self.assertTrue(safe.native_is_guarded('/fixture'))
        with mock.patch.object(Path, 'read_bytes', return_value=data), \
                mock.patch.object(safe, 'EXPECTED_NATIVE_SHA256', '0' * 64):
            self.assertFalse(safe.native_is_guarded('/fixture'))


if __name__ == '__main__':
    unittest.main()
