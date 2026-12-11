#!/usr/bin/env python3
"""Check a package folder (recording or guide) against package-v1.schema.json.

Usage: python3 schema/validate.py <package-dir> [<package-dir> ...]
Needs: pip install jsonschema
"""
import json
import sys
from pathlib import Path

from jsonschema import Draft202012Validator

SCHEMA = json.loads((Path(__file__).parent / "package-v1.schema.json").read_text())
RECORDING_FILES = ["transcript", "clicks", "cursor", "frames"]


def validate(doc, schema=SCHEMA) -> list[str]:
    validator = Draft202012Validator(schema, format_checker=Draft202012Validator.FORMAT_CHECKER)
    return [f"{'/'.join(map(str, e.absolute_path))}: {e.message}" for e in validator.iter_errors(doc)]


def check(pkg: Path) -> list[str]:
    try:
        manifest = json.loads((pkg / "manifest.json").read_text())
        guide = isinstance(manifest, dict) and manifest.get("kind") == "guide"
        names = ["guide"] + (["progress"] if (pkg / "progress.json").exists() else []) if guide else RECORDING_FILES
        doc = {"manifest": manifest, **{name: json.loads((pkg / f"{name}.json").read_text()) for name in names}}
    except (OSError, ValueError) as e:
        return [str(e)]
    errors = validate(doc)
    if errors:
        return errors
    return check_guide(pkg, doc) if guide else check_recording(pkg, doc)


def check_recording(pkg: Path, doc) -> list[str]:
    errors = []
    m = doc["manifest"]
    if not (pkg / "video.mp4").is_file():
        errors.append("video.mp4 is missing")
    errors += [f"{f['file']} is missing" for f in doc["frames"] if not (pkg / f["file"]).is_file()]
    words = sum(len(s["text"].split()) for s in doc["transcript"])
    for key, actual in [("frames", len(doc["frames"])), ("clicks", len(doc["clicks"])), ("words", words)]:
        if m["counts"][key] != actual:
            errors.append(f"counts.{key} is {m['counts'][key]}, package has {actual}")
    size = m["capture"]["frameSize"]
    if max(size["width"], size["height"]) > 1280:
        errors.append("frameSize long side is over 1280")
    return errors


def check_guide(pkg: Path, doc) -> list[str]:
    errors = [f"{name} must not be in a guide" for name in ["video.mp4", "frames"] + [f"{n}.json" for n in RECORDING_FILES]
              if (pkg / name).exists()]
    target, marks = doc["guide"]["target"], doc["guide"]["marks"]
    if max(target["stillSize"].values()) > 1280:
        errors.append("stillSize long side is over 1280")
    if [m["n"] for m in marks] != list(range(1, len(marks) + 1)):
        errors.append("marks are not numbered 1, 2, 3... in order")
    for m in marks:
        n = m["n"]
        if m["still"] != f"stills/{n}.jpg":
            errors.append(f"mark {n}: still is {m['still']}, expected stills/{n}.jpg")
        elif not (pkg / m["still"]).is_file():
            errors.append(f"{m['still']} is missing")
        if m["type"] != "drawing":
            continue
        if m["path"] != f"strokes/{n}.json":
            errors.append(f"mark {n}: path is {m['path']}, expected strokes/{n}.json")
            continue
        try:
            strokes = json.loads((pkg / m["path"]).read_text())
        except (OSError, ValueError) as e:
            errors.append(str(e))
            continue
        errors += [f"{m['path']}: {e}" for e in validate(strokes, {**SCHEMA["$defs"]["strokes"], "$defs": SCHEMA["$defs"]})]
    numbers = {str(m["n"]) for m in marks}
    errors += [f"progress.json names mark {k}, which the guide doesn't have"
               for k in doc.get("progress", {"marks": {}})["marks"] if k not in numbers]
    return errors


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    failed = False
    for arg in sys.argv[1:]:
        errors = check(Path(arg))
        print(f"{arg}: {'ok' if not errors else 'FAILED'}")
        for e in errors:
            print(f"  {e}")
        failed |= bool(errors)
    sys.exit(1 if failed else 0)
