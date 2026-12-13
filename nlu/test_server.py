"""用假的模型測真實 HTTP 連線，不需要 GPU 或模型檔。"""
import json
import threading
import unittest
from http.client import HTTPConnection
from unittest.mock import patch

import server


class ServerTest(unittest.TestCase):
    def setUp(self):
        self.laya = self.enterContext(patch("nlu.LayaNLU"))
        self.laya.return_value.device = "cpu"
        self.laya.return_value.parse.return_value = {"actions": [{"type": "cmd", "cmd": "go"}]}
        self.asr = self.enterContext(patch("asr.ASR"))
        self.asr.return_value.device = "cpu"
        self.asr.return_value.model_id = "Qwen"
        self.asr.return_value.transcribe_wav.return_value = ("出發", "出发", 10)

    def start(self, *args):
        srv = server.create_server(["--port", "0", *args])
        self.addCleanup(srv.server_close)
        thread = threading.Thread(target=srv.serve_forever, args=(0.02,))
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(srv.shutdown)
        return srv.server_port

    def request(self, port, path, body=None, status=200):
        conn = HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            if body is None:
                conn.request("GET", path)
            else:
                conn.request("POST", path, json.dumps(body))
            response = conn.getresponse()
            self.assertEqual(response.status, status)
            return json.load(response)
        finally:
            conn.close()

    def test_split(self):
        voice = self.start("--asr-only")
        self.laya.assert_not_called()
        health = self.request(voice, "/health")
        self.assertIsNone(health["ckpt"])
        self.assertEqual(health["asr"], "Qwen")
        self.request(voice, "/parse", {"text": "出發"}, 503)

        text = self.start("--no-asr", "--ckpt", "test")
        self.asr.assert_called_once()
        health = self.request(text, "/health")
        self.assertEqual(health["ckpt"], "test")
        self.assertIsNone(health["asr"])
        self.request(text, "/asr", {"wav_b64": "UklGRg=="}, 503)

        result = self.request(voice, "/asr", {"wav_b64": "UklGRg=="})
        self.asr.return_value.transcribe_wav.assert_called_once_with(b"RIFF")
        parsed = self.request(text, "/parse", {"text": result["text"]})
        self.laya.return_value.parse.assert_called_once_with("出發", None, [])
        self.assertEqual(parsed["actions"][0]["cmd"], "go")

    def test_combined(self):
        health = self.request(self.start(), "/health")
        self.assertTrue(health["ckpt"])
        self.assertEqual(health["asr"], "Qwen")

    def test_voice_load_failure(self):
        self.asr.side_effect = RuntimeError("missing model")
        with self.assertRaises(RuntimeError):
            self.start("--asr-only")
        port = self.start()
        self.assertIsNone(self.request(port, "/health")["asr"])
        self.request(port, "/parse", {"text": "出發"})
