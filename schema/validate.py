#!/usr/bin/env python3
"""Check a package folder (recording, with or without marks, guide or meeting) against package-v1.schema.json.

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
        kind = manifest.get("kind", "recording") if isinstance(manifest, dict) else None
        guide, meeting = kind == "guide", kind == "meeting"
        optional = [n for n in (["progress"] if guide else ["frames"] if meeting else ["marks", "progress"]) if (pkg / f"{n}.json").exists()]
        names = (["guide"] if guide else ["transcript"] if meeting else RECORDING_FILES) + optional
        doc = {"manifest": manifest, **{name: json.loads((pkg / f"{name}.json").read_text()) for name in names}}
    except (OSError, ValueError) as e:
        return [str(e)]
    errors = validate(doc)
    if errors:
        return errors
    if guide:
        return check_guide(pkg, doc)
    return check_redactions(manifest) + (check_meeting(pkg, doc) if meeting else check_recording(pkg, doc))


def check_redactions(manifest) -> list[str]:
    """047: one entry per type, in the schema's order; the schema can't say either."""
    order = SCHEMA["$defs"]["redactions"]["items"]["properties"]["type"]["enum"]
    types = [r["type"] for r in manifest.get("redactions", [])]
    errors = [f"redactions lists {t} {types.count(t)} times" for t in order if types.count(t) > 1]
    if types != sorted(types, key=order.index):
        errors.append(f"redactions are not in the order {', '.join(order)}")
    return errors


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
    marks = doc.get("marks", [])
    if m["counts"].get("marks", 0) != len(marks):
        errors.append(f"counts.marks is {m['counts'].get('marks', 0)}, package has {len(marks)}")
    if [k["t"] for k in marks] != sorted(k["t"] for k in marks):
        errors.append("marks are not in time order")
    clicks = {(c["t"], c["x"], c["y"]) for c in doc["clicks"]}
    errors += [f"mark {k['n']}: its click isn't in clicks.json" for k in marks
               if k["type"] == "click" and (k["t"], k["point"]["x"], k["point"]["y"]) not in clicks]
    size = m["capture"]["frameSize"]
    if max(size["width"], size["height"]) > 1280:
        errors.append("frameSize long side is over 1280")
    return errors + check_marks(pkg, marks, doc)


def check_meeting(pkg: Path, doc) -> list[str]:
    m = doc["manifest"]
    shared = m["capture"]["mode"] != "none"
    errors = [f"{name} must not be in a meeting" for name in ["clicks.json", "cursor.json", "marks.json", "guide.json", "progress.json"]
              if (pkg / name).exists()]
    media, other = ("video.mp4", "audio.m4a") if shared else ("audio.m4a", "video.mp4")
    if not (pkg / media).is_file():
        errors.append(f"{media} is missing")
    if (pkg / other).exists():
        errors.append(f"{other} must not be in a meeting with capture.mode {m['capture']['mode']}")
    if not shared and (pkg / "frames").exists():
        errors.append("frames must not be in an Audio only meeting")
    frames = doc.get("frames", [])
    errors += [f"{f['file']} is missing" for f in frames if not (pkg / f["file"]).is_file()]
    errors += [f"{f['file']}: reason is {f['reason']}, a meeting has interval (first frame only) or scene"
               for i, f in enumerate(frames) if f["reason"] not in (["interval", "scene"] if i == 0 else ["scene"])]
    words = sum(len(s["text"].split()) for s in doc["transcript"])
    for key, actual in [("frames", len(frames)), ("clicks", 0), ("words", words)]:
        if m["counts"][key] != actual:
            errors.append(f"counts.{key} is {m['counts'][key]}, package has {actual}")
    if shared and max(m["capture"]["frameSize"].values()) > 1280:
        errors.append("frameSize long side is over 1280")
    if "speakers" in m:
        ids = [s["id"] for s in m["speakers"]]
        errors += [f"speaker {i} is listed twice" for i in sorted(set(ids)) if ids.count(i) > 1]
        errors += [f"transcript speaker {s} isn't in manifest.speakers" for s in sorted({t.get("speaker") for t in doc["transcript"]} - {None, "me", "others"} - set(ids))]
    return errors


def check_guide(pkg: Path, doc) -> list[str]:
    errors = [f"{name} must not be in a guide" for name in ["video.mp4", "frames"] + [f"{n}.json" for n in RECORDING_FILES]
              if (pkg / name).exists()]
    target, marks = doc["guide"]["target"], doc["guide"]["marks"]
    if max(target["stillSize"].values()) > 1280:
        errors.append("stillSize long side is over 1280")
    return errors + check_marks(pkg, marks, doc)


def check_marks(pkg: Path, marks, doc) -> list[str]:
    """Numbering, stills, strokes and progress of a recording's or guide's marks."""
    errors = []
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
    errors += [f"progress.json names mark {k}, which the package doesn't have"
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
