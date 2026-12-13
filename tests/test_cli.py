import contextlib
import io
import subprocess
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from engine import cli, diagnostics


class EnvironmentTests(unittest.TestCase):
    def test_cli_help_lists_doctor(self):
        output = io.StringIO()
        with contextlib.redirect_stdout(output), self.assertRaises(SystemExit) as caught:
            cli.main(["--help"])

        self.assertEqual(caught.exception.code, 0)
        self.assertIn("doctor", output.getvalue())

    def test_doctor_reports_missing_tools_without_running_commands(self):
        output = io.StringIO()
        with (
            contextlib.redirect_stdout(output),
            patch("engine.diagnostics.shutil.which", return_value=None),
            patch("engine.diagnostics.subprocess.run") as run,
        ):
            self.assertEqual(cli.main(["doctor"]), 0)

        run.assert_not_called()
        self.assertIn("ffprobe: missing from PATH", output.getvalue())
        self.assertIn("nvidia-smi missing from PATH", output.getvalue())

    def test_reports_gpu_details_from_read_only_query(self):
        executable = "nvidia-smi.exe"
        result = subprocess.CompletedProcess([], 0, "Fixture GPU, 4096, 3000, 123\n")
        with (
            patch("engine.diagnostics.shutil.which", return_value=executable),
            patch("engine.diagnostics.subprocess.run", return_value=result) as run,
        ):
            gpus, error = diagnostics.query_gpus()

        self.assertIsNone(error)
        self.assertEqual(gpus, [diagnostics.NvidiaGpu("Fixture GPU", 4096, 3000, "123")])

        self.assertEqual(
            run.call_args.args[0],
            [
                executable,
                "--query-gpu=name,memory.total,memory.free,driver_version",
                "--format=csv,noheader,nounits",
            ],
        )
        self.assertEqual(run.call_args.kwargs["timeout"], 5)

    def test_gpu_query_failure_keeps_subprocess_details_private(self):
        with (
            patch("engine.diagnostics.shutil.which", return_value="nvidia-smi.exe"),
            patch(
                "engine.diagnostics.subprocess.run",
                side_effect=subprocess.CalledProcessError(1, [], stderr="private path"),
            ),
        ):
            self.assertEqual(diagnostics.query_gpus(), ([], "nvidia-smi hardware query failed"))

    def test_windows_gpu_wrapper_is_not_run(self):
        with (
            patch("engine.diagnostics.sys.platform", "win32"),
            patch("engine.diagnostics.shutil.which", return_value="nvidia-smi.bat"),
            patch("engine.diagnostics.subprocess.run") as run,
        ):
            gpus, error = diagnostics.query_gpus()

        run.assert_not_called()
        self.assertEqual(gpus, [])
        self.assertIn("query skipped", error)

    def test_gpu_query_timeout_is_sanitized(self):
        with (
            patch("engine.diagnostics.shutil.which", return_value="nvidia-smi.exe"),
            patch(
                "engine.diagnostics.subprocess.run",
                side_effect=subprocess.TimeoutExpired(["private/path"], 5),
            ),
        ):
            self.assertEqual(
                diagnostics.query_gpus(), ([], "nvidia-smi hardware query timed out")
            )

    def test_unreadable_gpu_details(self):
        result = subprocess.CompletedProcess([], 0, "NVIDIA L4, 23034, N/A, 580.95.05\n")
        with (
            patch("engine.diagnostics.shutil.which", return_value="nvidia-smi.exe"),
            patch("engine.diagnostics.subprocess.run", return_value=result),
        ):
            self.assertEqual(
                diagnostics.query_gpus(), ([], "nvidia-smi returned unreadable GPU details")
            )

    def test_inference_preflight(self):
        l4 = "NVIDIA L4, 23034, 22500, 580.95.05\n"
        cases = (
            ("expected L4", l4, None, 0, "passed (container GPU passthrough and CUDA unverified)"),
            (
                "missing toolkit", l4, "nvidia-container-cli", 1,
                "nvidia-container-cli: missing from PATH",
            ),
            ("missing Docker", l4, "docker", 1, "docker: missing from PATH"),
            (
                "different model", l4.replace("NVIDIA L4", "NVIDIA L40"), None, 1,
                "expected exactly one NVIDIA L4",
            ),
            ("multiple GPUs", l4 * 2, None, 1, "expected exactly one NVIDIA L4"),
        )
        disk_usage = SimpleNamespace(free=42 * 1024**3)
        for case, gpu_output, missing_tool, expected_exit, expected_text in cases:
            with self.subTest(case=case):
                output = io.StringIO()
                with (
                    contextlib.redirect_stdout(output),
                    patch("engine.diagnostics.sys.platform", "linux"),
                    patch(
                        "engine.diagnostics.shutil.which",
                        side_effect=lambda command: None if command == missing_tool else command,
                    ),
                    patch(
                        "engine.diagnostics.subprocess.run",
                        return_value=subprocess.CompletedProcess([], 0, gpu_output),
                    ) as run,
                    patch(
                        "engine.diagnostics.Path.read_text",
                        return_value="MemTotal: 16384000 kB\nMemAvailable: 10485760 kB\n",
                    ),
                    patch("engine.diagnostics.shutil.disk_usage", return_value=disk_usage),
                ):
                    self.assertEqual(cli.main(["doctor", "--profile", "inference"]), expected_exit)

                self.assertIn(expected_text, output.getvalue())
                self.assertIn("22500 MiB free", output.getvalue())
                self.assertIn("Host RAM available: 10240 MiB", output.getvalue())
                self.assertIn("Working filesystem free: 42.0 GiB", output.getvalue())
                self.assertEqual(run.call_count, 1)
