#!/usr/bin/env python3
"""Fail if README.md has a broken local link, a missing anchor, or the docs and
the code disagree with packages.txt / apps.txt.

    python3 scripts/check-docs.py

Relative paths are resolved from the repo root. Anchors are compared with
GitHub's heading-to-anchor rule, enough for the ASCII headings this repo uses.
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOC = ROOT / "README.md"
AGENTS = ROOT / "AGENTS.md"
PACKAGES = ROOT / "packages.txt"
APPS = ROOT / "apps.txt"
GITIGNORE = ROOT / ".gitignore"

# Package names are only allowed in packages.txt and the prose docs; scripts
# must read the manifest.
PKG_RE = re.compile(
    r"\bcom\.(?:jio|rjil|jiostb|aksys)\.[a-z0-9_]+(?:\.[a-z0-9_]+)*"
)

GROUPS = ("core", "ott", "disable", "keep")
ROLE_GROUP = {"stock_launcher": "core", "stock_settings": "disable", "jhs_keep": "core"}
APP_PKG_RE = re.compile(r"^[a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*)+$")
APK_RE = re.compile(r"^[A-Za-z0-9._-]+\.apk$")
PERM_RE = re.compile(r"^android\.permission\.[A-Z0-9_]+$")
APPOPS_RE = re.compile(r"^[A-Z0-9_]+(?:=(?:allow|ignore|deny|default|foreground))?$")


def anchor(text: str) -> str:
    text = text.strip().lower()
    text = re.sub(r"[^a-z0-9 _-]", "", text)
    return text.replace(" ", "-")


def read_packages() -> tuple[dict[str, set[str]], dict[str, str]]:
    groups: dict[str, set[str]] = {name: set() for name in GROUPS}
    roles: dict[str, str] = {}
    seen: dict[str, str] = {}
    for number, raw in enumerate(PACKAGES.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        fields = line.split()
        if len(fields) not in (2, 3):
            raise ValueError(
                f"{PACKAGES.name}:{number}: expected 'group package [role]'"
            )
        group, package = fields[0], fields[1]
        role = fields[2] if len(fields) == 3 else ""
        if group not in groups:
            raise ValueError(f"{PACKAGES.name}:{number}: unknown group '{group}'")
        if package in seen:
            raise ValueError(
                f"{PACKAGES.name}:{number}: {package} is already in '{seen[package]}'"
            )
        if role:
            if role not in ROLE_GROUP:
                raise ValueError(f"{PACKAGES.name}:{number}: unknown role '{role}'")
            if role in roles:
                raise ValueError(
                    f"{PACKAGES.name}:{number}: role '{role}' is already on {roles[role]}"
                )
            if ROLE_GROUP[role] != group:
                raise ValueError(
                    f"{PACKAGES.name}:{number}: role '{role}' must be in group "
                    f"'{ROLE_GROUP[role]}'"
                )
            roles[role] = package
        seen[package] = group
        groups[group].add(package)
    return groups, roles


def read_apps() -> list[tuple[str, str, str, list[str], list[str]]]:
    apps: list[tuple[str, str, str, list[str], list[str]]] = []
    seen_apk: set[str] = set()
    seen_pkg: set[str] = set()
    if not APPS.exists():
        raise ValueError(f"{APPS.name}: missing")
    for number, raw in enumerate(APPS.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        fields = [field.strip() for field in line.split("|")]
        if len(fields) != 5:
            raise ValueError(
                f"{APPS.name}:{number}: expected 5 pipe-separated fields "
                "(apk | package | version | permissions | appops)"
            )
        apk, package, version, grants_raw, appops_raw = fields
        if not APK_RE.match(apk):
            raise ValueError(f"{APPS.name}:{number}: invalid APK file name '{apk}'")
        if not APP_PKG_RE.match(package):
            raise ValueError(f"{APPS.name}:{number}: invalid package '{package}'")
        if not version:
            raise ValueError(f"{APPS.name}:{number}: missing version for {package}")
        if apk in seen_apk:
            raise ValueError(f"{APPS.name}:{number}: duplicate APK '{apk}'")
        if package in seen_pkg:
            raise ValueError(f"{APPS.name}:{number}: duplicate package '{package}'")
        seen_apk.add(apk)
        seen_pkg.add(package)
        grants = [item.strip() for item in grants_raw.split(",") if item.strip()]
        for perm in grants:
            if not PERM_RE.match(perm):
                raise ValueError(
                    f"{APPS.name}:{number}: invalid permission '{perm}' for {package}"
                )
        appops = [item.strip() for item in appops_raw.split(",") if item.strip()]
        for op in appops:
            if not APPOPS_RE.match(op):
                raise ValueError(
                    f"{APPS.name}:{number}: invalid appop '{op}' for {package}"
                )
        apps.append((apk, package, version, grants, appops))
    return apps


def check_packages() -> tuple[list[str], int]:
    errors: list[str] = []
    try:
        groups, roles = read_packages()
    except (OSError, ValueError) as exc:
        return [f"packages: {exc}"], 0

    for group in GROUPS:
        if not groups[group]:
            errors.append(f"packages: no '{group}' group in packages.txt")
    for role in ROLE_GROUP:
        if role not in roles:
            errors.append(f"packages: no package with role '{role}' in packages.txt")

    every = set().union(*groups.values())
    # Only the Jio-family names are unambiguous enough to scan for in prose;
    # the other manifest packages are still allowed everywhere.
    tracked = {package for package in every if PKG_RE.fullmatch(package)}
    docs = {
        "README.md": (DOC.read_text(encoding="utf-8"), tracked),
        "AGENTS.md": (AGENTS.read_text(encoding="utf-8"), set()),
        "llms.txt": ((ROOT / "llms.txt").read_text(encoding="utf-8"), set()),
        "windows/TESTING.md": (
            (ROOT / "windows" / "TESTING.md").read_text(encoding="utf-8"),
            set(),
        ),
    }
    for name, (text, expected) in docs.items():
        found = set(PKG_RE.findall(text))
        for package in sorted(found - every):
            errors.append(f"packages: {name} mentions unknown package {package}")
        for package in sorted(expected - found):
            errors.append(f"packages: {name} is missing {package}")

    readme = docs["README.md"][0]
    for needle in ("apps.txt", "rollback.ps1", "AdGuard", "verify"):
        if needle not in readme:
            errors.append(f"docs: README.md is missing '{needle}'")

    try:
        apps = read_apps()
    except (OSError, ValueError) as exc:
        errors.append(f"apps: {exc}")
        apps = []
    else:
        if not apps:
            errors.append("apps: apps.txt lists no optional apps")
        if GITIGNORE.exists():
            ignore = GITIGNORE.read_text(encoding="utf-8")
            if "vendor/apps/*.apk" not in ignore:
                errors.append("apps: .gitignore must ignore vendor/apps/*.apk")
        else:
            errors.append("apps: .gitignore is missing")

    # The scripts must read packages.txt instead of copying the list.
    code = list((ROOT / "scripts").glob("*.sh"))
    code += list((ROOT / "scripts").glob("*.py"))
    code += list((ROOT / "windows").glob("*.ps1"))
    for path in code:
        hardcoded = set(PKG_RE.findall(path.read_text(encoding="utf-8")))
        for package in sorted(hardcoded):
            errors.append(
                f"packages: {path.relative_to(ROOT)} hardcodes {package}; "
                "read packages.txt instead"
            )
    return errors, len(every)


def main() -> int:
    text = DOC.read_text(encoding="utf-8")

    headings = [anchor(h) for h in re.findall(r"^#+ (.+)$", text, re.M)]
    links = re.findall(r"\]\(([^)]+)\)", text)

    missing = []
    for link in links:
        if link.startswith(("http://", "https://", "mailto:")):
            continue
        if link.startswith("#"):
            if link[1:] not in headings:
                missing.append(f"anchor {link}")
            continue
        path = link.split("#", 1)[0]
        if path and not (ROOT / path).exists():
            missing.append(f"file {link}")

    errors = [f"MISSING {item}" for item in missing]
    package_errors, package_count = check_packages()
    errors += package_errors
    if errors:
        for item in errors:
            print(item)
        return 1
    print(
        f"docs: OK ({len(links)} links, {len(headings)} headings, "
        f"{package_count} packages)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
