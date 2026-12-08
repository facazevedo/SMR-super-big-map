"""Write Localization/sbm_<Language>.csv from Code/sbm_localization.lua and translations.py.

Usage: python tools/localization/build_csv.py [--check]
--check compares the files on disk with what would be written and exits 1 on a difference.
"""
import csv
import io
import pathlib
import re
import sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
from translations import TRANSLATIONS  # noqa: E402

PLACEHOLDER = re.compile(r"<([A-Za-z0-9_]+)>")


def lua_messages():
    source = (ROOT / "Code" / "sbm_localization.lua").read_text(encoding="utf-8")
    base = int(re.search(r"L\.BASE_ID\s*=\s*(\d+)", source).group(1))
    languages = re.findall(r'"(\w+)"', re.search(r"L\.LANGUAGES\s*=\s*\{([^}]*)\}", source).group(1))
    messages = {}
    for key, offset, text in re.findall(r'^\s*(\w+)\s*=\s*\{\s*(\d+),\s*"((?:[^"\\]|\\.)*)"\s*\}', source, re.M):
        messages[key] = (base + int(offset), text.replace('\\"', '"'))
    return languages, messages


def render(messages, table):
    out = io.StringIO()
    writer = csv.writer(out, quoting=csv.QUOTE_NONNUMERIC, lineterminator="\n")
    out.write("ID,Text,Translation\n")
    for key, (ident, english) in sorted(messages.items(), key=lambda item: item[1][0]):
        writer.writerow([ident, english, table[key]])
    return out.getvalue()


def problems(languages, messages):
    found = []
    if sorted(languages) != sorted(TRANSLATIONS):
        found.append("languages differ: %s vs %s" % (languages, sorted(TRANSLATIONS)))
    for language, table in TRANSLATIONS.items():
        for key in sorted(set(messages) - set(table)):
            found.append("%s: missing %s" % (language, key))
        for key in sorted(set(table) - set(messages)):
            found.append("%s: unknown %s" % (language, key))
        for key, text in table.items():
            if key not in messages:
                continue
            if not text.strip() or "\n" in text:
                found.append("%s: %s is empty or multi-line" % (language, key))
            if sorted(PLACEHOLDER.findall(text)) != sorted(PLACEHOLDER.findall(messages[key][1])):
                found.append("%s: %s placeholders differ" % (language, key))
    return found


def main():
    check = "--check" in sys.argv[1:]
    languages, messages = lua_messages()
    found = problems(languages, messages)
    if found:
        print("\n".join(found))
        return 1
    folder = ROOT / "Localization"
    folder.mkdir(exist_ok=True)
    stale = []
    for language in languages:
        path = folder / ("sbm_%s.csv" % language)
        text = render(messages, TRANSLATIONS[language]).encode("utf-8")
        if check:
            if not path.exists() or path.read_bytes() != text:
                stale.append(path.name)
        else:
            path.write_bytes(text)
    if stale:
        print("stale: " + ", ".join(stale))
        return 1
    print("%d languages, %d texts%s" % (len(languages), len(messages), " up to date" if check else " written"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
