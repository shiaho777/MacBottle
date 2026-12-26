import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess


CHANGES = {
    672: ("996f988c6873bf9fce6c5ebabf9bfacad3345f6e", "pipeline replay deduplication", "d3d12"),
    674: ("4085f9f6a38d55139d1c14a4f97beb7a3ebf3df8", "bounded shader parse cache", "d3d12"),
    676: ("c7cb5dc0bece23ffeb6d053991d3d69ba715e00b", "texture pool recovery", "d3d11"),
    677: ("dd939f0838a98e9ea26b64af7158be6bffd0b710", "drawable wait timing", "d3d12"),
    688: ("b18e039e8bdc7822ce7c5e3b16b9a011629a9543", "Present fence gate", "d3d12"),
    694: ("b3f0cfac0a4de69d44e90cba58bdb2fc9b3f60ae", "allocation ownership", "both"),
    703: ("dcbc15ac0d75db7688209a80918cf4c11544849b", "shared reads and texture uploads", "d3d11"),
    712: ("599cb15497162803ef54419cbaf8c33ba226b0e5", "recent draw cache", "d3d11"),
    718: ("3e45f3fd2792d8960f44b6adcd997ff4dfaec2e3", "bounded cache drain", "both"),
    722: ("7003009126e2acc0001671a821035bd2b2435095", "attachment mask budget", "d3d12"),
}


def ancestry(root, commit, head, shallow):
    result = subprocess.run(["git", "-C", root, "merge-base", "--is-ancestor", commit, head],
                            env=dict(os.environ, GIT_NO_LAZY_FETCH="1"),
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if result.returncode == 0:
        return "ancestor"
    if result.returncode == 1 and not shallow:
        return "not-ancestor"
    return "unknown"


def inspect(root):
    def git(*args):
        return subprocess.check_output(["git", "-C", root, *args], text=True).strip()

    if Path(git("rev-parse", "--show-toplevel")).resolve() != root.resolve():
        raise ValueError("Expected a Mullion Git checkout, not a source directory inside another repository")
    head = git("rev-parse", "HEAD")
    shallow = git("rev-parse", "--is-shallow-repository") == "true"
    return dict(head=head, shallow=shallow, modified=bool(git("status", "--porcelain")),
                changes=[dict(pr=pr, topic=topic, api=api, revision=commit,
                              history=ancestry(root, commit, head, shallow))
                         for pr, (commit, topic, api) in CHANGES.items()])


def bundle(app):
    root = app / "Contents"
    files = ["MacOS/wine", "lib/wine/aarch64-windows/libarm64ecfex.dll",
             "lib/mullion/aarch64-unix/winemetal.so"]
    files.extend("lib/mullion/aarch64-windows/" + dll + ".dll"
                 for dll in ("d3d11", "dxgi", "d3d12", "d3d12core"))
    optional = ("original.so", "macbottle-icb-chunks-v8.sha256", "macbottle-pacing.sha256")
    files.extend("lib/mullion/aarch64-unix/" + name for name in optional
                 if (root / "lib/mullion/aarch64-unix" / name).is_file())
    return {name: hashlib.sha256((root / name).read_bytes()).hexdigest() for name in files}


def main():
    parser = argparse.ArgumentParser(description="Report source ancestry separately from local bundle fingerprints")
    parser.add_argument("sources", type=Path, nargs="+")
    parser.add_argument("--app", type=Path, action="append", default=[])
    args = parser.parse_args()
    sources = [inspect(path) for path in args.sources]
    builds = [bundle(path) for path in args.app]
    result = dict(sources=sources, bundles=builds, sourceToBundleVerified=False)
    if len(builds) == 2:
        result["changedComponents"] = sorted(name for name in builds[0].keys() | builds[1].keys()
                                             if builds[0].get(name) != builds[1].get(name))
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
