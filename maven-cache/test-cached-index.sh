#!/usr/bin/env bash
# /cached answers a module's .module/.pom only once every file Gradle could then ask it for is stored
# (cached-index.py, maven-cache.caddy). Checked three ways on a fixture store:
#   1. the indexer's markers, case by case;
#   2. the real maven-cache.caddy, in a real Caddy (`caddy` on PATH, else the caddy:2 image), with
#      only the site address and the volume paths swapped;
#   3. real Gradle (`gradle` on PATH) resolving through /cached ahead of a second repository: an
#      incomplete module falls through to that repository and the build succeeds; a complete one
#      comes from /cached alone.
# Without Caddy or Gradle a part is skipped with a message, except under CI, where it fails.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work=$(mktemp -d)
pids=()
cleanup() {
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done
  docker rm -f cached-index-caddy >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
skip() { if [[ -n ${CI:-} ]]; then fail "$1 is needed under CI"; fi; echo "SKIP: $1 not available" >&2; }
store=$work/store/repositories index=$work/index up=$work/upstream
mkdir -p "$store" "$index" "$up"
reindex() { python3 -I "$here/cached-index.py" "$store" "$index" >/dev/null; }
marked() { [[ -f $index/$1 ]]; }

# fixture DIR GROUP_PATH NAME VERSION: a Gradle-published module, the shape Kotlin Multiplatform
# publishes for one target: a .klib, a -metadata.jar, -sources.jar (documentation) and a root
# module it names as its owner.
fixture() {
  python3 -I - "$@" <<'PY'
import json, os, sys
d, gp, name, ver = sys.argv[1:]
base = f'{d}/{gp}/{name}/{ver}'
os.makedirs(base, exist_ok=True)
stem = f'{name}-{ver}'
files = {f'{stem}.jar': b'PK-api-' * 40, f'{stem}-metadata.jar': b'PK-metadata-' * 30,
         f'{stem}-sources.jar': b'PK-sources-' * 20}
for f, body in files.items():
    open(f'{base}/{f}', 'wb').write(body)
def var(vname, category, usage, f):
    return {'name': vname, 'attributes': {'org.gradle.category': category, 'org.gradle.usage': usage,
            'org.gradle.dependency.bundling': 'external', 'org.gradle.libraryelements': 'jar'},
            'files': [{'name': f, 'url': f, 'size': len(files[f])}]}
module = {'formatVersion': '1.1',
          'component': {'group': 'ee.coo.test', 'module': name, 'version': ver},
          'createdBy': {'gradle': {'version': '8.14'}},
          'variants': [var('apiElements', 'library', 'java-api', f'{stem}.jar'),
                       var('runtimeElements', 'library', 'java-runtime', f'{stem}-metadata.jar'),
                       var('sourcesElements', 'documentation', 'java-runtime', f'{stem}-sources.jar')]}
open(f'{base}/{stem}.module', 'w').write(json.dumps(module, indent=2))
open(f'{base}/{stem}.pom', 'w').write(f'''<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <!-- do_not_remove: published-with-gradle-metadata -->
  <modelVersion>4.0.0</modelVersion>
  <groupId>ee.coo.test</groupId><artifactId>{name}</artifactId><version>{ver}</version>
</project>
''')
PY
}
g=ee/coo/test
fixture "$up" "$g" lib 1.0
fixture "$up" "$g" lib 2.0
lib1=$g/lib/1.0/lib-1.0 lib2=$g/lib/2.0/lib-2.0
c=$store/central
mkdir -p "$c/$g/lib/1.0" "$c/$g/lib/2.0"
# What a build that only compiled against lib leaves behind: metadata, the api jar, no -metadata.jar.
for f in lib-1.0.module lib-1.0.pom lib-1.0.jar; do cp "$up/$g/lib/1.0/$f" "$c/$g/lib/1.0/"; done
# lib 2.0 complete apart from its sources.
for f in lib-2.0.module lib-2.0.pom lib-2.0.jar lib-2.0-metadata.jar; do cp "$up/$g/lib/2.0/$f" "$c/$g/lib/2.0/"; done

# --- 1. the markers -------------------------------------------------------------------------------
reindex
marked "central/$lib1.module" && fail "incomplete module marked"
marked "central/$lib1.pom" && fail "pom of an incomplete Gradle module marked"
marked "central/$lib2.module" || fail "complete module (no sources) not marked"
marked "central/$lib2.pom" || fail "pom of a complete Gradle module not marked"
[[ -s $index/central/$lib2.module ]] && fail "marker is not empty"
# A truncated or still-growing file is not stored yet.
head -c 10 "$up/$lib1-metadata.jar" > "$c/$lib1-metadata.jar"
reindex
marked "central/$lib1.module" && fail "module marked with a file of the wrong size"
cp "$up/$lib1-metadata.jar" "$c/$lib1-metadata.jar"
reindex
marked "central/$lib1.module" || fail "module not marked once complete"
marked "central/$lib1.pom" || fail "pom not marked once its module is complete"
# A file going takes the marker with it.
rm "$c/$lib1-metadata.jar"
reindex
marked "central/$lib1.module" && fail "marker kept after a file was removed"
marked "central/$lib1.pom" && fail "pom marker kept after a file was removed"
[[ -d $index/central/$g/lib/1.0 ]] && fail "empty marker directory left behind"
# The module itself going takes both markers.
mv "$c/$lib2.module" "$work/lib2.module"
reindex
marked "central/$lib2.module" && fail "marker kept for a module no longer stored"
marked "central/$lib2.pom" && fail "Gradle-published pom marked without its module"
mv "$work/lib2.module" "$c/$lib2.module"
reindex
marked "central/$lib2.module" || fail "module not re-marked"

python3 -I - "$c" <<'PY'
import json, os, sys
c = sys.argv[1]
def put(rel, body):
    os.makedirs(os.path.dirname(f'{c}/{rel}'), exist_ok=True)
    open(f'{c}/{rel}', 'w' if isinstance(body, str) else 'wb').write(body)
def module(rel, variants):
    put(rel, json.dumps({'formatVersion': '1.1', 'variants': variants}))
f = lambda url, size=None: {'name': url.rsplit('/', 1)[-1], 'url': url, **({'size': size} if size else {})}
# A KMP root module: every variant elsewhere (available-at), no files of its own.
module('x/root/1/root-1.module', [{'name': 'iosArm64', 'available-at': {'url': '../../root-iosarm64/1/root-iosarm64-1.module',
       'group': 'x', 'module': 'root-iosarm64', 'version': '1'}}])
# A file outside the repository, a file /cached does not serve, an absolute URL, unparseable JSON.
put('x/esc/1/esc-1.jar', b'j'); put('x/so/1/so-1.jar', b'j'); put('x/so/1/so-1.so', b's'); put('x/abs/1/abs-1.jar', b'j')
module('x/esc/1/esc-1.module', [{'name': 'a', 'files': [f('../../../../google/esc-1.jar')]}])
module('x/so/1/so-1.module', [{'name': 'a', 'files': [f('so-1.jar'), f('so-1.so')]}])
module('x/abs/1/abs-1.module', [{'name': 'a', 'files': [f('https://repo.example/abs-1.jar')]}])
put('x/bad/1/bad-1.jar', b'j'); put('x/bad/1/bad-1.module', '{"variants": [')
# A file in a sibling directory, inside the repository, is fine; percent-encoding is decoded.
put('x/sib/other/sib-1.jar', b'jj'); put('x/sib/1/sib 1.jar', b'jjj')
module('x/sib/1/sib-1.module', [{'name': 'a', 'files': [f('../other/sib-1.jar', 2), f('sib%201.jar', 3)]}])
# Plain Maven: a POM beside its jar, a POM alone (a BOM, a parent, a version that lost).
put('x/plain/1/plain-1.pom', '<project/>'); put('x/plain/1/plain-1.jar', b'j')
put('x/lone/1/lone-1.pom', '<project/>')
put('x/aar/1/aar-1.pom', '<project/>'); put('x/aar/1/aar-1.aar', b'a')
# A Gradle-published POM whose .module was never stored.
put('x/nomod/1/nomod-1.pom', '<!-- do_not_remove: published-with-gradle-metadata --><project/>'); put('x/nomod/1/nomod-1.jar', b'j')
# Hidden and temporary paths, and metadata, are never marked.
put('x/.tmp/1/t-1.pom', '<project/>'); put('x/.tmp/1/t-1.jar', b'j')
put('x/hid/1/.hid-1.pom', '<project/>'); put('x/hid/1/.hid-1.jar', b'j')
put('x/meta/maven-metadata.xml', '<metadata/>')
PY
reindex
for ok in x/root/1/root-1.module x/sib/1/sib-1.module x/plain/1/plain-1.pom x/aar/1/aar-1.pom; do
  marked "central/$ok" || fail "$ok not marked"
done
for bad in x/esc/1/esc-1.module x/so/1/so-1.module x/abs/1/abs-1.module x/bad/1/bad-1.module x/lone/1/lone-1.pom \
           x/nomod/1/nomod-1.pom x/.tmp/1/t-1.pom x/hid/1/.hid-1.pom x/meta/maven-metadata.xml; do
  marked "central/$bad" && fail "$bad marked"
done
# Nothing in the index but markers for metadata files the store holds.
( cd "$index" && find . -type f | sed 's|^\./||' ) | while read -r m; do
  [[ $m == *.module || $m == *.pom ]] || fail "index holds $m"
  [[ -f $store/$m ]] || fail "index marks $m, which is not stored"
done
# The indexer serves exactly what the Caddy @artifact rule serves.
python3 -I - "$here" <<'PY'
import re, sys
from pathlib import Path
root = Path(sys.argv[1])
site = (root / 'maven-cache.caddy').read_text()
ns = {}
src = (root / 'cached-index.py').read_text()
exts = re.search(r"ARTIFACT_EXTENSIONS = \(([^)]*)\)", src).group(1)
repos = re.search(r"REPOSITORIES = \(([^)]*)\)", src).group(1)
art = re.search(r'@artifact path_regexp \^/\(([^)]*)\)/.*\\\.\(([^)]*)\)\$', site)
assert re.findall(r"'([^']+)'", repos) == art.group(1).split('|'), (repos, art.group(1))
assert re.findall(r"'([^']+)'", exts) == art.group(2).split('|'), (exts, art.group(2))
PY
echo "OK: index markers"

# --- 2. the real Caddy rule -----------------------------------------------------------------------
free_port() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
cport=$(free_port)
site=$work/Caddyfile
{ printf '{\n\tadmin off\n\tauto_https off\n}\n'
  sed -e "s|^maven\.coo\.ee {|http://127.0.0.1:$cport {|" -e '/import edge_common/d' \
      -e "s|/srv/maven-cache-index|$index|g" -e "s|/srv/maven-cache/|$work/store/|g" "$here/maven-cache.caddy"
} > "$site"
grep -q "^http://127.0.0.1:$cport {" "$site" || fail "site address not rewritten"
grep -v '^[[:space:]]*#' "$site" | grep -q '/srv/' && fail "a volume path was not rewritten"
caddy_bin=${CADDY:-$(command -v caddy || true)}
if [[ -n $caddy_bin ]]; then
  "$caddy_bin" run --config "$site" --adapter caddyfile >"$work/caddy.log" 2>&1 &
  pids+=($!)
elif docker info >/dev/null 2>&1; then
  docker run -d --name cached-index-caddy --network host -v "$work:$work" caddy:2 \
    caddy run --config "$site" --adapter caddyfile >/dev/null
else
  caddy_bin=none
fi
code() { curl -s -o /dev/null -w '%{http_code}' --path-as-is "http://127.0.0.1:$cport/cached/central/$1"; }
if [[ $caddy_bin == none ]]; then
  skip "caddy (or Docker)"
else
  for _ in $(seq 50); do [[ $(code x) == 404 ]] && break; sleep 0.2; done
  [[ $(code x) == 404 ]] || { cat "$work/caddy.log" >&2 2>/dev/null || docker logs cached-index-caddy >&2; fail "caddy did not start"; }
  reindex
  [[ $(code "$lib1.module") == 404 ]] || fail "cached: incomplete module served"
  [[ $(code "$lib1.pom") == 404 ]] || fail "cached: pom of an incomplete module served"
  [[ $(code "$lib1.jar") == 200 ]] || fail "cached: stored jar not served"
  [[ $(code "$lib2.module") == 200 ]] || fail "cached: complete module not served"
  [[ $(code "$lib2.pom") == 200 ]] || fail "cached: pom of a complete module not served"
  cp "$up/$lib1-metadata.jar" "$c/$lib1-metadata.jar"
  [[ $(code "$lib1.module") == 404 ]] || fail "cached: module served before the index marked it"
  reindex
  [[ $(code "$lib1.module") == 200 ]] || fail "cached: module not served once complete"
  rm "$c/$lib1-metadata.jar"; reindex
  [[ $(code "$lib1.module") == 404 ]] || fail "cached: module still served after a file was removed"
  [[ $(code x/plain/1/plain-1.pom) == 200 ]] || fail "cached: plain pom beside its jar"
  [[ $(code x/lone/1/lone-1.pom) == 404 ]] || fail "cached: lone pom"
  [[ $(code x/meta/maven-metadata.xml) == 404 ]] || fail "cached: metadata"
  # A marker without its stored file (a file removed between passes) is still a 404, never a 5xx.
  mkdir -p "$index/central/x/gone/1" && : > "$index/central/x/gone/1/gone-1.module"
  [[ $(code x/gone/1/gone-1.module) == 404 ]] || fail "cached: marker without a stored file not 404"
  rm -r "$index/central/x/gone"
  for p in "../../index/central/$lib2.module" "%2e%2e/%2e%2e/index/central/$lib2.module" "x/.tmp/1/t-1.jar"; do
    [[ $(code "$p") == 404 ]] || fail "cached: $p not 404"
  done
  [[ $(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$cport/cached/jitpack/$lib2.module") == 404 ]] || fail "cached: jitpack"
  echo "OK: Caddy serves metadata only for complete modules"
fi

# --- 3. real Gradle -------------------------------------------------------------------------------
gradle_bin=${GRADLE:-$(command -v gradle || true)}
if [[ $caddy_bin == none || -z $gradle_bin ]]; then
  skip "gradle (and caddy)"
else
  uport=$(free_port)
  python3 -I -m http.server --bind 127.0.0.1 --directory "$up" "$uport" >>"$work/upstream.log" 2>&1 &
  pids+=($!)
  for _ in $(seq 50); do curl -sf -o /dev/null "http://127.0.0.1:$uport/$lib1.pom" && break; sleep 0.2; done
  build() { # build VERSION: resolve lib:VERSION's runtime classpath through /cached, then upstream
    local p=$work/build-$1
    mkdir -p "$p"
    cat > "$p/settings.gradle.kts" <<EOF
rootProject.name = "consumer"
dependencyResolutionManagement {
  repositories {
    maven("http://127.0.0.1:$cport/cached/central") { isAllowInsecureProtocol = true }
    maven("http://127.0.0.1:$uport") { isAllowInsecureProtocol = true }
  }
}
EOF
    cat > "$p/build.gradle.kts" <<EOF
plugins { java }
dependencies { implementation("ee.coo.test:lib:$1") }
tasks.register("classpath") {
  val files = configurations.runtimeClasspath.get().incoming.artifacts.resolvedArtifacts
  doLast { files.get().forEach { println("CP " + it.file.name) } }
}
EOF
    : > "$work/upstream.log"
    GRADLE_USER_HOME=$work/gradle-home "$gradle_bin" -q -p "$p" --no-daemon classpath >"$p/out.log" 2>&1 ||
      { cat "$p/out.log" >&2; fail "gradle build of lib $1 failed"; }
  }
  # lib 1.0's .module is stored but its -metadata.jar is not: /cached 404s its metadata, Gradle takes
  # the module from the second repository, and the build succeeds.
  reindex
  build 1.0
  grep -qx 'CP lib-1.0-metadata.jar' "$work/build-1.0/out.log" || { cat "$work/build-1.0/out.log"; fail "lib 1.0 classpath"; }
  grep -q "GET /$lib1.module " "$work/upstream.log" || fail "lib 1.0 did not fall through to the next repository"
  # lib 2.0 is complete (bar its sources): it comes from /cached alone.
  build 2.0
  grep -qx 'CP lib-2.0-metadata.jar' "$work/build-2.0/out.log" || { cat "$work/build-2.0/out.log"; fail "lib 2.0 classpath"; }
  grep -q "lib/2.0" "$work/upstream.log" && fail "lib 2.0 was fetched upstream although /cached holds all of it"
  echo "OK: Gradle falls through for an incomplete module and uses /cached for a complete one"
fi
