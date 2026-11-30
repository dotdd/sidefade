from collections import Counter
import json
from pathlib import Path
import re
import subprocess
import sys


root = Path(__file__).resolve().parent.parent
resources = root / "Resources/Localizations"
aliases = dict(line.split() for line in (root / "Resources/locale-aliases.txt").read_text().splitlines())
system_languages = set("""
ar ca zh-Hans zh-Hant-HK zh-Hant-TW hr cs da nl en-AU en-CA en-IN en-IE en-NZ en-SG en-ZA en-GB en-US
fi fr-CA fr-FR de-DE el he hi hu id it ja ko ms nb pl pt-BR pt-PT ro ru sk sl es-419 es-MX es-ES es-US
sv th tr uk vi
""".split())
key_pattern = re.compile(r'L10n\.text\("([^"\\]+)"')
slot_pattern = re.compile(r"%(?:[1-9]\d*\$)?@")
expected_keys = {key for source in (root / "Sources").rglob("*.swift")
                 for key in key_pattern.findall(source.read_text())}


def catalogs(directory):
    result = {}
    for path in directory.glob("*.lproj/Localizable.strings"):
        table = json.loads(subprocess.check_output(["/usr/bin/plutil", "-convert", "json", "-o", "-", str(path)]))
        missing = expected_keys - table.keys()
        stale = table.keys() - expected_keys
        if missing or stale:
            raise SystemExit(f"{path} has missing keys {sorted(missing)} and unused keys {sorted(stale)}")
        for key, value in table.items():
            expected = Counter(slot_pattern.findall(key))
            if (not isinstance(value, str) or not value.strip()
                    or Counter(slot_pattern.findall(value)) != expected
                    or (expected and "%" in slot_pattern.sub("", value))):
                raise SystemExit(f"{path} has an invalid translation for {key!r}")
        result[path.parent.stem] = table
    return result


tables = catalogs(resources)
for locale, source in aliases.items():
    if locale in tables or source not in tables:
        raise SystemExit(f"Invalid locale alias {locale} → {source}")
    tables[locale] = tables[source]

if system_languages - tables.keys():
    raise SystemExit(f"Missing system languages {sorted(system_languages - tables.keys())}")

if len(sys.argv) > 1:
    packaged = catalogs(Path(sys.argv[1]) / "Contents/Resources")
    if packaged != tables:
        raise SystemExit("The packaged app's language catalogs do not match the source catalogs.")

print(f"{len(system_languages)} macOS system language options, {len(expected_keys)} localized strings each")
