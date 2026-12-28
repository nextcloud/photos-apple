#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
# SPDX-License-Identifier: MIT
"""Checks the translations of Xcode string catalogs.

    scripts/xcstrings-translations.py <language> [<catalog.xcstrings> …]     (default: every catalog of the repository)

Fails when a translation does not have the same placeholders as the English text (the app would show garbage, or crash),
or is empty. Texts without a translation are only counted: the app shows them in English.
"""
import json
import re
import subprocess
import sys

PLACEHOLDER = re.compile(
    r"%(?:\d+\$)?(?:#@\w+@|arg|[-+0#]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j)?[@dDuUxXoOfFeEgGcCsSaApi%])|\$\{\w+\}"
)


def texts(node, path=()):
    """Every text of a localization with its place: plural forms, substitutions and lists of phrases included."""
    if "stringUnit" in node:
        yield path, node["stringUnit"]["value"]
    for index, value in enumerate(node.get("stringSet", {}).get("values", [])):
        yield path + (index,), value
    for kind, cases in node.get("variations", {}).items():
        for case, sub in cases.items():
            yield from texts(sub, path + (kind, case))
    for name, sub in node.get("substitutions", {}).items():
        yield from texts(sub, path + (name,))


def placeholders(text):
    """The placeholders with their positions, so that a translation may only change their order by naming it."""
    found, position = [], 0
    for item in PLACEHOLDER.findall(text):
        if item == "%%":
            continue
        if not re.match(r"%\d+\$|\$\{|%#@|%arg", item):
            position += 1
            item = f"%{position}${item[1:]}"
        found.append(item)
    return sorted(found)


def check(path, language):
    with open(path, encoding="utf-8") as file:
        strings = json.load(file)["strings"]
    problems, missing = [], 0
    for key, entry in strings.items():
        localizations = entry.get("localizations", {})
        if entry.get("shouldTranslate") is False or not key.strip():
            continue
        if language not in localizations:
            missing += 1
            continue
        english = dict(texts(localizations.get("en", {"stringUnit": {"value": key}})))
        for place, text in texts(localizations[language]):
            # A language may have plural forms English has not; "other" is always there.
            source = english.get(place, english.get(place[:-1] + ("other",)))
            if not text.strip():
                problems.append(f"{path}: {key!r} is empty")
            elif source is None or placeholders(text) != placeholders(source):
                problems.append(f"{path}: {source or key!r} -> {text!r}")
    return problems, missing


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    language = sys.argv[1]
    catalogs = sys.argv[2:] or subprocess.check_output(["git", "ls-files", "*.xcstrings"], text=True).split()
    failed = False
    for path in catalogs:
        problems, missing = check(path, language)
        for problem in problems:
            print(f"placeholders differ: {problem}")
        if missing:
            print(f"{path}: {missing} texts without {language}")
        failed = failed or bool(problems)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
