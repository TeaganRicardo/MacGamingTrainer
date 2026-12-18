"""A stand-in for macOS plutil on real XML plists, enough for add_mac_runner.sh.

It copies the behaviour that matters: `-replace` with an array index as the
last key path component INSERTS at that index (what plutil did on the CI Mac,
turning [/bin/bash, live] into [/bin/bash, new, live]); `-extract ... json`
escapes slashes like NSJSONSerialization; a missing key path fails.
"""
import json
import plistlib
import sys


def fail(message):
    print(message, file=sys.stderr)
    sys.exit(1)


def load(path):
    try:
        with open(path, "rb") as handle:
            return plistlib.load(handle)
    except Exception as error:  # noqa: BLE001 - any parse error is a lint failure
        fail(f"{path}: {error}")


def save(path, value):
    with open(path, "wb") as handle:
        plistlib.dump(value, handle)


def walk(root, parts):
    node = root
    for part in parts:
        if isinstance(node, list) and part.isdigit() and int(part) < len(node):
            node = node[int(part)]
        elif isinstance(node, dict) and part in node:
            node = node[part]
        else:
            return None, False
    return node, True


def typed(kind, raw):
    if kind == "-string":
        return raw
    if kind == "-integer":
        return int(raw)
    if kind == "-bool":
        return raw.lower() in ("yes", "true", "1")
    if kind == "-json":
        return json.loads(raw)
    fail(f"fake plutil: unsupported type {kind}")


def set_value(path, keypath, kind, raw, insert):
    root = load(path)
    parts = keypath.split(".")
    parent, found = walk(root, parts[:-1])
    if not found:
        fail(f"Could not modify plist, error: No value at that key path or invalid key path: {keypath}")
    last, value = parts[-1], typed(kind, raw)
    if isinstance(parent, list):
        if not last.isdigit() or int(last) > len(parent):
            fail(f"Could not modify plist, error: invalid array index in {keypath}")
        # macOS plutil inserts at an array index for -insert AND -replace.
        parent.insert(int(last), value)
    elif isinstance(parent, dict):
        if insert and last in parent:
            fail(f"Could not modify plist, error: Value already exists at key path {keypath}")
        parent[last] = value
    else:
        fail(f"Could not modify plist, error: {keypath} is not in a container")
    save(path, root)


def main(args):
    if args[:1] == ["-lint"]:
        load(args[1])
        print(f"{args[1]}: OK")
    elif args[:1] in (["-replace"], ["-insert"]):
        set_value(args[4], args[1], args[2], args[3], args[0] == "-insert")
    elif args[:1] == ["-extract"]:
        keypath, fmt = args[1], args[2]
        assert args[3:5] == ["-o", "-"], args
        value, found = walk(load(args[5]), keypath.split("."))
        if not found:
            fail(f"Could not extract value, error: No value at that key path or invalid key path: {keypath}")
        if fmt == "raw":
            if isinstance(value, (list, dict)):
                fail(f"Could not extract value, error: {keypath} is not a raw type")
            print(str(value).lower() if isinstance(value, bool) else value)
        elif fmt == "json":
            print(json.dumps(value, separators=(",", ":")).replace("/", "\\/"))
        elif fmt == "xml1":
            sys.stdout.buffer.write(plistlib.dumps(value))
        else:
            fail(f"fake plutil: unsupported format {fmt}")
    elif args[:1] == ["-convert"]:
        assert args[1] == "xml1" and args[2:4] == ["-o", "-"], args
        sys.stdout.buffer.write(plistlib.dumps(load(args[4])))
    else:
        fail(f"fake plutil: unsupported arguments {args}")


main(sys.argv[1:])
