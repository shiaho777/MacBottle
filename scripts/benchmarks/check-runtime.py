import hashlib
import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest

from gravitymark import repeated, summarize
from mullion_gpu import drawable_waits

ROOT = Path(__file__).resolve().parent
guard = runpy.run_path(str(ROOT / "gravitymark-guard.py"))


class RuntimeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_graphics_apis_and_incomplete_frames(self):
        for level in (11, 12):
            folder = self.root / str(level)
            folder.mkdir()
            api = "d3d" + str(level)
            log = (f"GravityMark 1.89 Direct3D{level} is Ready in 0.2 s\nAPI: Direct3D{level}\n"
                   "ms: Resolution: 1280x720\nms: Antialiasing: Temporal\nms: Asteroids: 200,000\n"
                   "ms: Score: 600\nms: Time: 6.0 s\nms: FPS: 100\nBenchmark Finished\nGravityMark 1.89 Done\n")
            (folder / "GravityMark.log").write_text(log)
            csv = folder / "times.csv"
            csv.write_text("0: 0 0 1\n" + "".join(f"{i}: {i / 100} 0.01 1\n" for i in range(1, 601)))
            stats = summarize(folder, api)
            self.assertEqual(stats["api"], api)
            self.assertEqual(stats["sampleCount"], 600)
            self.assertEqual(stats["afterFiveSeconds"]["sampleCount"], 100)
            with self.assertRaises(ValueError):
                summarize(folder, "d3d11" if level == 12 else "d3d12")
            with self.assertRaises(ValueError):
                repeated([folder, folder], api)
            csv.write_text(csv.read_text().replace("43: ", "44: "))
            with self.assertRaises(ValueError):
                summarize(folder, api)

    def test_present_counters(self):
        first = "MacBottle drawable gate=1 thread=2 frames=128 totalNs=128000000 maxNs=2000000"
        last = "MacBottle drawable gate=1 thread=2 frames=256 totalNs=512000000 maxNs=5000000"
        other = "MacBottle drawable gate=1 thread=7 frames=128 totalNs=64000000 maxNs=1000000"
        stats = drawable_waits("\n".join([first, last, other]))
        self.assertEqual(stats, dict(gate=True, sampledFrames=384, meanMs=1.5, maxMs=5.0))
        for extra in [first, other.replace("gate=1", "gate=0"), "MacBottle drawable malformed"]:
            with self.assertRaises(ValueError):
                drawable_waits(first + "\n" + extra)

    def test_backend_evidence(self):
        for backend, api, graphics, modules in [
                ("mach9-dxmt", "d3d11", "DXMT", ["compatdb.so", "d3d11.dll"]),
                ("mach9-mullion", "d3d12", "Mullion", ["compatdb.so", "d3d12core.dll"]),
                ("dxmt", "d3d12", "Mullion", ["winemetal.so", "d3d12core.dll"])]:
            folder = self.root / backend
            folder.mkdir()
            (self.root / "route.json").write_text(json.dumps(dict(api=api, graphics=graphics)))
            observation = dict(translator="FEX", sampledPID=42, modules=modules, mappedBackends=[graphics])

            def evidence(record):
                (self.root / "observation.json").write_text(json.dumps(record))
                text = "MacBottle trial components=" + "a" * 64
                return guard["runtime_evidence"](self.root, folder, text, backend, api)

            self.assertEqual(evidence(observation)["pid"], 42)
            for change in [dict(sampledPID=-1), dict(sampledPID=None), dict(modules=[]), dict(translator="Rosetta 2"),
                           dict(mappedBackends=["Mullion", "DXMT"])]:
                with self.assertRaises(RuntimeError):
                    evidence(dict(observation, **change))

    def test_matching_pacing_receipt_is_required_before_launch(self):
        root = self.root / "Contents/lib/mullion"
        unix = root / "aarch64-unix"
        windows = root / "aarch64-windows"
        unix.mkdir(parents=True)
        windows.mkdir()
        files = [unix / "winemetal.so", windows / "d3d12core.dll"]
        for file in files:
            file.write_bytes(file.name.encode())
        receipt = "".join(hashlib.sha256(file.read_bytes()).hexdigest() + "\n" for file in files)
        (unix / "macbottle-icb-chunks-v8.sha256").write_text(receipt)
        identity = guard["engine_identity"]
        self.assertEqual(len(identity(self.root)), 2)
        with self.assertRaises(ValueError):
            identity(self.root, paced=True)
        (unix / "macbottle-pacing.sha256").write_text(receipt)
        self.assertEqual(identity(self.root), identity(self.root, paced=True))
        files[1].write_bytes(b"modified")
        with self.assertRaises(ValueError):
            identity(self.root, paced=True)

    def test_pressure_aborts_before_launch(self):
        sample = dict(pressure=1, swapMiB=0, estimatedAvailableMiB=16384, compressorMiB=512, swapouts=0)
        for method in ("guard", "light_guard", "probe_guard"):
            check = guard[method]
            check(sample)
            for bad in [dict(pressure=2), dict(estimatedAvailableMiB=256), dict(swapouts=1)]:
                with self.assertRaises(RuntimeError):
                    check(dict(sample, **bad), sample)

    def test_import_umu_preserves_ambiguity_and_never_overwrites(self):
        source = self.root / "input.csv"
        source.write_text("STORE,CODENAME,UMU_ID,TITLE\n"
                          "egs,ginger,umu-1091500,Game\n"
                          "gog,123,umu-1091500,Conflict A\n"
                          "gog,123,umu-292030,Conflict B\n"
                          "gog,../file,umu-1091500,Invalid\n")
        script = ROOT.parent / "import-umu.py"
        output = self.root / "output.json"
        args = [sys.executable, script, source, output]
        subprocess.run(args, check=True)
        rows = json.loads(output.read_text())["candidates"]
        self.assertEqual([r["ambiguous"] for r in rows], [False, True, True])
        self.assertNotEqual(subprocess.run(args, stderr=subprocess.PIPE).returncode, 0)
        linked = self.root / "linked.json"
        subprocess.run([sys.executable, script, source, linked, "--linked"], check=True)
        products = json.loads(linked.read_text())["products"]
        self.assertEqual(products, {"egs.ginger": "umu-1091500", "steam.1091500": "umu-1091500"})


if __name__ == "__main__":
    unittest.main()
