"""Check Settings manifest and lockfile parity before attaching release assets."""
import argparse
import re
import tomllib
from pathlib import Path


def versions(root: Path) -> dict[str, str]:
    def yaml_version(relative: str) -> str:
        data = (root / relative).read_text(encoding="utf-8")
        match = re.search(r"^version:\s*(\d+\.\d+\.\d+)(?:\+\d+)?\s*$", data, re.M)
        if not match:
            raise ValueError(f"Missing version in {relative}")
        return match[1]

    app = "flutter_app/pubspec.yaml"
    core = "packages/maprisma_manager_core/pubspec.yaml"
    result = {app: yaml_version(app), core: yaml_version(core)}
    lock = (root / "flutter_app/pubspec.lock").read_text(encoding="utf-8")
    match = re.search(r'^  maprisma_manager_core:\n(?:^    .*\n)*?^    version: "([^"]+)"', lock, re.M)
    if not match:
        raise ValueError("Missing Settings core lock entry")
    result["flutter_app/pubspec.lock"] = match[1].split("+", 1)[0]
    packages = tomllib.loads((root / "bar/Cargo.lock").read_text(encoding="utf-8"))["package"]
    for member in ("applet", "tray"):
        path = f"bar/{member}/Cargo.toml"
        crate = tomllib.loads((root / path).read_text(encoding="utf-8"))["package"]
        result[path] = crate["version"]
        entry, = [pkg for pkg in packages if pkg["name"] == crate["name"] and "source" not in pkg]
        result[f"bar/Cargo.lock ({member})"] = entry["version"]
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", required=True)
    tag = parser.parse_args().tag
    found = versions(Path(__file__).resolve().parents[1])
    for name, value in found.items():
        print(f"{name} = {value}")
    if not all(f"v{value}" == tag for value in found.values()):
        raise SystemExit("Tag and manifests must agree before release")
