#!/usr/bin/env bash
# Prerequisites sync creates before it loads or validates any model (deploy/sync/sync.sh runs it
# from the commit being deployed, dry runs included). Idempotent; creates only what is missing.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# The edge network belongs to neither Compose project, so no `down` can remove it from under Caddy,
# which cannot start without it once it routes maven.coo.ee.
docker network inspect maven-cache_edge >/dev/null 2>&1 ||
  docker network create --internal maven-cache_edge >/dev/null
# The store is shared the same way: Caddy mounts it read-only to serve stored files.
# MAVEN_CACHE_DATA_VOLUME is set only by test-maven-cache-live.sh, to keep its own volume apart.
volume=${MAVEN_CACHE_DATA_VOLUME:-maven-cache_data}
docker volume inspect "$volume" >/dev/null 2>&1 ||
  docker volume create "$volume" >/dev/null
# The /cached index (cached-index.py), likewise: Caddy mounts it read-only, so it must exist first.
index=${MAVEN_CACHE_INDEX_VOLUME:-maven-cache_index}
docker volume inspect "$index" >/dev/null 2>&1 ||
  docker volume create "$index" >/dev/null
# Where after-apply.sh leaves the one-time bootstrap token: readable by the container's uid 977 only.
# chown, not `install -o`: the host's uutils install rejects a numeric uid that has no passwd entry.
install -d -m 700 "$here/private"
chown 977:977 "$here/private"
