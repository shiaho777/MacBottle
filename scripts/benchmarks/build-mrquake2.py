import argparse
from pathlib import Path
import re
import shutil
import subprocess

from quake2 import digest, PAK


COMMIT = "3fa1615edea11bfb04358c3375e381bc5c3c4d64"
HERE = Path(__file__).resolve().parent


def build(pak, compiler, output):
    if digest(pak) != PAK or not compiler.is_file():
        raise ValueError("Expected the Quake II 3.14 demo pak0.pak and a Windows x64 d3dcompiler_47.dll")
    output.mkdir(mode=0o700)
    archive = output / "source.tar.gz"
    with archive.open("xb") as stream:
        subprocess.run(["gh", "api", "repos/glampert/mr-quake2/tarball/" + COMMIT], stdout=stream, check=True)
    subprocess.run(["tar", "-xzf", archive, "--strip-components=1"], cwd=output, check=True)
    for patch in (HERE / "mrquake2.patch", HERE / "mrquake2-phases.patch"):
        for name in re.findall(r"^--- a/(.+)$", patch.read_text(), re.M):
            path = output / name
            path.write_bytes(path.read_bytes().replace(b"\r\n", b"\n"))
        subprocess.run(["patch", "-F0", "-p1", "-i", patch], cwd=output, check=True)
    shutil.copyfile(HERE / "mrquake2-phases.hpp", output / "src/mrquake2-phases.hpp")
    (output / "src/pix.h").write_text(
        "#pragma once\n#define PIXBeginEvent(...) ((void)0)\n#define PIXEndEvent(...) ((void)0)\n")
    for project in (output / "vs2017").rglob("*.vcxproj"):
        if project.stem in ("MrQuake2", "RendererD3D12"):
            sources = re.findall(r'<ClCompile Include="([^"]+)"', project.read_text())
            files = [(project.parent / name.replace("\\", "/")).resolve().relative_to(output)
                     for name in sources if "profiler.cpp" not in name]
            (output / (project.stem + ".txt")).write_text("".join(f"{name}\n" for name in files))
    game = output / "bin"
    (game / "baseq2").mkdir(parents=True, exist_ok=True)
    shutil.copyfile(pak, game / "baseq2/pak0.pak")
    shutil.copyfile(compiler, game / "d3dcompiler_47.dll")
    shutil.copytree(output / "src/renderers/shaders", game / "src/renderers/shaders")
    subprocess.run(["make", "-j1", "-f", HERE / "mrquake2.mk"], cwd=output, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Build the instrumented MrQuake2 D3D12 replay using LLVM-MinGW")
    for arg in ("pak", "compiler", "output"):
        parser.add_argument(arg, type=lambda x: Path(x).resolve())
    args = parser.parse_args()
    build(args.pak, args.compiler, args.output)
