#!/usr/bin/env python3
"""Mark which stored modules /cached may answer metadata for (deploy/image/maven-cache.caddy).

Gradle takes every artifact of a module from the repository that answered its metadata, and fails
the build on a 404 there rather than trying its next repository. So /cached may only serve a
.module or .pom once every file Gradle could then ask it for is stored. Caddy cannot read a
.module, so this does, and leaves an empty marker per servable metadata file in INDEX, at the
metadata file's own path relative to STORE:

    STORE/central/g/a/1.0/a-1.0.module  ->  INDEX/central/g/a/1.0/a-1.0.module

INDEX is a volume of its own, mounted read-only by Caddy and never served (Caddy only tests a
marker exists), and Reposilite never sees it. Every pass recomputes the whole set and removes any
marker that no longer holds, so a file that disappears takes its module's marker with it.

A .module is servable when every file of every variant Gradle can select from it is stored, at the
size the module declares and under a name /cached serves. `available-at` variants point at another
module, resolved on its own through the build's repository chain, and have no files here. Variants
of category `documentation` (sources, javadoc) are not required: builds rarely fetch them, and IDEs
fetch them leniently, as before this index existed.

A .pom is servable when, if Gradle metadata exists for it (a .module stored beside it, or the POM's
`published-with-gradle-metadata` marker), that .module is; otherwise (a plain Maven module) when
its main .jar, .aar or .klib is stored beside it. A POM served in place of a missing or
incomplete .module would make Gradle resolve the module from POM semantics, with other variants and
dependencies than upstream gives it.

Usage: cached-index.py STORE INDEX [--every SECONDS]
"""
import json
import os
import posixpath
import re
import stat
import sys
import time
import urllib.parse

# What /cached serves besides metadata: the @artifact rule of maven-cache.caddy (test-cached-index.sh
# keeps the two identical). A variant file with any other name could never be fetched there.
ARTIFACT_EXTENSIONS = ('jar', 'war', 'aar', 'klib', 'zip', 'gz', 'tgz', 'exe',
                       'md5', 'sha1', 'sha256', 'sha512', 'asc')
REPOSITORIES = ('central', 'google', 'gradle-plugins', 'apollo-snapshots', 'a8c')
MAIN_ARTIFACTS = ('.jar', '.aar', '.klib')
GRADLE_METADATA_MARKER = 'published-with-gradle-metadata'
MAX_METADATA_BYTES = 8 << 20
SEGMENT = re.compile(r'[^/.][^/]*')
ARTIFACT_NAME = re.compile(r'[^/.][^/]*\.(' + '|'.join(ARTIFACT_EXTENSIONS) + r')')


def servable(rel):
    """Whether /cached/<rel> can answer with the stored file: the Caddy rule's shape, in Python."""
    parts = rel.split('/')
    return (len(parts) >= 3 and parts[0] in REPOSITORIES
            and all(SEGMENT.fullmatch(p) for p in parts[1:-1]) and bool(ARTIFACT_NAME.fullmatch(parts[-1])))


class Index:
    def __init__(self, store, index):
        self.store, self.index = store, index
        # (rel path) -> ((mtime_ns, size), parsed result), so a long-running pass re-reads only what
        # changed; the files a module needs are stat-ed afresh every pass.
        self.memo = {}

    def read(self, rel):
        path = os.path.join(self.store, rel)
        st = os.stat(path)
        key = (st.st_mtime_ns, st.st_size)
        hit = self.memo.get(rel)
        if hit and hit[0] == key:
            return hit[1]
        if st.st_size > MAX_METADATA_BYTES:
            result = None
        else:
            with open(path, 'rb') as f:
                data = f.read()
            result = self.parse_module(rel, data) if rel.endswith('.module') else GRADLE_METADATA_MARKER.encode() in data
        self.memo[rel] = (key, result)
        return result

    @staticmethod
    def parse_module(rel, data):
        """The (rel path, size or None) of every file the module needs, or None if it is unusable."""
        try:
            module = json.loads(data)
        except ValueError:
            return None  # also a file still being written
        variants = module.get('variants') if isinstance(module, dict) else None
        if not isinstance(variants, list):
            return None
        base = posixpath.dirname(rel)
        repo = rel.split('/', 1)[0]
        needed = []
        for variant in variants:
            if not isinstance(variant, dict):
                return None
            if 'available-at' in variant:
                continue
            attributes = variant.get('attributes') or {}
            if isinstance(attributes, dict) and attributes.get('org.gradle.category') == 'documentation':
                continue
            for f in variant.get('files') or []:
                url = f.get('url') if isinstance(f, dict) else None
                if not isinstance(url, str) or not url or '://' in url or url.startswith('/') or '?' in url or '#' in url:
                    return None
                target = posixpath.normpath(posixpath.join(base, urllib.parse.unquote(url)))
                if not target.startswith(repo + '/') or not servable(target):
                    return None
                size = f.get('size')
                needed.append((target, size if isinstance(size, int) and not isinstance(size, bool) else None))
        return needed

    def stored(self, rel, size=None):
        try:
            st = os.stat(os.path.join(self.store, rel))
        except OSError:
            return False
        return stat.S_ISREG(st.st_mode) and (st.st_size > 0 if size is None else st.st_size == size)

    def module_ok(self, rel):
        try:
            needed = self.read(rel)
        except OSError:
            return False
        return needed is not None and all(self.stored(t, s) for t, s in needed)

    def pom_ok(self, rel, names):
        stem = rel[:-len('.pom')]
        name = posixpath.basename(stem)
        try:
            gradle = name + '.module' in names or self.read(rel)
        except OSError:
            return False
        if gradle:
            return name + '.module' in names and self.module_ok(stem + '.module')
        return any(name + ext in names and self.stored(stem + ext) for ext in MAIN_ARTIFACTS)

    def wanted(self):
        """Every metadata file /cached may serve now, as paths relative to the store."""
        want, seen = set(), set()
        for repo in REPOSITORIES:
            top = os.path.join(self.store, repo)
            for dirpath, dirnames, filenames in os.walk(top):
                dirnames[:] = [d for d in dirnames if not d.startswith('.')]
                rel_dir = os.path.relpath(dirpath, self.store).replace(os.sep, '/')
                names = set(filenames)
                for name in filenames:
                    if name.startswith('.'):
                        continue
                    rel = rel_dir + '/' + name
                    if rel.count('/') < 2 or not all(SEGMENT.fullmatch(p) for p in rel.split('/')[1:]):
                        continue
                    if name.endswith(('.module', '.pom')):
                        seen.add(rel)
                    if name.endswith('.module') and self.module_ok(rel):
                        want.add(rel)
                    elif name.endswith('.pom') and self.pom_ok(rel, names):
                        want.add(rel)
        self.memo = {rel: v for rel, v in self.memo.items() if rel in seen}
        return want

    def existing(self):
        have = set()
        for dirpath, _, filenames in os.walk(self.index):
            rel_dir = os.path.relpath(dirpath, self.index).replace(os.sep, '/')
            for name in filenames:
                have.add(name if rel_dir == '.' else rel_dir + '/' + name)
        return have

    def apply(self):
        want, have = self.wanted(), self.existing()
        # Withdraw first: a marker that no longer holds must not outlive the pass that noticed.
        for rel in sorted(have - want):
            try:
                os.remove(os.path.join(self.index, rel))
            except FileNotFoundError:
                pass
        for dirpath, dirnames, filenames in os.walk(self.index, topdown=False):
            if dirpath != self.index and not dirnames and not filenames:
                try:
                    os.rmdir(dirpath)
                except OSError:
                    pass
        for rel in sorted(want - have):
            path = os.path.join(self.index, rel)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            open(path, 'a').close()
        return len(want), len(want - have), len(have - want)


def main(argv):
    args = argv[1:]
    every = None
    if '--every' in args:
        i = args.index('--every')
        every = float(args[i + 1])
        del args[i:i + 2]
    if len(args) != 2:
        print(__doc__.strip().splitlines()[-1], file=sys.stderr)
        return 2
    index = Index(*(os.path.abspath(a) for a in args))
    first = True
    while True:
        try:
            total, added, removed = index.apply()
            if added or removed or first:
                print(f'cached-index: {total} servable ({added} added, {removed} withdrawn)', flush=True)
        except OSError as e:  # a file vanishing mid-pass, a full disk: try again next pass
            print(f'cached-index: pass failed: {e}', file=sys.stderr, flush=True)
            if every is None:
                return 1
        if every is None:
            return 0
        first = False
        time.sleep(every)


if __name__ == '__main__':
    sys.exit(main(sys.argv))
