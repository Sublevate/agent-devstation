"""Exercise the installed monitor with a simulated Remote Control outage."""
import runpy
import sys
import unittest
from unittest.mock import Mock, patch

runtime = runpy.run_path(sys.argv.pop())
monitor = runtime["monitor"]
globals_ = monitor.__globals__


class EndSimulation(Exception):
    pass


class Recovery(unittest.TestCase):
    def simulate(self, status, requested, result):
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
            remote_status=lambda: status, recover=recover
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


unittest.main()
