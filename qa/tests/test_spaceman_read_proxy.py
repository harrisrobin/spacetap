import importlib.util
import pathlib
import socket
import tempfile
import threading
import time
import unittest


MODULE_PATH = pathlib.Path(__file__).parents[1] / "spaceman_read_proxy.py"
SPEC = importlib.util.spec_from_file_location("spaceman_read_proxy", MODULE_PATH)
proxy = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(proxy)


class ReadOnlyProxyTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temporary.name)
        self.hold = self.root / "hold-debug"
        self.log = self.root / "proxy.log"

    def tearDown(self):
        self.temporary.cleanup()

    def request(self, command):
        server, client = socket.socketpair()
        thread = threading.Thread(
            target=proxy.serve_connection,
            args=(server, "/fake/spaceman", self.hold, self.log, self.forward),
        )
        thread.start()
        client.sendall(f"{command}\n".encode())
        client.shutdown(socket.SHUT_WR)
        return client, thread

    @staticmethod
    def forward(_cli, command):
        return "ok", f"{command}-reply"

    def test_refuses_everything_except_read_only_status_and_debug(self):
        client, thread = self.request("pause")
        self.assertEqual(client.recv(4096), b"error\nQA proxy permits only status and debug\n")
        client.close()
        thread.join(1)

    def test_status_replies_while_debug_is_held_until_marker_removal(self):
        self.hold.touch()
        debug_client, debug_thread = self.request("debug")
        debug_client.settimeout(0.1)
        with self.assertRaises(TimeoutError):
            debug_client.recv(4096)

        status_client, status_thread = self.request("status")
        self.assertEqual(status_client.recv(4096), b"ok\nstatus-reply\n")
        status_client.close()
        status_thread.join(1)

        self.hold.unlink()
        debug_client.settimeout(1)
        self.assertEqual(debug_client.recv(4096), b"ok\ndebug-reply\n")
        debug_client.close()
        debug_thread.join(1)
        self.assertIn("debug-held", self.log.read_text())
        self.assertIn("debug-released", self.log.read_text())


if __name__ == "__main__":
    unittest.main()
