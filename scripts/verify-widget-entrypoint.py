"""Verify the entry point of LocalScribe's arm64 WidgetKit executable."""

import re
import subprocess
import sys


binary = sys.argv[1]
headers = subprocess.check_output(
    ["xcrun", "otool", "-arch", "arm64", "-lIv", binary], text=True
)
text_base = re.search(r"segname __TEXT\s+vmaddr (0x[0-9a-fA-F]+)", headers)
entry_offset = re.search(r"cmd LC_MAIN\s+cmdsize \d+\s+entryoff (\d+)", headers)
if not text_base or not entry_offset:
    raise SystemExit(f"Cannot locate the arm64 executable entry point: {binary}")

# LC_MAIN stores the offset from the loaded __TEXT segment to the entry point.
entry_address = int(text_base[1], 16) + int(entry_offset[1])
stubs = re.search(
    r"Indirect symbols for \(__TEXT,__stubs\)[^\n]*\n(.*?)(?:\nIndirect symbols|\Z)",
    headers,
    re.S,
)
if not stubs or not any(
    int(address, 16) == entry_address
    for address in re.findall(r"^(0x[0-9a-fA-F]+)\s+\d+\s+_NSExtensionMain$", stubs[1], re.M)
):
    raise SystemExit(f"WidgetKit entry point must be _NSExtensionMain: {binary}")
