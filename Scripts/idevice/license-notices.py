#!/usr/bin/env python3
"""Prints the license notices of the Rust code linked into libidevice_ffi.a.

usage: license-notices.py <idevice checkout> <target triple> <features>

Called by Scripts/build-idevice.sh. Covers the crates in the normal dependency tree
(build scripts, proc macros and dev dependencies aren't in the library) and Rust's
standard library. Fails if a crate comes with no license text.
"""
import json
import pathlib
import re
import subprocess
import sys

src, target, features = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
FLAGS = ["--no-default-features", "--features", features]


def output(*command):
    return subprocess.run(command, cwd=src / "ffi", check=True, capture_output=True, text=True).stdout


def license_files(folder):
    pattern = re.compile(r"(licen[cs]e|copying|notice|copyright|unlicense)", re.I)
    # aws-lc keeps the licenses of code it copied under third_party.
    found = [*folder.iterdir(), *folder.glob("**/third_party/**/LICENSE*")]
    return sorted(f for f in found if f.is_file() and pattern.match(f.name))


metadata = json.loads(output("cargo", "metadata", "--format-version", "1", "--locked",
                             "--filter-platform", target, *FLAGS))
packages = {(p["name"], p["version"]): p for p in metadata["packages"]}
tree = output("cargo", "tree", "--locked", "--target", target, "--edges", "normal,no-proc-macro",
              "--prefix", "none", "--format", "{p}", *FLAGS)
linked = sorted({(m[1], m[2]) for m in re.finditer(r"^(\S+) v(\S+)", tree, re.M)})

texts, missing = {}, []
for key in linked:
    package = packages[key]
    folder = pathlib.Path(package["manifest_path"]).parent
    files = license_files(folder)
    # idevice's workspace has one license at its root, and its author's other crates ship without theirs.
    if not files and (folder.is_relative_to(src.resolve()) or "github.com/jkcoxson/" in (package["repository"] or "")):
        files = license_files(src)
    if not files:
        missing.append(f"{package['name']} {package['version']} ({package['license']}, {package['repository']})")
    label = f"{package['name']} {package['version']} ({package['license']})"
    for file in files:
        texts.setdefault(file.read_text(errors="replace").strip(), []).append(label)
sysroot = pathlib.Path(output("rustc", "--print", "sysroot").strip())
rust = sysroot / "share/doc/rust/licenses/MIT.txt"
if rust.is_file():
    text = rust.read_text().replace("<year> <copyright holders>", "The Rust Project Contributors")
    texts.setdefault(text.strip(), []).append("The Rust standard library (MIT OR Apache-2.0)")
else:
    missing.append(f"the Rust standard library ({rust})")
if missing:
    sys.exit("no license text for: " + "; ".join(missing))

for text, names in sorted(texts.items(), key=lambda item: item[1]):
    print("-" * 78, *dict.fromkeys(names), "", text, "", sep="\n")
