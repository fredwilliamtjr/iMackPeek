#!/usr/bin/env python3
"""Disposable Safari bookmark experiment; never changes Chrome or sync settings."""

import argparse
import copy
import hashlib
import json
import os
from pathlib import Path
import plistlib
import tempfile
import uuid


def identifier():
    return str(uuid.uuid4()).upper()


def folder(title, children=None):
    return {"WebBookmarkType": "WebBookmarkTypeList", "WebBookmarkUUID": identifier(),
            "Title": title, "Children": children or []}


def leaf(title, url):
    return {"WebBookmarkType": "WebBookmarkTypeLeaf", "WebBookmarkUUID": identifier(),
            "URIDictionary": {"title": title}, "URLString": url}


def walk(node):
    yield node
    for child in node.get("Children", []):
        yield from walk(child)


def prune_test(node, test_uuid):
    value = copy.deepcopy(node)
    # Safari updates server state and fetched previews independently of our
    # test. Root/history UUIDs were also regenerated on a normal relaunch.
    # Keep actual bookmark/folder UUIDs, titles, URLs and ordering in the guard.
    for key in ("Sync", "ReadingListNonSync", "featureText", "hasFetchedFeatureText"):
        value.pop(key, None)
    if "WebBookmarkFileVersion" in value or value.get("WebBookmarkType") == "WebBookmarkTypeProxy":
        value.pop("WebBookmarkUUID", None)
    if "Children" in value:
        value["Children"] = [prune_test(c, test_uuid) for c in value["Children"]
                             if c.get("WebBookmarkUUID") != test_uuid]
    return value


def semantic_hash(tree):
    return hashlib.sha256(plistlib.dumps(tree, sort_keys=True)).hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["status", "add", "update", "delete-one", "sample-chrome", "cleanup"])
    parser.add_argument("run_dir", type=Path)
    args = parser.parse_args()
    state_path = args.run_dir / "run.json"
    state = json.loads(state_path.read_text())
    path = Path(state["bookmark_file"])
    before = path.read_bytes()
    tree = plistlib.loads(before)
    test_uuid = state.get("test_uuid")
    test = next((n for n in walk(tree) if test_uuid and n.get("WebBookmarkUUID") == test_uuid), None)
    bar = next(n for n in tree["Children"] if n.get("Title") == "BookmarksBar")
    baseline = plistlib.loads((args.run_dir / "baseline-Bookmarks.plist").read_bytes())

    if args.action == "add":
        if test is not None:
            raise RuntimeError("Test folder already exists; refusing to duplicate it")
        test = folder(state["test_folder"], [
            leaf("iMackPeek Teste A", "https://example.com/imackpeek-probe-a"),
            folder("Pasta interna", [leaf("iMackPeek Teste B", "https://example.org/imackpeek-probe-b")]),
        ])
        test_uuid = state["test_uuid"] = test["WebBookmarkUUID"]
        bar.setdefault("Children", []).append(test)
        state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2))
    elif args.action == "update":
        if test is None:
            raise RuntimeError("Test folder is missing")
        first = next(n for n in walk(test) if n.get("URLString", "").endswith("imackpeek-probe-a"))
        first["URIDictionary"]["title"] = "iMackPeek Teste A — editado"
        first["URLString"] = "https://example.com/imackpeek-probe-a-updated"
        inner = next(n for n in test["Children"] if n.get("WebBookmarkType") == "WebBookmarkTypeList")
        test["Children"].remove(first)
        inner["Children"].append(first)
    elif args.action == "delete-one":
        if test is None:
            raise RuntimeError("Test folder is missing")
        for node in walk(test):
            if "Children" in node:
                node["Children"] = [c for c in node["Children"]
                                     if not c.get("URLString", "").endswith("imackpeek-probe-b")]
    elif args.action == "sample-chrome":
        if test is None:
            raise RuntimeError("Test folder is missing")
        chrome = Path.home() / "Library/Application Support/Google/Chrome/Default"
        samples = []
        seen = set()
        inputs = {}
        def collect(node):
            url = node.get("url", "")
            if url.startswith(("http://", "https://")) and url not in seen:
                seen.add(url)
                if len(samples) < 5:
                    samples.append(leaf(node.get("name", "Favorito Chrome"), url))
            for child in node.get("children", []):
                collect(child)
        for filename in ("AccountBookmarks", "Bookmarks"):
            source = chrome / filename
            if source.exists():
                original = source.read_bytes()
                inputs[filename] = hashlib.sha256(original).hexdigest()
                for root in json.loads(original).get("roots", {}).values():
                    collect(root)
        if not samples:
            raise RuntimeError("No Chrome bookmarks found")
        if any(n.get("Title") == "Chrome — amostra real" for n in test["Children"]):
            raise RuntimeError("Chrome sample already exists")
        test["Children"].append(folder("Chrome — amostra real", samples))
        state["chrome_sources_sha256"] = inputs
        state["chrome_sample_count"] = len(samples)
        state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2))
    elif args.action == "cleanup":
        for node in walk(tree):
            if "Children" in node:
                node["Children"] = [c for c in node["Children"] if c.get("WebBookmarkUUID") != test_uuid]
        test = None

    outside_unchanged = (semantic_hash(prune_test(tree, test_uuid)) ==
                         semantic_hash(prune_test(baseline, test_uuid)))
    if args.action != "status":
        if not outside_unchanged:
            raise RuntimeError("Bookmarks outside the disposable folder changed; refusing to write")
        if path.read_bytes() != before:
            raise RuntimeError("Safari changed the file during preparation; refusing to overwrite")
        output = plistlib.dumps(tree, fmt=plistlib.FMT_BINARY, sort_keys=False)
        fd, temp_name = tempfile.mkstemp(prefix=".imackpeek-probe-", dir=path.parent)
        try:
            os.fchmod(fd, path.stat().st_mode & 0o777)
            with os.fdopen(fd, "wb") as handle:
                handle.write(output)
                handle.flush()
                os.fsync(handle.fileno())
            if path.read_bytes() != before:
                raise RuntimeError("Safari changed the file before commit; refusing to overwrite")
            os.replace(temp_name, path)
        finally:
            if os.path.exists(temp_name):
                os.unlink(temp_name)

    result = {
        "action": args.action,
        "test_present": test is not None,
        "test_uuid": test_uuid,
        "outside_test_matches_baseline": outside_unchanged,
        "root_containers": [{"title": n.get("Title"), "children": len(n.get("Children", []))}
                            for n in tree.get("Children", [])],
        "test_nodes": [{"type": n.get("WebBookmarkType"),
                        "title": ("[real Chrome bookmark]" if n.get("URLString") and
                                  "imackpeek-probe" not in n["URLString"] else
                                  n.get("Title") or n.get("URIDictionary", {}).get("title")),
                        "url": ("[redacted]" if n.get("URLString") and
                                "imackpeek-probe" not in n["URLString"] else n.get("URLString")),
                        "uuid": n.get("WebBookmarkUUID"),
                        "has_sync_metadata": bool(n.get("Sync"))}
                       for n in walk(test)] if test else [],
    }
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
