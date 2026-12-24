# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
"""Test the runner selection and failure handling without requiring Apple SDKs."""
from pathlib import Path
import json
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import patch

helper = runpy.run_path(str(Path(__file__).with_name("glide-simulator.py")))
runtime = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"
prefix = "com.apple.CoreSimulator.SimDeviceType."
devices = {runtime: [
    {"deviceTypeIdentifier":prefix+"iPhone-17", "isAvailable":True},
    {"deviceTypeIdentifier":prefix+"iPad-A16", "isAvailable":True},
]}
udid = "12345678-4242-4343-4444-123456789012"
evidence = ("glide-vision-check[1164:22d0] [com.apple.TextRecognition:General] "
            "E5RT Error: e5rt_e5_compiler_compile call failed (Code: 11)")


class RunnerTests(unittest.TestCase):
    def test_log_is_scoped(self):
        classify = helper["e5rt_failure"]
        self.assertTrue(classify(evidence,1164))
        self.assertFalse(classify(evidence,116))
        self.assertFalse(classify(evidence.replace("11)", "12)"),1164))
        self.assertFalse(classify(evidence.replace("TextRecognition","Other"),1164))
        self.assertFalse(classify("Foundation._GenericObjCError.nilError",1164))

    def test_only_available_ipads(self):
        pick = helper["choose_ipad"]
        self.assertEqual(pick(devices),(prefix+"iPad-A16",runtime))
        for catalog in [{}, {runtime:devices[runtime][:1]},
                        {runtime:[dict(devices[runtime][1],isAvailable=False)]},
                        {runtime.replace("iOS","tvOS"):devices[runtime]}]:
            with self.assertRaises(RuntimeError):
                pick(catalog)

    def test_missing_or_failed_results_cannot_pass(self):
        for code, text in [(0,""),(0,"[test-glide] all three accurate OCR checks passed"),
                           (1,""),(133,"")]:
            with self.subTest(code=code, text=text), tempfile.TemporaryDirectory() as directory:
                with patch.object(subprocess,"check_output",side_effect=[json.dumps({"devices":devices}),"SDK",udid]), \
                     patch.object(subprocess,"run",return_value=subprocess.CompletedProcess([],code,stdout=text)) as run:
                    with self.assertRaises((RuntimeError,subprocess.CalledProcessError)):
                        helper["verify"](Path(directory))
                    self.assertEqual(run.call_args_list[-2].args[0],["xcrun","simctl","shutdown",udid])
                    self.assertEqual(run.call_args_list[-1].args[0],["xcrun","simctl","delete",udid])


if __name__ == "__main__":
    unittest.main()
