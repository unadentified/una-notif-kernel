#!/usr/bin/env python3
"""Temporarily point the CubeIDE project at the observation-probe build.

Two edits, both in the Debug-STM32U5A5 configuration of .cproject:

  1. add -DBLE_OBSERVATION_PROBE=1 to the C++ compiler defines;
  2. replace the vendor library search path with the build-local patched
     directory, so -luna_vendor resolves to build-probe/vendor/libuna_vendor.a
     and never to Software/ThirdParty/VendorLib/lib/.

Edits are textual so the file's formatting (and the rest of it) is untouched.
`restore` puts the backup back. The .cproject is a tracked file: the probe build
script restores it in a trap so it can never be committed by accident.

Usage:
  probe-cproject.py apply   <path/to/.cproject> <lib-dir-relative-to-project> [backup]
  probe-cproject.py restore <path/to/.cproject> [backup]
"""

import shutil
import sys
from pathlib import Path

DEFINE_MARKER = (
    "com.st.stm32cube.ide.mcu.gnu.managedbuild.tool.cpp.compiler."
    "option.definedsymbols.735689353"
)
DEFINE_LINE = '<listOptionValue builtIn="false" value="BLE_OBSERVATION_PROBE=1"/>'
DEFAULT_BACKUP = "build-probe/cproject.probe-backup"


def fail(msg):
    print(f"probe-cproject: {msg}", file=sys.stderr)
    sys.exit(1)


def indent_of(line):
    return line[: len(line) - len(line.lstrip())]


def add_define(text):
    i = text.find(DEFINE_MARKER)
    if i < 0:
        fail(f"compiler define option not found ({DEFINE_MARKER})")
    close = text.find("</option>", i)
    if close < 0:
        fail("unterminated compiler define option")
    line_start = text.rfind("\n", 0, close) + 1
    indent = indent_of(text[line_start:close]) + "\t"
    return text[:line_start] + f"{indent}{DEFINE_LINE}\n" + text[line_start:]


def add_libpath(text, libdir):
    """Point -luna_vendor at libdir by REPLACING the VendorLib search path.

    A second directory earlier in the list is not enough: the generated link
    line puts -luna_vendor before the -L options, and ld then resolved the
    archive from the vendor directory anyway. With the vendor directory gone
    from the list there is only one candidate.
    """
    vendor_entry = '<listOptionValue builtIn="false" value="../../../ThirdParty/VendorLib/lib"/>'
    if vendor_entry not in text:
        fail(f"vendor library search path entry not found ({vendor_entry})")
    entry = f'<listOptionValue builtIn="false" value="{libdir}"/>'
    return text.replace(vendor_entry, entry, 1)


def main(argv):
    if len(argv) < 3:
        fail(__doc__)
    action = argv[1]
    cproject = Path(argv[2])
    backup_arg = argv[4] if action == "apply" else argv[3] if len(argv) > 3 else None
    backup = Path(backup_arg) if backup_arg else Path(DEFAULT_BACKUP)

    if not cproject.is_file():
        fail(f"not found: {cproject}")

    if action == "restore":
        if not backup.is_file():
            # Nothing was applied (or already restored): treat as success so a
            # cleanup trap is safe to run twice.
            print("probe-cproject: no backup present; nothing to restore")
            return
        shutil.copyfile(backup, cproject)
        backup.unlink()
        print(f"probe-cproject: restored {cproject}")
        return

    if action != "apply":
        fail(f"unknown action {action!r}")
    if len(argv) < 4:
        fail("apply needs a library directory")

    text = cproject.read_text()
    if "BLE_OBSERVATION_PROBE=1" in text:
        fail(".cproject already has BLE_OBSERVATION_PROBE=1; restore first")

    backup.parent.mkdir(parents=True, exist_ok=True)
    backup.write_text(text)          # keep the pristine copy
    text = add_libpath(text, argv[3])
    text = add_define(text)
    cproject.write_text(text)
    print(f"probe-cproject: applied probe build to {cproject} "
          f"(libdir {argv[3]})")


if __name__ == "__main__":
    main(sys.argv)
