# maven.coo.ee: private Maven cache

A caching proxy for the Maven repositories this project's builds and the preview server draw from,
run by [Reposilite](https://reposilite.com) 3.6 as the `maven-cache` Compose project. Builds that
point here fetch each artifact once from upstream; later fetches come from this host's disk, and
keep working while jitpack or a snapshot bucket is having a bad day.

| Path | Upstream |
| --- | --- |
| `/central` | `https://repo.maven.apache.org/maven2` |
| `/google` | `https://dl.google.com/dl/android/maven2` |
| `/gradle-plugins` | `https://plugins.gradle.org/m2` |
| `/jitpack` | `https://jitpack.io` |
| `/apollo-snapshots` | `https://storage.googleapis.com/apollo-snapshots/m2` |
| `/a8c` | `https://a8c-libs.s3.amazonaws.com/android` |

The last three are the preview server's default `SERVE_EXTRA_MAVEN_REPOS`.

## /cached: what is already cached, without a token

`https://maven.coo.ee/cached/<repository>/...` (`central`, `google`, `gradle-plugins`,
`apollo-snapshots`, `a8c`) serves, without a token, what the cache has already stored. It is meant to
be added ahead of a build's own repositories, and is built so that doing so can only help:

- **Every answer is a stored file or a 404.** Caddy serves it straight from Reposilite's data volume,
  mounted read-only (`maven-cache.caddy`); Reposilite never sees these requests, so
  nothing is ever fetched for them, and a cache outage is not a 5xx here. Any error under `/cached`
  is turned into a 404. Gradle moves on to its next repository on a 404 (and on a 401, 403, 429 or a
  refused connection), but fails the build on a 5xx or a hang.
- **A `.pom`/`.module` only for a complete module.** Gradle takes every file of a module from the
  repository that answered its metadata, and fails the build when one of them 404s there: it does
  not look in the next repository. Builds store partial modules all the time: a POM alone (a
  version that lost conflict resolution, a BOM, a parent), or a Kotlin Multiplatform target's
  `.module` and `.klib` without the `-metadata.jar` another build needs. So `/cached` answers a
  module's metadata only once `cached-index.py` has marked it complete (below); otherwise both its
  `.module` and `.pom` are 404 and Gradle takes the whole module from the build's own repositories.
- **Never `maven-metadata.xml`**, so dynamic versions and snapshots always resolve upstream; a stale
  copy could otherwise pin a snapshot.
- Only the `allowedExtensions` suffixes, no listing, no path segment starting with `.`, and only the
  `repositories/` directory: Reposilite's database, in the same volume, is unreachable. `GET` and
  `HEAD` only.

### The completeness index

Caddy cannot read a `.module`, so the `cached-index` service (`cached-index.py`) does. Once a minute
it walks the store and leaves an empty marker, in the `maven-cache_index` volume and at the same
path as the metadata file, for every `.module` and `.pom` `/cached` may answer; Caddy serves one
only when its marker exists (`try_files` in the index, `file_server` from the store). Each pass
recomputes the whole set and withdraws any marker that no longer holds, so a module is servable
within a minute of its last file being stored and stops being servable within a minute of one
going.

- **A `.module`** is complete when every file of every variant is stored, at the size the module
  declares, under a name `/cached` serves (a file outside the repository, or with an extension
  outside `allowedExtensions`, makes it incomplete). `available-at` variants point at another
  module, which Gradle resolves on its own through the build's repositories, and have no files of
  their own. Variants of category `documentation` (`-sources.jar`, androidx's
  `-versionMetadata.json`) are not required: CI never fetches them, so requiring them would leave
  almost no module servable, and IDEs fetch them leniently. A build that resolves sources strictly
  from `/cached` can still hit a 404; that is the one known gap.
- **A `.pom` with Gradle metadata** (a `.module` stored beside it, or the POM's
  `published-with-gradle-metadata` marker) is served only when that `.module` is. Served alone,
  Gradle would resolve the module from the POM: checked with Gradle 8.14, a module whose runtime
  variant ships a second jar came back with only the main jar on the runtime classpath, without
  ever asking the next repository.
- **A plain-Maven `.pom`** keeps the earlier rule: served when the `.jar`, `.aar` or `.klib` of the
  same name is stored beside it.

The index volume is separate from the store so the indexer cannot touch the store or Reposilite's
database: it mounts the store read-only and writes only the index, which Caddy mounts read-only and
never serves from. Reposilite never sees it. If the indexer stops, the last markers stay; a marker
whose file has gone is still a 404 (`file_server` finds nothing), so the worst case is a module
missing a file, which is why pruning (below) is followed by a pass. `test-cached-index.sh` checks
the index, the real Caddy rule and a real Gradle build that falls through to another repository.

What remains unsafe, besides documentation variants, is a plain-Maven module whose main artifact is
stored but a classifier a build also asks for is not (such as natives for a platform our builds
never use): with no `.module` there is no list of files to check, the request 404s and Gradle does
not look elsewhere. That is the earlier rule's gap, unchanged.

Builds get it from `yschimke/renovate-config`'s `gradle-central-mirror` action, which installs
`gradle-repos/coo-maven-cached.init.gradle`: it adds the `/cached` repositories ahead of the settings
repositories once a 3-second probe sees `/cached` answer, and opts out with `COO_MAVEN_CACHED=false`.

The token paths (`/central`, `/google`, ...) are unchanged: Reposilite, with a token.

## Why Reposilite

| Option | Verdict |
| --- | --- |
| **Reposilite 3.6** | Chosen. One small JVM process (fits in 384 MB heap) with SQLite, no external database. Proxies and stores upstream repositories, private repositories with per-path read tokens, brute-force protection, and a configuration file that can be mounted read-only. Apache-2.0, actively released. |
| Sonatype Nexus Repository CE | Wants 2-4 GB of RAM on a box whose memory goes to render daemons. Community Edition now caps components and daily requests. More product than a cache needs. |
| JFrog Artifactory OSS | Heavier still, and recommends PostgreSQL. Same mismatch. |
| Apache Archiva | Retired by Apache in 2024. |
| Caddy or nginx `proxy_cache` | Least code, but caches by URL with no notion of Maven metadata (stale `maven-metadata.xml` or none cached), no per-repository tokens, and no good answer for snapshots or upstream redirects. |
| Gradle build cache node | A different thing: caches task outputs, not dependencies. Complementary, not a substitute. |

## Security model

- **Every repository is private.** Nothing is fetched without a token, so the host is not an open
  proxy anyone can use to fill its disk or spend its bandwidth. `/cached` (above) serves what is
  already stored without one, from disk, and never fetches.
- **Read-only.** No repository accepts deploys, no token gets `w`, and the edge forwards only `GET`
  and `HEAD` on the six repository paths. The dashboard, `/api` (tokens, console, settings) and
  every other route answer 404 from Caddy.
- **One repository per upstream, no merged group.** A client asks for the upstreams it already
  trusts, by path, and keeps its own repository content filters. A merged group would quietly add
  jitpack (which builds any public GitHub repository on demand) to every build that uses it, which
  invites dependency confusion.
- **Only build artifacts are proxied.** Every upstream carries the same `allowedExtensions`
  allowlist (`.jar .war .aar .pom .xml .module .klib .zip .gz .tgz .exe`, the four checksums and
  `.asc`), so the host cannot be used to cache arbitrary files. Reposilite matches an entry as a
  plain suffix and rejects before contacting upstream, which makes a missing extension look like an
  upstream 404 in about 100 ms. `.gz` therefore also covers `.tar.gz` — how Kotlin/Native resolves
  its `kotlin-native-prebuilt` compiler distribution — while `.tgz` needs the separate entry it has.
  Keep the six lists identical: a client picks a repository by path, and an extension allowed on one
  upstream but not another fails per dependency rather than outright.
- **Tokens are scoped by path.** A CI token gets `r` on the routes it needs, nothing more.
- **Brute-force protection** bans an address for 15 minutes after 10 failed logins. Caddy replaces
  any client-sent `X-Forwarded-For`, and Reposilite is only reachable through Caddy, so the address
  is the real one.
- **Configuration is read-only.** `configuration.shared.json` is mounted `:ro` and Reposilite
  treats a file-backed shared configuration as immutable. It must also stay readable by uid 977:
  a mode-600 copy crash-loops the container with `AccessDeniedException` before it opens a port.
- **Container.** Runs as uid 977, read-only root filesystem, all capabilities dropped,
  `no-new-privileges`, memory/CPU/pid limits, image pinned by digest. A one-shot `init-data` holds
  only `CHOWN`, has no network, and exists to hand the data and index volumes to uid 977.
  `cached-index` is the same, with no network at all, the store mounted read-only and only the index
  writable.
- **Data volume.** `maven-cache_data` is created by `prepare.sh` and is external to both Compose
  projects, like the edge network, so Caddy can mount it read-only for `/cached` and no `down`
  here removes it from under Caddy. A volume an earlier Compose deploy created is adopted as is.
  `maven-cache_index`, the `/cached` index, is created and mounted the same way.
- **Network.** No published ports. Caddy reaches it over `maven-cache_edge`, an internal network
  with nothing else on it; Reposilite's outbound fetches leave over its own `egress` bridge. It
  cannot address the host's other containers.
- **Disk.** Each repository has a fixed quota (Central 20 GB, Google 10 GB, the plugin portal and
  jitpack 2 GB each, the other two 1 GB): 36 GB at most. Check `df -h /var/lib/docker` before
  enabling. Reposilite does not evict, so a full repository stops storing and serves misses as 404
  until it is pruned (below). Kotlin/Native's `kotlin-native-prebuilt` is about 290 MB per
  host platform per Kotlin version, so Central's 20 GB goes further than the rest: check
  `du -sh` (below) before adding Kotlin/Native lanes on more platforms.
- **No standing secret.** Nothing in `compose.yaml`, the environment or a rendered model holds a
  credential. Every token, the admin one included, is a persistent token stored hashed in the data
  volume's SQLite database. Their secrets are kept on the host only, in the mode-700
  directory given to `after-apply.sh`. Reposilite takes a manager token only as a
  `--token` argument, so that is used once, from a `private/bootstrap_token` that exists for about
  a minute, to create the admin token. Secrets reach the console API over stdin and with
  `--silent`, so they appear in no process list and no `docker logs`.

## Freshness

Every stored `maven-metadata.xml` is refetched from upstream once it is older than the repository's
`metadataMaxAge` (10 minutes; 1 minute for `apollo-snapshots`), so new releases, `latest.release`
and `1.+` keep moving. Release artifacts are immutable and stored for good. `apollo-snapshots`
publishes timestamped (unique) snapshot files, which never change once written. jitpack rebuilds
`-SNAPSHOT` and branch versions under fixed file names, so `/jitpack` is proxied without storing:
it gives jitpack builds one authenticated URL, not an offline copy. `test-maven-cache-live.sh`
checks the metadata refresh, in CI.

## Running it

maven.coo.ee is deployed from a private repository, which holds a copy of the files below at a commit
whose tests passed here, and its own `tokens.json`, host names and secrets. Change them here, not there.
`compose.yaml`, `prepare.sh`, `after-apply.sh`, `cached-index.py`, `configuration.shared.json` and
`maven-cache.caddy` are that copy; their comments name paths in that repository
(`deploy/maven-cache`, `deploy/sync`, `deploy/image`).

1. `prepare.sh` creates the internal `maven-cache_edge` network, the data and index volumes, and `private/`.
2. `docker compose up -d --wait` starts the stack.
3. `after-apply.sh SECRETS_DIR` bootstraps the admin token when there is none, then makes the tokens match
   `tokens.json` (see `tokens.example.json`): each declared token gets exactly its read routes, and any
   other is revoked. Secrets are generated on first use and stay in `SECRETS_DIR`.
4. A Caddy on `maven-cache_edge`, with both volumes mounted read-only, imports `maven-cache.caddy`. It
   expects a snippet named `edge_common`.

Keep the trailing `/` on routes: matching is by prefix, and `/central/` cannot also match a future
`/central-snapshots`.

## Tests

- `test-maven-cache.sh` checks the configuration, in under a second.
- `test-cached-index.sh` checks the index, the Caddy rule and a real Gradle build.
- `test-maven-cache-live.sh` runs the whole stack. It needs Docker, sudo and the internet.

`.github/workflows/maven-cache.yml` runs all three when this directory changes.

## Client configuration

Gradle (`settings.gradle.kts`), with `cooMavenUser` (the token name) and `cooMavenToken` in `~/.gradle/gradle.properties`
or `ORG_GRADLE_PROJECT_cooMavenUser`/`ORG_GRADLE_PROJECT_cooMavenToken` in CI, one block per
repository:

```kotlin
maven("https://maven.coo.ee/google") {
    credentials {
        username = providers.gradleProperty("cooMavenUser").get()
        password = providers.gradleProperty("cooMavenToken").get()
    }
}
```

Maven (`~/.m2/settings.xml`): a `<server>` with the token name as username and secret as password,
and the repository URL in a profile or as a `<mirror>` of `central` only.
