#!/usr/bin/env bash
# Run by deploy/sync/sync.sh after it applies maven-cache, and by CI's live test. Idempotent:
#   1. the admin token works, bootstrapping it on the first run or after the data volume was lost;
#   2. every token in tokens.json exists with exactly its read routes; any other token is revoked.
# Secrets live in SECRETS_DIR (sync passes a directory only root can read): admin_token and tokens/<name>. They never reach the repository, the
# container's environment, a process list or a log: curl reads credentials and bodies from stdin.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
secrets=${1:?usage: after-apply.sh SECRETS_DIR}
cd "$here"
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-maven-cache}
log() { echo "maven-cache: $*"; }
install -d -m 700 "$secrets" "$secrets/tokens"
install -d -m 700 private
chown 977:977 private

up() { docker compose up -d --wait --wait-timeout 180 "$@" reposilite >/dev/null; }
# api USER SECRET METHOD PATH [BODY]
api() {
  { printf 'user = "%s:%s"\n' "$1" "$2"
    [[ -n ${5:-} ]] && printf 'data-binary = "%s"\nheader = "Content-Type: application/json"\n' "${5//\"/\\\"}"
    true; } | docker compose exec -T reposilite curl -s -K - -X "$3" "http://localhost:8080$4"
}
secret() { # secret FILE: the stored secret, generating it on first use
  [[ -s $1 ]] || (umask 077; openssl rand -hex 32 > "$1")
  cat "$1"
}

admin_file=$secrets/admin_token
admin_ok() { [[ -s $admin_file ]] && api admin "$(cat "$admin_file")" GET /api/tokens | jq -e 'type == "array"' >/dev/null 2>&1; }
up
if ! admin_ok; then
  # Reposilite takes a manager token only as a --token argument, an in-memory token for one run:
  # the entrypoint reads it from private/bootstrap_token, which exists only for the next minute.
  log "bootstrapping the admin token"
  admin=$(secret "$admin_file")
  bootstrap=$(openssl rand -hex 32)
  trap 'rm -f private/bootstrap_token' EXIT
  (umask 377; printf '%s' "$bootstrap" > private/bootstrap_token)
  chown 977:977 private/bootstrap_token
  up --force-recreate
  api bootstrap "$bootstrap" POST /api/console/execute "token-generate --silent --secret=$admin admin m" |
    jq -e '.status == "SUCCEEDED"' >/dev/null || { log "creating the admin token failed" >&2; exit 1; }
  rm -f private/bootstrap_token
  up --force-recreate
  admin_ok || { log "the admin token does not work after the bootstrap" >&2; exit 1; }
fi
admin=$(cat "$admin_file")

# Declared tokens: one upsert each sets the secret and the exact route set together.
for name in $(jq -r 'keys[]' tokens.json); do
  secret "$secrets/tokens/$name" >/dev/null
  body=$(jq -c --arg name "$name" --rawfile secret "$secrets/tokens/$name" \
    '{type: "PERSISTENT", secret: ($secret | rtrimstr("\n")), routes: [.[$name][] | {path: ., permissions: ["r"]}]}' tokens.json)
  api admin "$admin" PUT "/api/tokens/$name" "$body" | jq -e --arg name "$name" '.accessToken.name == $name' >/dev/null ||
    { log "upserting token $name failed" >&2; exit 1; }
done
# Anything else, apart from admin, is revoked. Its stored secret is kept, so a rollback, or declaring
# the token again, restores the same credential rather than locking its client out.
for name in $(api admin "$admin" GET /api/tokens | jq -r '.[].name'); do
  [[ $name == admin || $name == bootstrap ]] && continue
  jq -e --arg name "$name" 'has($name)' tokens.json >/dev/null && continue
  log "revoking token $name (not in tokens.json)"
  api admin "$admin" DELETE "/api/tokens/$name" >/dev/null
done
log "tokens: admin $(jq -r 'keys | join(" ")' tokens.json)"
