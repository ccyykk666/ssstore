import importlib.util
from io import BytesIO
from pathlib import Path
import unittest
from unittest.mock import patch
from urllib.error import HTTPError

spec = importlib.util.spec_from_file_location("assets", Path(__file__).parents[1] / "prepare-kbsync.py")
assets = importlib.util.module_from_spec(spec)
spec.loader.exec_module(assets)


def reply(data, status=206):
    value = BytesIO(data)
    value.status = status
    value.headers = {"Content-Range": "bytes 1-3/11"}
    return value


@patch("time.sleep")
@patch("urllib.request.urlopen")
class AssetTests(unittest.TestCase):
    def test_incomplete_range_and_temporary_failure(self, get, sleep):
        get.side_effect = [reply(b"a"), HTTPError("", 503, "", {}, None), reply(b"abc")]
        self.assertEqual(assets.get_range(1, 3), b"abc")
        self.assertEqual(get.call_count, 3)
        self.assertEqual(sleep.call_count, 2)
        for call in get.call_args_list:
            self.assertEqual(call.kwargs["timeout"], 30)
            self.assertEqual(call.args[0].get_header("Range"), "bytes=1-3")

    def test_terminal_responses(self, get, sleep):
        for result in [reply(b"abc", 200), reply(b"abcd"), HTTPError("", 403, "", {}, None),
                       HTTPError("", 503, "", {"Retry-After": "60"}, None)]:
            get.side_effect = [result]
            with self.assertRaises((ValueError, HTTPError)):
                assets.get_range(1, 3)
        sleep.assert_not_called()

    def test_timeout_exhaustion(self, get, sleep):
        get.side_effect = TimeoutError()
        with self.assertRaises(TimeoutError):
            assets.get_range(1, 3)
        self.assertEqual(get.call_count, 3)
