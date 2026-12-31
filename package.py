#!/usr/bin/env python3
"""Packages the mod into a zip that Factorio can load. Needs only Python 3.8+.

    python package.py                     # writes dist/macroprocessor_<version>.zip
    python package.py --install           # builds an experimental copy and puts it in Factorio's mods folder
    python package.py --install D:/mods   # ...or in another mods folder
    python package.py --list              # shows what would go in the zip, writes nothing

The name and version come from info.json, which this script only reads. Everything in the zip sits
under a macroprocessor_<version>/ folder. A build made with --install shows as "Macroprocessor
(experimental)" in the game's mod list, so it can't be taken for a release. Its zip goes to
dist/experimental/, never over the release zip in dist/. Files marked export-ignore in .gitattributes (tests,
examples, the Blender sources, the art generator...) are left out. This script and the output
folder are always left out too, so the zip has the same files as `git archive`, minus this script.
In a git checkout only tracked files are packed, as they are on disk, uncommitted edits included;
without git every file not matched by .gitignore is packed.
"""
import argparse
import fnmatch
import json
import os
import re
import shutil
import subprocess
import sys
import time
import zipfile

ROOT = os.path.dirname(os.path.abspath(__file__))


# --- gitignore-style patterns (.gitignore and the export-ignore lines of .gitattributes) ---------

class Pattern:
    def __init__(self, text):
        self.dir_only = text.endswith("/")
        text = text.rstrip("/")
        # A pattern with a slash (other than a trailing one) is relative to the root; one without
        # matches a file or folder of that name at any depth.
        self.anchored = "/" in text
        self.glob = text.lstrip("/")

    def matches(self, path, is_dir):
        """path is relative to the root, with / separators."""
        if self.dir_only and not is_dir:
            return False
        if self.anchored:
            return fnmatch.fnmatchcase(path, self.glob)
        return fnmatch.fnmatchcase(path.rsplit("/", 1)[-1], self.glob)


def excluded(path, patterns):
    """True if path or any folder above it matches one of the patterns."""
    parts = path.split("/")
    for i in range(1, len(parts) + 1):
        sub = "/".join(parts[:i])
        is_dir = i < len(parts)
        if any(p.matches(sub, is_dir) for p in patterns):
            return True
    return False


def read_lines(name):
    try:
        with open(os.path.join(ROOT, name), encoding="utf-8") as f:
            return [line.strip() for line in f]
    except FileNotFoundError:
        return []


def export_ignore_patterns():
    patterns = []
    for line in read_lines(".gitattributes"):
        if not line or line.startswith("#"):
            continue
        fields = line.split()
        if "export-ignore" in fields[1:]:
            patterns.append(Pattern(fields[0]))
    return patterns


def gitignore_patterns():
    patterns = [Pattern(".git/")]
    for line in read_lines(".gitignore"):
        if line and not line.startswith(("#", "!")):
            patterns.append(Pattern(line))
    return patterns


# --- finding the files ---------------------------------------------------------------------------

def git(*args):
    """Runs git in the mod folder. Returns its output, or None if git is missing or fails."""
    try:
        result = subprocess.run(["git", "-C", ROOT] + list(args), capture_output=True)
    except OSError:
        return None
    if result.returncode != 0:
        return None
    return result.stdout.decode("utf-8", "replace")


def in_git_checkout():
    top = git("rev-parse", "--show-toplevel")
    return top is not None and \
        os.path.normcase(os.path.realpath(top.strip())) == os.path.normcase(os.path.realpath(ROOT))


def candidate_files(use_git):
    if use_git:
        files = [f for f in git("ls-files", "-z").split("\0") if f]
        # A file deleted on disk but not yet in git is skipped.
        return [f for f in files if os.path.isfile(os.path.join(ROOT, f))]
    ignore = gitignore_patterns()
    files = []
    for folder, dirs, names in os.walk(ROOT):
        rel = os.path.relpath(folder, ROOT).replace(os.sep, "/")
        rel = "" if rel == "." else rel + "/"
        dirs[:] = sorted(d for d in dirs if not any(p.matches(rel + d, True) for p in ignore))
        for name in names:
            if not excluded(rel + name, ignore):
                files.append(rel + name)
    return files


def mod_files(use_git, output):
    # Always skip this script and the output folder: a GitHub "Download ZIP" has no .gitattributes
    # or .gitignore to say so (they are export-ignore), but it has this script.
    skip = export_ignore_patterns() + [Pattern("/" + os.path.basename(__file__))]
    try:
        out = os.path.relpath(os.path.abspath(output), ROOT).replace(os.sep, "/")
    except ValueError:  # on Windows, an output folder on another drive: nothing in here to skip
        out = "../"
    if out != "." and not out.startswith("../"):
        skip.append(Pattern("/" + out + "/"))
    return sorted(f for f in candidate_files(use_git) if not excluded(f, skip))


# --- packing -------------------------------------------------------------------------------------

def read_info():
    with open(os.path.join(ROOT, "info.json"), encoding="utf-8") as f:
        info = json.load(f)
    for key in ("name", "version"):
        if not isinstance(info.get(key), str) or not info[key]:
            sys.exit("info.json has no %s" % key)
    return info["name"], info["version"]


def zip_time(path):
    # Zip timestamps can't go before 1980.
    return time.localtime(max(os.path.getmtime(path), 315532800))[:6]


EXPERIMENTAL = " (experimental)"


def label_experimental(path, data):
    """Adds the label to the mod's name in info.json and in the locale files, which override it."""
    if path == "info.json":
        pattern = rb'("title"\s*:\s*"[^"]*)(")'
    elif path.startswith("locale/") and path.endswith(".cfg"):
        pattern = rb"(\[mod-name\]\r?\nmacroprocessor=[^\r\n]*)()"
    else:
        return data
    labelled, count = re.subn(pattern, lambda m: m.group(1) + EXPERIMENTAL.encode() + m.group(2), data)
    if path in ("info.json", "locale/en/locale.cfg") and count != 1:
        sys.exit("Can't find the mod's name in %s to label it" % path)
    return labelled


def build_zip(zip_path, folder, files, experimental=False):
    tmp = zip_path + ".tmp"
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        written = set()
        for f in files:
            # Folder entries first, the way git archive writes them.
            parts = f.split("/")[:-1]
            for i in range(0, len(parts) + 1):
                d = "/".join([folder] + parts[:i]) + "/"
                if d not in written:
                    written.add(d)
                    info = zipfile.ZipInfo(d, time.localtime()[:6])
                    info.external_attr = (0o40755 << 16) | 0x10
                    z.writestr(info, b"")
            src = os.path.join(ROOT, *f.split("/"))
            info = zipfile.ZipInfo(folder + "/" + f, zip_time(src))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o100644 << 16
            with open(src, "rb") as fh:
                data = fh.read()
            z.writestr(info, label_experimental(f, data) if experimental else data, compresslevel=9)
    os.replace(tmp, zip_path)


def default_mods_folder():
    if sys.platform == "win32":
        base = os.environ.get("APPDATA") or os.path.expanduser("~/AppData/Roaming")
        return os.path.join(base, "Factorio", "mods")
    if sys.platform == "darwin":
        return os.path.expanduser("~/Library/Application Support/factorio/mods")
    return os.path.expanduser("~/.factorio/mods")


def install(zip_path, mods, name):
    if not os.path.isdir(mods):
        sys.exit("No mods folder at %s. Pass the right one: --install <folder>" % mods)
    target = os.path.join(mods, os.path.basename(zip_path))
    shutil.copyfile(zip_path, target)
    print("Installed %s" % target)
    others = sorted(e for e in os.listdir(mods)
                    if os.path.join(mods, e) != target and
                    (e == name or e.startswith(name + "_")))
    if others:
        print("\nWarning: the mods folder has other copies of %s, which Factorio can load instead"
              " of this one:" % name)
        for e in others:
            print("  " + os.path.join(mods, e))
        print("Move them out of the mods folder to use this build.")


def main():
    parser = argparse.ArgumentParser(description="Package the mod into a Factorio-ready zip.")
    parser.add_argument("-o", "--output", default=os.path.join(ROOT, "dist"),
                        help="folder to write the zip to (default: dist/)")
    parser.add_argument("--install", nargs="?", const="", metavar="MODS_FOLDER",
                        help="build an experimental copy and put it in Factorio's mods folder (default: %s)"
                        % default_mods_folder())
    parser.add_argument("--list", action="store_true",
                        help="print the files that would be packed and write nothing")
    parser.add_argument("--no-git", action="store_true",
                        help="pack every file not in .gitignore, even in a git checkout")
    args = parser.parse_args()

    name, version = read_info()
    folder = "%s_%s" % (name, version)
    use_git = not args.no_git and in_git_checkout()
    files = mod_files(use_git, args.output)
    if "info.json" not in files:
        sys.exit("info.json would not be packed; check .gitattributes")

    if args.list:
        for f in files:
            print(folder + "/" + f)
        return

    experimental = args.install is not None
    output = os.path.join(args.output, "experimental") if experimental else args.output
    os.makedirs(output, exist_ok=True)
    zip_path = os.path.join(output, folder + ".zip")
    build_zip(zip_path, folder, files, experimental)

    source = "files on disk"
    if use_git:
        branch = (git("rev-parse", "--abbrev-ref", "HEAD") or "?").strip()
        commit = (git("rev-parse", "--short", "HEAD") or "?").strip()
        source = "%s at %s" % (branch, commit)
        if git("status", "--porcelain", "--untracked-files=no", "--", *files):
            source += ", with uncommitted changes"
    print("Built %s (%d files) from %s" % (zip_path, len(files), source))

    if args.install is not None:
        install(zip_path, args.install or default_mods_folder(), name)


if __name__ == "__main__":
    main()
