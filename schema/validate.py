#!/usr/bin/env python3
"""Check a recording package folder against package-v1.schema.json.

Usage: python3 schema/validate.py <package-dir> [<package-dir> ...]
Needs: pip install jsonschema
"""
import json
import sys
from pathlib import Path

from jsonschema import Draft202012Validator

SCHEMA = json.loads((Path(__file__).parent / "package-v1.schema.json").read_text())
FILES = ["manifest", "transcript", "clicks", "cursor", "frames"]


def check(pkg: Path) -> list[str]:
    try:
        doc = {name: json.loads((pkg / f"{name}.json").read_text()) for name in FILES}
    except (OSError, ValueError) as e:
        return [str(e)]
    validator = Draft202012Validator(SCHEMA, format_checker=Draft202012Validator.FORMAT_CHECKER)
    errors = [f"{'/'.join(map(str, e.absolute_path))}: {e.message}" for e in validator.iter_errors(doc)]
    if errors:
        return errors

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
