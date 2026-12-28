"""Exercise the installed monitor and diagnostics without a live account or cluster."""
import io
import os
import runpy
import subprocess
import sys
import unittest
from contextlib import redirect_stdout
from http.client import HTTPConnection
from unittest.mock import Mock, patch

runtime = runpy.run_path(sys.argv.pop())
monitor = runtime["monitor"]
globals_ = monitor.__globals__


class EndSimulation(Exception):
    pass


class Recovery(unittest.TestCase):
    def simulate(self, status, requested, result, server=None):
        clock = Mock()
        clock.monotonic.return_value = 0
        clock.time.return_value = 1

        def step(seconds):
            clock.monotonic.return_value += seconds
            if clock.monotonic.return_value >= 300:
                raise EndSimulation

        clock.sleep.side_effect = step
        recover = Mock(return_value=result)
        intent = Mock()
        intent.exists.return_value = requested
        with patch.dict(
            globals_, time=clock, heartbeat=Mock(), intent=intent,
            remote_status=lambda: status, recover=recover, metrics_server=lambda: server
        ), self.assertRaises(EndSimulation):
            monitor()
        return recover.call_count

    def test_status_protocol(self):
        from unittest.mock import MagicMock
        connect = MagicMock()
        client = connect.return_value.__enter__.return_value
        client.recv.side_effect = ['{"id": 1}', '{"id": 2, "result":{"status":"connected"}}']
        with patch.dict(globals_, socket=Mock(), unix_connect=connect):
            self.assertEqual(runtime["remote_status"](), "connected")
            self.assertIn("remoteControl/status/read", client.send.call_args.args[0])
            connect.side_effect = ConnectionRefusedError()
            self.assertEqual(runtime["remote_status"](), "offline")

    def test_commands(self):
        run = Mock(return_value=0)
        with patch.dict(globals_, run=run, remote_status=lambda: "connected"):
            main = runtime["main"]
            self.assertEqual(main(["codex", "restart"]), 0)
            self.assertEqual([call.args[-1] for call in run.call_args_list], ["stop", "start"])
            main(["claude", "status"])
            self.assertEqual(run.call_args.args, ("claude", "auth", "status"))
            main(["sdk", "install", "dotnet", "10"])
            self.assertEqual(run.call_args.args[1:], ("install", "dotnet", "10"))
            main(["cleanup"])
            self.assertEqual(run.call_args.args[0].name, "maintenance.sh")

    def test_backoff(self):
        self.assertEqual(self.simulate("offline", True, "runtime"), 3)
        self.assertEqual(self.simulate("errored", True, "quota"), 1)
        self.assertEqual(self.simulate("errored", True, "authentication"), 1)

    def test_respect_stop_and_unknown_protocol(self):
        self.assertEqual(self.simulate("offline", False, "runtime"), 0)
        self.assertEqual(self.simulate("unknown", True, "runtime"), 0)
        self.assertEqual(self.simulate("connected", True, "runtime"), 0)

    def test_metrics_opt_in(self):
        with patch.dict(os.environ, {}, clear=True), patch.dict(globals_, HTTPServer=Mock(), sandbox=Mock()):
            self.assertIsNone(runtime["metrics_server"]())
            globals_["HTTPServer"].assert_not_called()
            self.assertEqual(self.simulate("offline", True, "runtime"), 3)
            globals_["sandbox"].assert_not_called()
        with patch.dict(os.environ, DEVSTATION_METRICS="true"), patch.dict(
                globals_, HTTPServer=Mock(side_effect=OSError)):
            self.assertIsNone(runtime["metrics_server"]())

    def test_metrics_http(self):
        with patch.dict(os.environ, DEVSTATION_METRICS="true", AGENT_DEVSTATION_VSCODE_PASSWORD="secret-marker"):
            server = runtime["metrics_server"](("127.0.0.1", 0))
            self.addCleanup(server.server_close)
            self.addCleanup(server.shutdown)
            probe = Mock(return_value=True)
            with patch.dict(globals_, sandbox=probe, volumes=lambda: [("home", 0.125)]):
                self.assertEqual(self.simulate("errored", True, "quota", server), 1)
            client = HTTPConnection(*server.server_address, timeout=3)
            self.addCleanup(client.close)
            client.request("GET", "/metrics")
            response = client.getresponse()
            self.assertEqual(response.status, 200)
            text = response.read().decode()
            self.assertEqual(text.count("# HELP devstation_"), 7)
            self.assertEqual(text.count("# TYPE devstation_"), 7)
            for sample in ["remote_requested 1", "remote_connected 0", "monitor_timestamp_seconds 1",
                           "sandbox_ready 1", "consecutive_retries 1", 'recovery_total{result="quota"} 1',
                           'storage_used_ratio{volume="home"} 0.12500']:
                self.assertIn(f"devstation_{sample}\n", text)
            self.assertNotIn("secret-marker", text)
            self.assertNotIn("/home/", text)
            client.request("GET", "/")
            self.assertEqual(client.getresponse().status, 404)
            probe.assert_called_once()


class Diagnostics(unittest.TestCase):
    def test_optional_permissions(self):
        calls = Mock(side_effect=[
            subprocess.CompletedProcess([], 0, "applications.argoproj.io\nvolumes.longhorn.io\n", ""),
            subprocess.CompletedProcess([], 0, "yes\n", ""),
            subprocess.CompletedProcess([], 1, "no\n", "sensitive-info"),
        ])
        output = io.StringIO()
        with patch.dict(os.environ, {"KUBECONFIG": "ignored"}, clear=True), patch.dict(
                globals_, volumes=lambda: [], remote_status=lambda: "connected", sandbox=lambda: True,
                check=Mock(return_value=True), shutil=Mock(), subprocess=Mock(run=calls)
        ), redirect_stdout(output):
            self.assertEqual(runtime["doctor"](), 0)
        self.assertIn("list allowed in argocd", output.getvalue())
        self.assertIn("list denied in longhorn-system", output.getvalue())
        self.assertNotIn("sensitive-info", output.getvalue())
        self.assertEqual(calls.call_count, 3)
        for index, name in [(1, "argocd"), (2, "longhorn-system")]:
            command = calls.call_args_list[index]
            self.assertIn(f"--namespace={name}", command.args[0])
            self.assertIn("--request-timeout=5s", command.args[0])
            self.assertEqual(command.kwargs["timeout"], 7)

    def test_optional_discovery(self):
        for reply, expected in [
            (subprocess.CompletedProcess([], 0, "pods\n", ""), "API not detected"),
            (subprocess.CompletedProcess([], 1, "", "Forbidden"), "discovery denied"),
            (subprocess.TimeoutExpired("kubectl", 7), "discovery unavailable"),
        ]:
            with patch("subprocess.run", side_effect=[reply]) as command:
                details = list(runtime["optional_apis"]())
                self.assertEqual([detail for _, detail in details], [expected, expected])
                command.assert_called_once()


unittest.main()
