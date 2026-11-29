#!/usr/bin/env python3
"""Edits a charter file (the insideman's standing instructions) under a lock, so that two writers never lose an entry.

    charter.py add <path> <scope> <text> [<by>]   prints the new entry as JSON
    charter.py forget <id> <path>...              prints the path it was deleted from, or nothing

notes_mcp.py imports add(); the mod runs the command line for /insideman remember and /insideman forget. Every change
reads, edits and replaces the file while holding an flock on <path>.lock. Standard library only.
"""
import fcntl
import json
import os
import sys
import tempfile
import time


def _read(path):
    try:
        with open(path, encoding="utf-8") as f:
            entries = json.load(f)
    except FileNotFoundError:
        return []
    if not isinstance(entries, list):
        raise ValueError(f"{path} is not a list of entries; left as it is")
    return entries


def _write(path, entries):
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(entries, f, ensure_ascii=False, indent=1)
        f.write("\n")
    os.replace(tmp, path)


class _Locked:
    def __init__(self, path):
        self.path = path

    def __enter__(self):
        os.makedirs(os.path.dirname(self.path), exist_ok=True)
        self.lock = open(self.path + ".lock", "a")
        fcntl.flock(self.lock, fcntl.LOCK_EX)
        return self

    def __exit__(self, *_):
        self.lock.close()


def add(path, scope, text, by=None):
    """Appends an entry with the next id of its scope (g1, p2, s3, ...) and returns it. A file that does not parse is
    left alone (ValueError): it may be another writer's, and replacing it would drop what it holds."""
    with _Locked(path):
        entries = _read(path)
        ids = [str(e.get("id", "")) for e in entries if isinstance(e, dict)]
        n = 1 + max([0] + [int(i[1:]) for i in ids if i[1:].isdigit()])
        entry = {"id": f"{scope[0]}{n}", "scope": scope, "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                 "text": text.strip()}
        if by:
            entry["by"] = by
        entries.append(entry)
        _write(path, entries)
        return entry


def forget(entry_id, paths):
    """Deletes the entry with this id from the first file that holds it; returns that path, or None."""
    for path in paths:
        with _Locked(path):
            entries = _read(path)
            kept = [e for e in entries if not (isinstance(e, dict) and e.get("id") == entry_id)]
            if len(kept) != len(entries):
                _write(path, kept)
                return path
    return None


def main(argv):
    if len(argv) >= 4 and argv[0] == "add":
        print(json.dumps(add(argv[1], argv[2], argv[3], argv[4] if len(argv) > 4 else None), ensure_ascii=False))
        return 0
    if len(argv) >= 3 and argv[0] == "forget":
        print(forget(argv[1], argv[2:]) or "")
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, ValueError) as e:
        print(f"charter: {e}", file=sys.stderr)
        sys.exit(1)
