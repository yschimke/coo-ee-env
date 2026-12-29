#!/usr/bin/env bash
# The Maven cache must stay private, read-only at the edge and isolated from other stacks.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
python3 - "$here" <<'PY'
import json, re, sys
from pathlib import Path
root = Path(sys.argv[1])
cfg = json.loads((root / 'configuration.shared.json').read_text())
repos = cfg['maven']['repositories']
ids = [r['id'] for r in repos]
for r in repos:
    assert r['visibility'] == 'PRIVATE', r['id']
    assert not r['redeployment'], r['id']
    assert r['storageProvider']['quota'].endswith('GB'), r['id']
    assert len(r['proxied']) == 1, f"{r['id']}: one upstream per repository, no merged group"
    for m in r['proxied']:
        assert m['reference'].startswith('https://'), r['id']
        assert m['store'] == (r['id'] != 'jitpack'), r['id']
        assert '.exe' in m['allowedExtensions'], r['id']
        # Reposilite matches allowedExtensions as a plain suffix, before it contacts upstream, so
        # '.gz' also covers '.tar.gz' while '.tgz' needs its own entry. Kotlin/Native resolves its
        # compiler distribution as a tar.gz Maven artifact, so a missing entry kills every
        # Kotlin/Native build with a fast 404.
        for name in ('kotlin-native-prebuilt-2.4.21-macos-aarch64.tar.gz', 'dist-1.0.tgz'):
            assert any(name.endswith(e) for e in m['allowedExtensions']), f"{r['id']}: {name}"
    assert r['storagePolicy'] == 'PRIORITIZE_UPSTREAM_METADATA' and r['metadataMaxAge'] > 0, r['id']
extensions = [r['proxied'][0]['allowedExtensions'] for r in repos]
assert all(e == extensions[0] for e in extensions), 'every upstream gets the same allowedExtensions'
assert cfg['authentication']['bruteForceProtection']['enabled']
assert not cfg['javadoc']['enabled']

site = (root / 'maven-cache.caddy').read_text()
assert 'method GET HEAD' in site
paths = re.search(r'^\s*path (.+)$', site, re.M).group(1).split()
assert paths == [f'/{i}/*' for i in ids], paths
assert 'reverse_proxy maven-cache:8080' in site
assert site.count('reverse_proxy') == 1 and 'respond 404' in site
assert '/api' not in site.split('handle @artifacts')[0].split('path ')[-1]

# /cached: what is already stored, without a token, safe as an extra Gradle repository. Caddy alone
# answers it (never Reposilite, so never a fetch or a 5xx), a .pom/.module only once cached-index.py
# has marked its module complete, never maven-metadata.xml, nothing outside repositories/, and every
# error a 404. test-cached-index.sh runs the rule in a real Caddy and Gradle.
cached = site.split('handle @cached {')[1].split('handle_errors')[0]
assert 'reverse_proxy' not in cached and 'browse' not in cached, cached
assert 'uri strip_prefix /cached' in cached and 'root * /srv/maven-cache/repositories' in cached
stored = [r['id'] for r in repos if r['proxied'][0]['store']]
assert re.search(r'^\s*path (/cached/.+)$', site, re.M).group(1).split() == [f'/cached/{i}/*' for i in stored]
alt = '(' + '|'.join(stored) + ')'
meta_rx = re.search(r'path_regexp meta (\S+)$', cached, re.M).group(1)
art_rx = re.search(r'@artifact path_regexp (\S+)$', cached, re.M).group(1)
assert meta_rx.startswith('^/' + alt + '/') and meta_rx.endswith(r'\.(pom|module)$'), meta_rx
assert art_rx.startswith('^/' + alt + '/'), art_rx
art_ext = art_rx.rsplit('\\.(', 1)[1].rstrip(')$').split('|')
assert sorted(art_ext + ['pom', 'module', 'xml']) == sorted(e.lstrip('.') for e in extensions[0]), art_ext
# The metadata answer is gated on the indexer's marker for that very file, tested in the index
# volume and never served from it: the only file_server roots are the store's repositories/.
complete = cached.split('@complete file {')[1].split('\n\t\t\t}')[0]
assert 'root /srv/maven-cache-index' in complete, complete
assert 'try_files /{re.meta.1}/{re.meta.2}{re.meta.3}.{re.meta.4}' in complete, complete
assert 'handle @complete {\n\t\t\t\tfile_server\n' in cached, cached
assert re.findall(r'^\s*root (?:\* )?(\S+)$', cached, re.M) == ['/srv/maven-cache/repositories', '/srv/maven-cache-index']
assert 'maven-cache-index' not in site.split('handle @cached {')[0].split('# /cached/')[1]
assert cached.count('respond 404') == 2 and cached.count('file_server') == 2
assert 'expression {http.request.orig_uri.path}.startsWith("/cached/")' in site.split('handle_errors')[1]
meta_re, art_re = re.compile(meta_rx), re.compile(art_rx)
for ok in ('/central/junit/junit/4.13.2/junit-4.13.2.pom', '/google/androidx/core/core/1.0/core-1.0.module'):
    assert meta_re.match(ok), ok
for ok in ('/central/junit/junit/4.13.2/junit-4.13.2.jar', '/central/junit/junit/4.13.2/junit-4.13.2.jar.sha1',
           '/central/org/x/kotlin-native-prebuilt/2.4.21/kotlin-native-prebuilt-2.4.21-macos-aarch64.tar.gz'):
    assert art_re.match(ok), ok
for bad in ('/jitpack/a/b/1/b-1.pom', '/jitpack/a/b/1/b-1.jar', '/central/', '/central/a/1/', '/reposilite.db',
            '/central/../reposilite.db', '/central/a/.tmp/b.jar', '/central/a/1/.b.jar', '/central/a/1/b.txt',
            '/central/b.jar', '/google/androidx/core/core/maven-metadata.xml'):
    assert not meta_re.match(bad) and not art_re.match(bad), bad

compose = (root / 'compose.yaml').read_text()
assert 'ports:' not in compose and 'network_mode: host' not in compose
# The indexer: no network, nothing writable but the index, the store read-only, pinned like the rest.
indexer = compose.split('\n  cached-index:\n')[1].split('\nnetworks:')[0]
for line in ('user: "977:977"', 'read_only: true', 'cap_drop: [ALL]', 'no-new-privileges:true', 'network_mode: none',
             '- data:/data:ro', '- index:/index\n', './cached-index.py:/opt/cached-index.py:ro',
             'entrypoint: [python3, -I, /opt/cached-index.py, /data/repositories, /index, --every,'):
    assert line in indexer, line
assert re.search(r'image: python:[0-9.]+-alpine[0-9.]*@sha256:[0-9a-f]{64}', indexer)
assert re.findall(r'^\s+- (\S+)$', indexer, re.M) == ['data:/data:ro', 'index:/index', './cached-index.py:/opt/cached-index.py:ro']
assert 'entrypoint: [chown, "977:977", /app/data, /index]' in compose
assert 'name: ${MAVEN_CACHE_INDEX_VOLUME:-maven-cache_index}' in compose
assert re.search(r'image: &image ghcr\.io/dzikoysk/reposilite:[0-9.]+@sha256:[0-9a-f]{64}', compose)
for line in ('user: "977:977"', 'read_only: true', 'cap_drop: [ALL]', 'no-new-privileges:true',
             './configuration.shared.json:/etc/reposilite/configuration.shared.json:ro',
             './private:/run/maven-cache:ro', 'name: maven-cache_edge'):
    assert line in compose, line
# No credential in the environment or the model: only the bootstrap file, and only at start.
opts = compose.split('REPOSILITE_OPTS: >-')[1].split('\n    #')[0]
assert '--token' not in opts and '--shared-configuration' in opts, opts
assert 'MAVEN_CACHE_ADMIN_TOKEN' not in compose

# Declared client tokens: read routes on real repositories, segment-anchored, never the admin name.
tokens = json.loads((root / 'tokens.example.json').read_text())
assert 'admin' not in tokens and 'bootstrap' not in tokens
for name, routes in tokens.items():
    assert re.fullmatch(r'[a-z0-9][a-z0-9-]*', name), name
    for route in routes:
        assert route.endswith('/') and route.strip('/') in ids, f'{name}: {route}'

prepare = (root / 'prepare.sh').read_text()
assert 'docker network create --internal maven-cache_edge' in prepare
assert 'volume=${MAVEN_CACHE_DATA_VOLUME:-maven-cache_data}' in prepare and 'docker volume create "$volume"' in prepare
assert 'index=${MAVEN_CACHE_INDEX_VOLUME:-maven-cache_index}' in prepare and 'docker volume create "$index"' in prepare
assert 'name: ${MAVEN_CACHE_DATA_VOLUME:-maven-cache_data}' in compose
# The live test removes its volume; it must never be the deployment's.
live = (root / 'test-maven-cache-live.sh').read_text()
assert 'export MAVEN_CACHE_DATA_VOLUME=maven-cache-test_data' in live and 'maven-cache_data' not in live
assert 'export MAVEN_CACHE_INDEX_VOLUME=maven-cache-test_index' in live and 'maven-cache_index' not in live
# sudo resets the environment: every sudo that runs Compose or prepare.sh must pass the volumes on.
for line in live.splitlines():
    if re.search(r'\bsudo\b.*\b(prepare|after-apply)\.sh', line):
        assert 'MAVEN_CACHE_DATA_VOLUME="$vol"' in line and 'MAVEN_CACHE_INDEX_VOLUME="$ivol"' in line, line
# The host runs uutils coreutils (Ubuntu 26.04), whose install rejects `-o 977` with no passwd entry;
# CI's GNU install accepts it, so only this check catches it before a deploy does.
for script in ('prepare.sh', 'after-apply.sh'):
    assert not re.search(r'\binstall\b[^\n]*\s-[og]\s', (root / script).read_text()), f'{script}: install -o/-g'
print('OK: maven cache is private, read-only at the edge and isolated')
PY
