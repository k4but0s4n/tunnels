#!/usr/bin/env python3
"""The APT repository's index, with Python's standard library only, so it runs
on a Mac too.

  apt-index.py make OUT DEB...     writes OUT/dists/stable/ for these packages
  apt-index.py files DISTS         the packages an index names: FILE SHA256
  apt-index.py check SITE          checks a whole site against its Release file

`make` reads the packages itself, so the index says what was signed, not what
a build server says. `check` doesn't check the signature: gpgv does (see
scripts/apt-site.sh).
"""
import gzip
import hashlib
import io
import os
import re
import sys
import tarfile
from email.utils import formatdate

NAME = re.compile(r"(tunnels|tunnels-app)_(\d+\.\d+\.\d+)-1_(amd64|arm64)\.deb")
ARCHITECTURES = ("amd64", "arm64")
POOL = "pool/main/t/tunnels/"
SUITE = "dists/stable"


def fail(message):
    sys.exit("apt-index: " + message)


def read(path):
    if os.path.islink(path) or not os.path.isfile(path):
        fail(f"{path} is not a regular file")
    with open(path, "rb") as f:
        return f.read()


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def control(deb, path):
    """The control file of a .deb (an ar archive with a control.tar.gz)."""
    if deb[:8] != b"!<arch>\n":
        fail(f"{path} is not a package")
    at = 8
    while at + 60 <= len(deb):
        name = deb[at:at + 16].decode("ascii", "replace").strip().rstrip("/")
        size = int(deb[at + 48:at + 58])
        body = deb[at + 60:at + 60 + size]
        if name == "control.tar.gz":
            with tarfile.open(fileobj=io.BytesIO(body), mode="r:gz") as tar:
                for member in tar:
                    if member.isfile() and member.name.lstrip("./") == "control":
                        return tar.extractfile(member).read().decode("utf-8").strip("\n")
        at += 60 + size + size % 2
    fail(f"{path} has no control file")


def fields(paragraph):
    out = {}
    for line in paragraph.split("\n"):
        if line[:1] not in (" ", "\t") and ":" in line:
            key, value = line.split(":", 1)
            if key in out:
                fail(f"{key} is there twice")
            out[key] = value.strip()
    return out


def make(out, debs):
    entries = {a: [] for a in ARCHITECTURES}
    for path in sorted(debs):
        match = NAME.fullmatch(os.path.basename(path)) or fail(f"unexpected name: {path}")
        package, version, arch = match.groups()
        data = read(path)
        text = control(data, path)
        said = fields(text)
        if "\n\n" in text or (said.get("Package"), said.get("Version"), said.get("Architecture")) != (package, version + "-1", arch):
            fail(f"{path} is not what its name says")
        entries[arch].append(f"{text}\nFilename: {POOL}{os.path.basename(path)}\nSize: {len(data)}\nSHA256: {sha256(data)}\n")
    if not all(entries.values()):
        fail("a package is needed for " + " and ".join(ARCHITECTURES))
    sums = []
    for arch, found in entries.items():
        packages = "\n".join(found).encode("utf-8")
        folder = f"main/binary-{arch}"
        os.makedirs(os.path.join(out, SUITE, folder), exist_ok=True)
        for name, data in (("Packages", packages), ("Packages.gz", gzip.compress(packages, mtime=0))):
            with open(os.path.join(out, SUITE, folder, name), "wb") as f:
                f.write(data)
            sums.append(f" {sha256(data)} {len(data)} {folder}/{name}")
    release = "\n".join([
        "Origin: Tunnels", "Label: Tunnels", "Suite: stable", "Codename: stable",
        "Date: " + formatdate(usegmt=True), "Architectures: " + " ".join(ARCHITECTURES),
        "Components: main", "Description: Tunnels for Ubuntu and Debian", "SHA256:", *sums, ""])
    with open(os.path.join(out, SUITE, "Release"), "w", encoding="utf-8") as f:
        f.write(release)


def packages(root):
    """(file name, size, SHA-256) of every package the index names."""
    found = []
    for arch in ARCHITECTURES:
        text = read(os.path.join(root, SUITE, "main", "binary-" + arch, "Packages")).decode("utf-8")
        for paragraph in text.strip("\n").split("\n\n"):
            entry = fields(paragraph)
            name = entry.get("Filename", "")
            if not name.startswith(POOL) or not NAME.fullmatch(name[len(POOL):]):
                fail(f"unexpected file in the index: {name!r}")
            found.append((name[len(POOL):], int(entry["Size"]), entry["SHA256"]))
    return found


def check(root):
    release = read(os.path.join(root, SUITE, "Release")).decode("utf-8")
    listed = dict()
    for line in release.split("SHA256:\n", 1)[1].splitlines():
        digest, size, name = line.split()
        listed[name] = (int(size), digest)
    expected = {f"main/binary-{a}/{n}" for a in ARCHITECTURES for n in ("Packages", "Packages.gz")}
    if set(listed) != expected:
        fail("Release lists other files than expected")
    for name, (size, digest) in listed.items():
        data = read(os.path.join(root, SUITE, name))
        if (len(data), sha256(data)) != (size, digest):
            fail(f"{name} is not the one that was signed")
    for name, size, digest in packages(root):
        data = read(os.path.join(root, POOL, name))
        if (len(data), sha256(data)) != (size, digest):
            fail(f"{name} is not the one that was signed")


def main(args):
    if len(args) >= 3 and args[0] == "make":
        make(args[1], args[2:])
    elif len(args) == 2 and args[0] == "files":
        for name, _, digest in packages(args[1]):
            print(name, digest)
    elif len(args) == 2 and args[0] == "check":
        check(args[1])
    else:
        sys.exit(__doc__)


main(sys.argv[1:])
