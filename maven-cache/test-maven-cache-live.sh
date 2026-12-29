#!/usr/bin/env bash
# Run the real maven-cache stack the way sync deploys it (prepare.sh, compose up, after-apply.sh) and
# check what a unit test cannot: the admin bootstrap, token reconciliation and its idempotence,
# recovery after the data volume is lost, fetches from every kind of upstream, metadata refresh, and
# that no secret is left in the environment, arguments, inspect output or log. Needs Docker, sudo
# and the internet; CI runs it. Uses the Compose project `maven-cache-test` and removes all it made.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here"
export COMPOSE_PROJECT_NAME=maven-cache-test
# tokens.json is the deployment's own; without one, the example stands in for this run.
example=
[[ -f tokens.json ]] || { cp tokens.example.json tokens.json; example=1; }
# Its own store, never the deployment's, because cleanup and recovery below remove it.
export MAVEN_CACHE_DATA_VOLUME=maven-cache-test_data
export MAVEN_CACHE_INDEX_VOLUME=maven-cache-test_index
vol=$MAVEN_CACHE_DATA_VOLUME ivol=$MAVEN_CACHE_INDEX_VOLUME
image=$(sed -n 's/^ *image: &image //p' compose.yaml)
state=$(mktemp -d)
fail() { echo "FAIL: $*" >&2; docker compose logs --tail 80 reposilite >&2 || true; exit 1; }
cleanup() {
  docker rm -f maven-edge-test >/dev/null 2>&1 || true
  docker compose down -v --remove-orphans >/dev/null 2>&1 || true
  docker volume rm "$vol" "$ivol" >/dev/null 2>&1 || true
  docker network rm maven-cache_edge >/dev/null 2>&1 || true
  sudo rm -rf private "$state"
  if [[ -f $state.tokens ]]; then mv "$state.tokens" tokens.json; fi
  if [[ -n $example ]]; then rm -f tokens.json; fi
}
trap cleanup EXIT

after_apply() { sudo env COMPOSE_PROJECT_NAME="$COMPOSE_PROJECT_NAME" MAVEN_CACHE_DATA_VOLUME="$vol" MAVEN_CACHE_INDEX_VOLUME="$ivol" bash after-apply.sh "$state/maven-cache"; }
secret() { sudo cat "$state/maven-cache/$1"; }
# Over the edge network, as Caddy reaches it.
edge() { docker run --rm --network maven-cache_edge --entrypoint curl "$image" -s "$@"; }
code() { edge -o /dev/null -w '%{http_code}' "$@"; }
url=http://maven-cache:8080
# grep that reads all its input: `| grep -q` exits early and, under pipefail, fails or hides the writer.
has() { grep "$@" >/dev/null; }

sudo env MAVEN_CACHE_DATA_VOLUME="$vol" MAVEN_CACHE_INDEX_VOLUME="$ivol" bash prepare.sh
docker network inspect maven-cache_edge --format '{{.Internal}}' | has -x true || fail "edge network not internal"
docker volume inspect "$vol" >/dev/null || fail "data volume not created"
docker volume inspect "$ivol" >/dev/null || fail "index volume not created"
sudo env MAVEN_CACHE_DATA_VOLUME="$vol" MAVEN_CACHE_INDEX_VOLUME="$ivol" bash prepare.sh # idempotent
docker compose up -d --wait --wait-timeout 180 || fail "stack did not become healthy"

after_apply | tee "$state/first.log"
grep -q "bootstrapping the admin token" "$state/first.log" || fail "first run did not bootstrap"
sudo test ! -e private/bootstrap_token || fail "bootstrap token left behind"
admin=$(secret admin_token)
ci=$(secret tokens/ci)
[[ $(code -u "admin:$admin" "$url/api/tokens") == 200 ]] || fail "admin token"

# Idempotent: nothing re-bootstrapped, no secret rotated.
after_apply | tee "$state/second.log"
grep -q bootstrapping "$state/second.log" && fail "second run bootstrapped again"
[[ $(secret tokens/ci) == "$ci" ]] || fail "ci secret rotated"

# A token nobody declared is revoked.
printf 'user = "admin:%s"\ndata-binary = "{\\"type\\":\\"PERSISTENT\\",\\"secret\\":\\"x\\"}"\nheader = "Content-Type: application/json"\n' "$admin" |
  docker compose exec -T reposilite curl -s -o /dev/null -K - -X PUT http://localhost:8080/api/tokens/stray
after_apply | has "revoking token stray" || fail "stray token not revoked"
[[ $(code -u stray:x "$url/central/junit/junit/4.13.2/junit-4.13.2.pom") == 401 ]] || fail "stray token still works"

# A deploy that drops ci, rolled back: sync re-runs after-apply from the old tree, and ci must come back
# with the same secret its clients hold.
cp tokens.json "$state.tokens"
echo '{}' > tokens.json
after_apply | has "revoking token ci" || fail "ci not revoked when undeclared"
[[ $(code -u "ci:$ci" "$url/google/androidx/core/core/1.13.1/core-1.13.1.pom") == 401 ]] || fail "revoked ci still works"
mv "$state.tokens" tokens.json
after_apply >/dev/null
[[ $(code -u "ci:$ci" "$url/google/androidx/core/core/1.13.1/core-1.13.1.pom") == 200 ]] || fail "rollback did not restore ci"

# Access: anonymous refused, ci only on its routes.
[[ $(code "$url/central/junit/junit/4.13.2/junit-4.13.2.pom") == 401 ]] || fail "anonymous read allowed"
[[ $(code -u "ci:$ci" "$url/jitpack/com/github/PhilJay/MPAndroidChart/v3.1.0/MPAndroidChart-v3.1.0.pom") == 403 ]] ||
  fail "ci reads a repository tokens.json does not grant"

# One artifact per upstream kind; Central's bytes must match Central's own checksum.
sha=$(edge -u "ci:$ci" "$url/central/junit/junit/4.13.2/junit-4.13.2.jar" | sha1sum | cut -c1-40)
[[ $sha == "$(curl -sf https://repo.maven.apache.org/maven2/junit/junit/4.13.2/junit-4.13.2.jar.sha1 | cut -c1-40)" ]] ||
  fail "Central jar checksum: $sha"
# The tar.gz is the regression test for allowedExtensions: Reposilite rejects on suffix before it
# contacts upstream, and a missing entry fails every Kotlin/Native build (kotlin-native-prebuilt is
# a tar.gz Maven artifact, 290 MB; this 126 KB one exercises the same path).
for p in central/com/google/protobuf/protoc/3.25.5/protoc-3.25.5-linux-x86_64.exe \
         central/org/graalvm/truffle/truffle-nfi-native-linux-amd64/24.2.1/truffle-nfi-native-linux-amd64-24.2.1.tar.gz \
         google/androidx/core/core/1.13.1/core-1.13.1.aar \
         gradle-plugins/org/jetbrains/kotlin/jvm/org.jetbrains.kotlin.jvm.gradle.plugin/2.0.21/org.jetbrains.kotlin.jvm.gradle.plugin-2.0.21.pom; do
  [[ $(code -u "ci:$ci" "$url/$p") == 200 ]] || fail "$p"
done
[[ $(code -u "admin:$admin" "$url/jitpack/com/github/PhilJay/MPAndroidChart/v3.1.0/MPAndroidChart-v3.1.0.pom") == 200 ]] ||
  fail "jitpack"
data() { docker compose exec -T reposilite sh -c "$1"; }
data 'test -f /app/data/repositories/central/junit/junit/4.13.2/junit-4.13.2.jar' || fail "Central jar not stored"
data 'test -f /app/data/repositories/central/org/graalvm/truffle/truffle-nfi-native-linux-amd64/24.2.1/truffle-nfi-native-linux-amd64-24.2.1.tar.gz' ||
  fail "Central tar.gz not stored"
data 'test ! -e /app/data/repositories/jitpack/com' || fail "jitpack content was stored"

# The edge: maven-cache.caddy run in a real Caddy on the edge network, with only the site address and
# the shared edge snippet swapped for a plain port.
site=$state/edge.Caddyfile
sed -e 's/^maven\.coo\.ee {/:8081 {/' -e '/import edge_common/d' maven-cache.caddy > "$site"
grep -q '^:8081 {' "$site" || fail "site address not rewritten"
docker run -d --name maven-edge-test --network maven-cache_edge --network-alias maven-edge \
  -v "$vol:/srv/maven-cache:ro" -v "$ivol:/srv/maven-cache-index:ro" -v "$site:/etc/caddy/Caddyfile:ro" \
  caddy:2 >/dev/null
e=http://maven-edge:8081
# One pass of the indexer now, rather than waiting for its next minute.
reindex() { docker compose exec -T cached-index python3 -I /opt/cached-index.py /data/repositories /index >/dev/null; }
docker compose logs cached-index | has -E "cached-index: [0-9]+ servable" || fail "indexer not running"
for _ in $(seq 30); do [[ $(code "$e/") == 404 ]] && break; sleep 1; done
# The token paths are Reposilite's, as before: anonymous is 401, a token fetches.
[[ $(code "$e/central/junit/junit/4.13.2/junit-4.13.2.pom") == 401 ]] || fail "edge: anonymous token path not 401"
# /cached: stored files without a token, byte for byte.
sha=$(edge "$e/cached/central/junit/junit/4.13.2/junit-4.13.2.jar" | sha1sum | cut -c1-40)
[[ $sha == "$(curl -sf https://repo.maven.apache.org/maven2/junit/junit/4.13.2/junit-4.13.2.jar.sha1 | cut -c1-40)" ]] ||
  fail "cached: stored Central jar ($sha)"
# Only the jar was fetched above; store its POM too, then /cached serves the POM beside its jar.
# A plain-Maven POM is marked by the indexer's next pass.
[[ $(code -u "ci:$ci" "$e/central/junit/junit/4.13.2/junit-4.13.2.pom") == 200 ]] || fail "token fetch of the junit pom"
reindex
[[ $(code "$e/cached/central/junit/junit/4.13.2/junit-4.13.2.pom") == 200 ]] || fail "cached: pom beside its jar"
# androidx publishes Gradle metadata: its POM and .module are served once the .module and every file
# it lists bar documentation (sources, versionMetadata.json) are stored.
core=google/androidx/core/core/1.13.1/core-1.13.1
[[ $(code "$e/cached/$core.aar") == 200 ]] || fail "cached: stored aar"
[[ $(code "$e/cached/$core.pom") == 404 ]] || fail "cached: Gradle-published pom served without its .module"
[[ $(code -u "ci:$ci" "$e/$core.module") == 200 ]] || fail "token fetch of the core module"
reindex
[[ $(code "$e/cached/$core.module") == 200 ]] || fail "cached: complete module"
[[ $(code "$e/cached/$core.pom") == 200 ]] || fail "cached: pom of a complete module"
# The Kotlin Multiplatform case that broke builds: a target's .module and .klib stored, its
# -metadata.jar not. Both metadata files 404 (Gradle takes the module elsewhere) until it is stored,
# and again once it goes.
kmp=central/io/ktor/ktor-http-iosarm64/3.6.3/ktor-http-iosarm64-3.6.3
for f in .module .pom .klib; do [[ $(code -u "ci:$ci" "$e/$kmp$f") == 200 ]] || fail "token fetch of $kmp$f"; done
reindex
[[ $(code "$e/cached/$kmp.klib") == 200 ]] || fail "cached: stored klib"
[[ $(code "$e/cached/$kmp.module") == 404 ]] || fail "cached: incomplete KMP module served"
[[ $(code "$e/cached/$kmp.pom") == 404 ]] || fail "cached: pom of an incomplete KMP module served"
[[ $(code -u "ci:$ci" "$e/$kmp-metadata.jar") == 200 ]] || fail "token fetch of the metadata jar"
reindex
[[ $(code "$e/cached/$kmp.module") == 200 ]] || fail "cached: complete KMP module (no sources) not served"
[[ $(code "$e/cached/$kmp.pom") == 200 ]] || fail "cached: pom of a complete KMP module not served"
data "rm /app/data/repositories/$kmp-metadata.jar"
reindex
[[ $(code "$e/cached/$kmp.module") == 404 ]] || fail "cached: KMP module still served after a file went"
# A POM stored without its jar (as for a version that lost conflict resolution) is a 404: Gradle would
# otherwise take the jar from /cached too, and fail on its 404.
loser=central/junit/junit/4.12/junit-4.12
[[ $(code -u "ci:$ci" "$e/$loser.pom") == 200 ]] || fail "token fetch of a lone pom"
data "test -f /app/data/repositories/$loser.pom && test ! -e /app/data/repositories/$loser.jar" || fail "lone pom not stored alone"
[[ $(code "$e/cached/$loser.pom") == 404 ]] || fail "cached: pom without its jar served"
# Never metadata, never a miss fetched, never a 401/5xx.
[[ $(code "$e/cached/google/androidx/core/core/maven-metadata.xml") == 404 ]] || fail "cached: metadata served"
miss=central/junit/junit/4.11/junit-4.11.pom
[[ $(code "$e/cached/$miss") == 404 ]] || fail "cached: miss not 404"
[[ $(code -u "ci:$ci" "$e/cached/$miss") == 404 ]] || fail "cached: a token made /cached fetch"
data "test ! -e /app/data/repositories/$miss" || fail "cached: a miss was fetched and stored"
for p in jitpack/com/github/PhilJay/MPAndroidChart/v3.1.0/MPAndroidChart-v3.1.0.pom central/junit/junit/4.13.2/ \
         central/../reposilite.db central/%2e%2e/reposilite.db central/junit/%2e%2e/%2e%2e/%2e%2e/reposilite.db reposilite.db; do
  [[ $(code --path-as-is "$e/cached/$p") == 404 ]] || fail "cached: $p not 404"
done
[[ $(code -X POST "$e/cached/central/junit/junit/4.13.2/junit-4.13.2.jar") == 404 ]] || fail "cached: POST not 404"
# With Reposilite down, /cached still serves what is stored and 404s the rest; the token paths 502.
docker compose stop reposilite >/dev/null
[[ $(code "$e/cached/central/junit/junit/4.13.2/junit-4.13.2.jar") == 200 ]] || fail "cached: needs Reposilite"
[[ $(code "$e/cached/$miss") == 404 ]] || fail "cached: miss not 404 with Reposilite down"
docker compose start reposilite >/dev/null
for _ in $(seq 60); do [[ $(code -u "ci:$ci" "$url/central/junit/junit/4.13.2/junit-4.13.2.pom") == 200 ]] && break; sleep 2; done

# Stored metadata is served while younger than metadataMaxAge and refetched once older.
m=google/androidx/core/core/maven-metadata.xml
edge -u "ci:$ci" -o /dev/null "$url/$m"
data "printf stale > /app/data/repositories/$m"
[[ $(edge -u "ci:$ci" "$url/$m") == stale ]] || fail "fresh metadata not served from the store"
data "touch -d '2 hours ago' /app/data/repositories/$m"
edge -u "ci:$ci" "$url/$m" | has '<metadata' || fail "expired metadata not refetched"

# No secret in the inspect output, the java process or the log.
docker inspect "$(docker compose ps -q reposilite)" | has -e "$admin" -e "$ci" && fail "secret in docker inspect"
data 'cat /proc/1/cmdline /proc/1/environ' | tr '\0' '\n' | has -e --token -e "$admin" && fail "secret in java's args or env"
docker compose logs reposilite 2>&1 | has -e "$admin" -e "$ci" && fail "a secret reached the log"

# Losing the data volume loses the hashed tokens; the next run restores them with the same secrets.
docker rm -f maven-edge-test >/dev/null
docker compose down -v >/dev/null
docker volume rm "$vol" >/dev/null
sudo env MAVEN_CACHE_DATA_VOLUME="$vol" MAVEN_CACHE_INDEX_VOLUME="$ivol" bash prepare.sh
docker compose up -d --wait --wait-timeout 180 || fail "stack did not come back"
after_apply | has "bootstrapping the admin token" || fail "no re-bootstrap after the volume was lost"
[[ $(code -u "ci:$ci" "$url/google/androidx/core/core/1.13.1/core-1.13.1.pom") == 200 ]] || fail "ci secret changed on recovery"

echo "OK: bootstrap, idempotent token reconcile, revoke, rollback, recovery, all upstreams, metadata refresh, no secret left behind"
