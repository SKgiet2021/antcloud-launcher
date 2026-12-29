#!/usr/bin/env python3
"""Writes ModelCatalogue.swift: what each known AI model takes and gives.

Many services tell only the names of their models. The facts come from the open list at
https://models.dev (MIT licence). Run it now and then:  python3 mac/app/scripts/model-catalogue.py
"""
import collections, json, pathlib, re, urllib.request

MAKERS = {"openai", "anthropic", "google", "xai", "mistral", "deepseek", "alibaba", "moonshotai", "zai", "minimax", "groq", "elevenlabs"}
LETTER = {"text": "t", "image": "i", "audio": "a", "video": "v", "pdf": "p"}
OUT = pathlib.Path(__file__).resolve().parent.parent / "Sources/VegaKit/ModelCatalogue.swift"


def plain(name):
    """The same rule as ModelCatalogue.plain in Swift."""
    return re.sub(r":[a-z0-9.\-]+$", "", name.lower().split("/")[-1])


def main():
    ask = urllib.request.Request("https://models.dev/api.json", headers={"User-Agent": "curl/8"})
    with urllib.request.urlopen(ask, timeout=60) as answer:
        services = json.load(answer)
    said = collections.defaultdict(list)
    for service, about in services.items():
        for name, model in about["models"].items():
            sorts = model.get("modalities") or {}
            takes, gives = ("".join(sorted(LETTER.get(s, "") for s in sorts.get(k) or [])) for k in ("input", "output"))
            name = plain(name)
            if gives and re.fullmatch(r"[a-z0-9._+\-]+", name):
                said[name].append((service in MAKERS, takes + ">" + gives))
    # The maker of a model knows best. Without its word, most services decide.
    groups = collections.defaultdict(list)
    for name, all_said in said.items():
        words = [w for maker, w in all_said if maker] or [w for _, w in all_said]
        groups[sorted(collections.Counter(words).items(), key=lambda p: (-p[1], p[0]))[0][0]].append(name)
    lines = ["// Written by mac/app/scripts/model-catalogue.py from https://models.dev (MIT licence). Don't edit by hand.",
             "", "extension ModelCatalogue {",
             "    /// What a model takes, \">\", what it gives: t text, i pictures, a sound, v video, p PDF files. Then the names.",
             "    static let known: [(String, String)] = ["]
    for sort, names in sorted(groups.items(), key=lambda p: (-len(p[1]), p[0])):
        lines.append(f'        ("{sort}", "{" ".join(sorted(names))}"),')
    lines += ["    ]", "}", ""]
    OUT.write_text("\n".join(lines))
    print(f"{sum(map(len, groups.values()))} models in {len(groups)} groups, {OUT.stat().st_size // 1024} KB")


main()
