# `coo.ee/env` — composable environment bootstrapper

A [gitignore.io](https://www.toptal.com/developers/gitignore)-style service for
**dev environments** instead of `.gitignore` files. You ask for a set of
modules in the URL and get back a single `bash` script that installs them:

```bash
curl -fsSL https://env.coo.ee/java,android | bash
```

Like gitignore.io's `/api/java,android`, the path is a comma-separated list of
modules. The service renders a script by concatenating a fixed preamble with
each requested module and streaming the result.

This repo is the standalone home of the service (extracted from
[`yschimke/skills`](https://github.com/yschimke/skills)). The dynamic renderer
is **live** at [`env.coo.ee`](https://env.coo.ee/java,android) (see
[`api/`](./api)), rendered on demand from the [`modules/`](./modules) fragments:

```bash
curl -fsSL https://env.coo.ee/java,android | bash
```

## How provisioning works

Run the generated Bash script as the user who will use the tools. It checks
installed commands, requested versions and known SDK locations first. The
bootstrap needs Bash 4+, curl and standard Unix tools. It requires no daemon
or system package manager. Linux is the primary target.

For missing runtimes and `tools[...]`, the script downloads a pinned
[mise](https://mise.jdx.dev/) binary from GitHub, verifies its SHA-256 digest
and installs it under `${XDG_DATA_HOME:-~/.local/share}/coo-ee`. It resolves
tools in that private directory without changing global version selections.
Allow GitHub release downloads and the upstream hosts for each requested
runtime. Some tools require compilers or development headers. Only request
tools you trust. The plugin-only installer does not bootstrap mise.

The script gets as far as it can, then reports everything that went wrong in
one list at the end. Prerequisites run first, and a failed one blocks only the
modules that cannot install without it: `android` needs `java`,
`android-emulator` needs `android`, and `playwright` needs `node`. Even then a
dependant still runs when what it needs is there, for example when one JDK of
two failed. Inside a module, one JDK, SDK package, tool or repository that fails
does not stop the others.

The list at the end has two parts:

- **Errors**: something the request named did not arrive. The exit status is
  nonzero and the run is not recorded as successful. New shells still load
  whatever did install.
- **Optional extras missing**: for example `build-brief`, the
  `android-simulator` CLI, or a dependency cache that could not be warmed. The
  exit status stays zero, because a nonzero one can stop a cloud session from
  starting. Set `COOEE_STRICT=1` to fail on these too.

The list is kept in `~/.config/coo-ee/problems` until the next run. Source
`~/.config/coo-ee/env.sh` to use the resulting paths in a new shell.

The previous package backends and their URL flags have been removed. Replace
package attribute names with mise registry names. Existing external package
stores and profiles are left in place.

## Modules

| Module | What it provides |
| --- | --- |
| `base` | Implicit agent permissions and activation metadata |
| `java` | JDKs, Gradle configuration and proxy trust |
| `android`, `android-cli`, `android-emulator` | Android SDK, Google CLI and optional emulator |
| `node`, `python`, `go`, `rust` | Node.js 22, CPython 3, Go and Rust when absent |
| `swift` | Official releases via swiftly |
| `ruby`, `postgres` | Ruby with gems and a local PostgreSQL server |
| `playwright` | Playwright agent CLI and browser setup |
| `compose`, `android-simulator` | Preview rendering and JVM simulation |
| `agent-plugins`, `skills` | Agent integrations from plugin marketplaces and skill repositories |
| `dotfiles`, `git-identity` | Personal configuration and Git setup |
| `tools` | Individual CLI tools from the mise registry |

### Parameterized modules

`skills` clones one or more skill repos and symlinks every skill
(any directory with a `SKILL.md`) into each agent's skills dir (see
[Agent homes](#agent-homes)). Which repos is a
**request parameter**, given in brackets:

```bash
# default: the skills repo this service was extracted from
curl -fsSL https://env.coo.ee/skills | bash
# explicit source(s), with an optional @ref (branch/tag/sha)
curl -fsSL -g 'https://env.coo.ee/skills[yschimke/skills]' | bash
curl -fsSL -g 'https://env.coo.ee/skills[yschimke/skills@v1,owner/more-skills],java' | bash
# just one skill from a repo: add a path segment after owner/repo
curl -fsSL -g 'https://env.coo.ee/skills[yschimke/skills/compose-preview]' | bash
```

> **Bracketed requests use `-g '...'`.** The single quotes stop the *shell*
> from globbing `[`/`]` before curl runs; `-g` (`--globoff`) stops *curl* from
> reading them as its own URL range/list syntax (without it, `[17,21]` fails
> with `bad range in URL`). Plain requests like `java,android` need neither.

The bracketed list is the module's request-time input. The renderer validates
it (lowercase module names; `[A-Za-z0-9._/@-]` params, so a URL can't inject
shell), dedupes and sorts it (numerically, so `9 < 17 < 21`), and injects it
into the script as `set_params skills '<owner/repo,...>'`. The shell fragment
stays a static source of truth for *logic* while the renderer supplies the
*data*. Re-running is idempotent: the repo is cached under
`~/.cache/coo-ee/skills/` and re-pulled, and the symlinks are refreshed in place.

A repo entry takes an optional **skill selector** — a path segment after
`owner/repo` that links just one skill instead of the whole repo:
`skills[owner/repo/<skill>]` links only the directory named `<skill>` (matched
by name, wherever it lives in the repo), and `@ref` still applies
(`owner/repo/<skill>@v1`). Bare `owner/repo` links every skill, as before.

`dotfiles` takes the **same coordinate shape** and reuses the same clone/cache/
re-pull path, but applies the repo to `$HOME` instead of linking skills out of it:

```bash
curl -fsSL -g 'https://env.coo.ee/dotfiles[yschimke/dotfiles]' | bash
curl -fsSL -g 'https://env.coo.ee/dotfiles[yschimke/dotfiles@main],tools[ripgrep]' | bash
```

Unlike `skills` it has **no default** — bare `dotfiles` warns with usage rather
than guessing whose config you meant. How a repo gets applied has no standard, so
it tries the strategies most-specific-first:

1. the repo's own `install.sh` / `bootstrap` / `setup`, **only** with
   `COOEE_DOTFILES_RUN_INSTALL=1`;
2. **GNU Stow**, when `stow` is already on the box and the repo looks like a
   package tree (top-level directories, no top-level dotfiles) — never installed
   just for this;
3. **symlink** each top-level dotfile into `$HOME`.

The opt-in on step 1 is the one deliberate restriction: the repo comes from a
request parameter, so running its installer is arbitrary code execution triggered
by a URL, while linking files is not. Turn it on for your own dotfiles.
Everything it would overwrite is moved to `<name>.cooee.bak` first, and an
existing backup is never overwritten — so the original survives however many
times the module runs. Repo metadata (`.git`, `.github`, `.gitignore`,
`.gitmodules`, `.gitattributes`) is never linked; override the list with
`COOEE_DOTFILES_SKIP`.

The same brackets carry **versions** for the toolchain modules:

```bash
curl -fsSL -g 'https://env.coo.ee/java[17,21],android[30,36,wear-33]' | bash
```

`java[17,21]` installs each Temurin major (lowest
owning the `java`/`javac` symlinks). With no param, `java` looks for a
**project-specified version marker** before falling back to a built-in default:
it reads the JDK the project pins for its Gradle build — `toolchainVersion` in
the version file in the gradle directory, `gradle/gradle-daemon-jvm.properties`
(the file Gradle's [Daemon JVM
criteria](https://docs.gradle.org/current/userguide/gradle_daemon.html#sec:daemon_jvm_criteria)
reads to choose the daemon's JDK) — so the env provisions exactly what
`./gradlew` will run on, alongside the defaults, 17 + 21 (AGP/Gradle pins 17 while
app code targets 21). An explicit `java[…]` always overrides the detection.
A JDK the box lacks is resolved through `mise-java.jdx.dev`, or through
`api.adoptium.net` when that host is blocked. If neither can supply a default JDK
and the other one is present, `java` warns and carries on; a JDK you requested or
your project pins still fails the module.
`android[30,36,wear-33]` installs those platform API levels (with their
`build-tools`), and `android-emulator[36,wear-33]` installs the matching
`emulator` system images — both built into the SDK by `androidenv` (see
[Android: what `android` installs](#android-what-android-installs)). `ruby[3]`
selects the major series (default Ruby 3) and `ruby[3.4.9]` pins a
full version down to its `ruby_3_4` major.minor attribute. A param-less request
injects nothing, so it renders byte-identically to before parameters existed.

### Module implications

A fragment can declare render-time dependencies with a directive comment —
`# coo.ee:implies <name>` — and the renderer pulls them in (transitively) before
canonicalizing. `android-emulator` implies `android`, so requesting just the
emulator renders as `base,android,android-emulator` (with `android` first, so
its `adb`/`ANDROID_HOME` are ready before the emulator block). Keeping the
declaration in the fragment means a module's full definition lives in one file.

The `android` SDK implies `android-cli` — [Google's Android CLI](https://developer.android.com/tools/agents/android-cli),
the agent-first `android` command — so any box with the SDK also gets the
CLI on PATH. The implication is one-directional: `android-cli` is a lightweight,
standalone binary download, so `curl -fsSL https://env.coo.ee/android-cli | bash`
installs just the CLI (it manages its own SDK on demand) without building the
heavyweight SDK. Request `android` too when you want both.

`android-cli` is marked `# coo.ee:hidden`, so the picker leaves it off the
top-level module list — it rides along with `android` or installs via its own
one-liner, rather than being chosen on its own. A hidden module still renders
and installs like any other; it's just kept out of the searchable catalog.

`compose` is a **curated target** built on the same mechanism: it implies
`java` and `android` (the JDK + SDK that Compose `@Preview` rendering needs —
but *not* `android-emulator`, which the renderer doesn't use) and installs the
`compose-preview` and `compose-ui-builder` agent skills (yschimke/skills'
default pair), so one word sets up a Compose preview workflow:

```bash
curl -fsSL https://env.coo.ee/compose | bash
```

It also implies `agent-plugins` and `android-simulator`, so a cloud environment
set up with `compose` gets the Compose agent plugins and the simulator CLI too —
see [Agent plugins](#agent-plugins).

Linux desktop rendering uses the host's libGL, libX11, libfontconfig and
libstdc++. Install missing runtime libraries in the base image. For Android-only
work set `COOEE_NO_DESKTOP_GL=1` to skip this check.

Use `tools` to request additional command-line utilities by registry name.


```bash
curl -fsSL -g 'https://env.coo.ee/tools[ripgrep,jq,gh]' | bash
# mix with anything else
curl -fsSL -g 'https://env.coo.ee/tools[ripgrep,jq],node,skills' | bash
```

Nested attributes work too (`tools[nodePackages.prettier]`); an unknown name
is skipped and reported at the end, so one typo doesn't stop the other tools
from installing.

### Android SDK

The installer checks `ANDROID_HOME`, `ANDROID_SDK_ROOT`, the project's
`local.properties`, adb and conventional SDK directories. It uses sdkmanager
to add missing platforms, build tools and optional emulator images. If the SDK
or its component directories are read-only, missing packages trigger a separate
installation in `${XDG_DATA_HOME:-~/.local/share}/coo-ee/android-sdk`. Without an
SDK, Linux hosts get Google's checksum-verified command-line tools under
`~/Android/Sdk`. Provide Java and unzip, or include `java` in the request and
install unzip on the host. Review Google's licenses with `sdkmanager --licenses`
before unattended setup. Set `COOEE_ACCEPT_ANDROID_LICENSES=1` only if you
are authorized to accept the SDK licenses.

The Android module recognizes these settings.
Three knobs tune the rest (set them in the environment before running):

| Variable | Default | Selects |
| --- | --- | --- |
| `COOEE_ANDROID_DEFAULT_PLATFORM` | `36` | platform API level for a param-less `android` (takes `NN.M` too) |
| `COOEE_ANDROID_BUILD_TOOLS` | `36.0.0` (floor) | the `build-tools` revision to install; pin it to override the raise above |

### Swift

Use `swift[6.3]` to request a release. Otherwise the module checks
`.swift-version` and falls back to the latest Swift release. The Linux installer
uses swiftly and needs www.swift.org and download.swift.org.

### Ruby: what `ruby` installs

```bash
curl -fsSL https://env.coo.ee/ruby,postgres,playwright | bash   # a typical Rails app
```

**Which Ruby.** `ruby[3.4]` when given; otherwise what the project pins, read the
way rbenv/asdf/Bundler do: `.ruby-version` (a `ruby-` prefix is dropped), then a
`.tool-versions` `ruby` line, then the Gemfile's `ruby "x.y.z"`; otherwise any
Ruby 3. A Ruby matches on major.minor: a patch-level difference changes neither
the ABI nor the gems (when the Gemfile
pins the patch, Bundler enforces it, so the module warns).

**Where it comes from**, cheapest first:

1. the Ruby already on `PATH`, if it matches;
2. a matching Ruby from the image's **rbenv** (`$RBENV_ROOT`, default
   `/opt/rbenv`): Claude Code's image ships several (3.1, 3.2, 3.3), but
   `ruby-build` can't fetch more there because `cache.ruby-lang.org` is not
   allowlisted. Selecting one is a `PATH` entry: free and offline;
3. A user-local Ruby installed with mise. Building Ruby can require development headers.

Whichever Ruby wins, if its gem dir isn't writable (a
distro Ruby for a non-root user), gems go to a `GEM_HOME` under
`~/.local/share/gem/`.

**Gems.** With a Gemfile in the project, the module runs `bundle install`
(best-effort, like the npm prefetch, `COOEE_NO_DEPS=1` to skip; options via
`BUNDLE_*` env vars, never `bundle config --local` into the checkout). Before
that it installs the system headers the bundle's native extensions compile
against, so `pg` doesn't die with *"Can't find the 'libpq-fe.h' header"*:
`pg` → `libpq-dev`, `mysql2` → `default-libmysqlclient-dev`, `psych` →
`libyaml-dev`, via apt as root (or sudo). A gem the lockfile resolves to a
precompiled build for this platform (`pg` 1.6+, `nokogiri`) needs nothing.

### PostgreSQL: what `postgres` runs

The binaries are rarely the problem. Claude Code's image ships `postgresql-16`,
but the server binaries sit in `/usr/lib/postgresql/16/bin`, off `PATH`; the
cluster is stopped; nothing runs it on session start; and the server refuses to
run as root, which is the user in the sandbox. So `postgres`:

- **adopts** the box's server binaries (newest major, or `postgres[16]`) and puts
  them on `PATH`, or installs the requested version with mise;
- **owns a dev cluster**: `initdb`'d once under `/var/lib/coo-ee/postgres/<major>`
  (as root; `~/.local/share/coo-ee/postgres` otherwise), run by the `postgres` OS
  user when you're root, listening on **localhost only** with **trust** auth,
  with superuser roles **and** databases for both you and `postgres`. A bare
  `psql`, `createdb`, `bin/rails db:prepare`, and a `database.yml` with or
  without `username: postgres` all work without passwords;
- **starts it on every run, including the already-provisioned fast path**,
  because no server process survives a fresh container. A stale
  `postmaster.pid` from the previous container (its PID possibly reused) is
  cleared first;
- exports **`PGHOST`** (the socket dir) and **`PGPORT`**, which libpq clients use
  when the config names no host: `psql`, the `pg` gem, Rails. It deliberately
  does **not** set `DATABASE_URL`, because Rails merges it into whichever
  environment is running, so `bin/rails test` would hit the development database.

| Variable | Effect |
| --- | --- |
| `COOEE_PG_PORT` | Port for the dev server (default `5432`). |
| `COOEE_PG_BASE` | Where clusters live (default `/var/lib/coo-ee/postgres` as root, else `~/.local/share/coo-ee/postgres`). |

## Playwright

The [`playwright`](https://playwright.dev/agent-cli/introduction) module installs
the **Playwright agent CLI** — the `playwright-cli` tool published as
[`@playwright/cli`](https://www.npmjs.com/package/@playwright/cli) — together with
the browsers it drives:

```bash
curl -fsSL https://env.coo.ee/playwright | bash      # @latest
curl -fsSL -g 'https://env.coo.ee/playwright[0.1.13]' | bash   # pin the CLI version
```

The module adopts existing browsers or asks the upstream CLI to download them.
A fresh download needs cdn.playwright.dev and the browser's system libraries.

**Behind a sandbox proxy** (Claude Code on the web), Chromium trusts only its
built-in roots plus `~/.pki/nssdb`, not the CA env vars every other tool reads.
The script imports the extra/proxy CAs there on every run, whichever module
brought the browser — see `COOEE_NO_NSS_CA` under
[Cloud built-ins](#cloud-built-ins--short-circuit). Launch with
`proxy: { server: process.env.HTTPS_PROXY }`; never `ignoreHTTPSErrors`.

| Variable | Effect |
| --- | --- |
| `COOEE_PLAYWRIGHT_DOWNLOAD_BROWSERS=1` | Download browsers with the CLI. |
| `COOEE_PLAYWRIGHT_ALIAS=0` | Disable browser revision aliases. |

**Version selection.** The CLI is a *tool an agent runs*, not a dependency a
project locks (that role belongs to `@playwright/test` in the repo's own
`package.json`), so the default is **`@latest`** — like `gh` or `curl`. An
explicit **`playwright[0.1.13]`** pin overrides it, for reproducible installs.

The project's own Playwright version is not chosen here; it's whatever its
lockfile pins. The view above is what makes that pin work against the browsers
the box has.

**Agent skills.** The CLI ships optional skills for coding agents
(`playwright-cli install --skills`). Those are per-project, so the module doesn't
run it for you — invoke it inside the repo where you want the skills. (For
*Claude Code* skills, see the [`skills`](#parameterized-modules) module instead.)

## Cloud built-ins & short-circuit

Prefer a compatible provider runtime. Once a request has succeeded the installer
can reuse its persisted environment and skip downloads on subsequent sessions.


| Variable | Effect |
| --- | --- |
| `COOEE_FORCE=1` | Ignore the short-circuit and adoption; force a fresh installation or repair. |
| `COOEE_STRICT=1` | Exit nonzero when an [optional extra](#how-provisioning-works) is missing, not only on errors. |
| `COOEE_IGNORE_HOST_CHECK=1` | Continue even if a required install host is blocked. |
| `COOEE_NO_ACTIVATE=1` | Skip [auto-activation](#auto-activation) — don't touch shell rc files or `~/.claude/settings.json`. |
| `COOEE_NO_CHECKOUT_PERMS=1` | Don't merge the side-by-side project checkouts' `permissions.allow` into the global Claude config (see [activation](#auto-activation)). |
| `COOEE_CHECKOUTS_DIR` | Workspace root holding the side-by-side checkouts to seed Gradle wrappers from, pin `sdk.dir` in (android), and scan for `permissions.allow` (default: the project dir's parent). |
| `CLAUDE_CONFIG_DIR` | Override the global Claude config dir the SessionStart hook is written into (default `~/.claude`). |
| `COOEE_REPLACE=1` | Make this request replace the box's previous one instead of [adding to it](#auto-activation) (the hook, stamp and persisted env then carry only this request). |
| `COOEE_NO_DEPS=1` | Skip [build-dependency prefetch](#build-dependency-prefetch) — install the toolchain only, don't resolve the project's dependencies. |
| `COOEE_GRADLE_DEPS_TASK` | Run a specific Gradle task for the prefetch (e.g. `assemble -x test`) instead of the default whole-graph artifact resolution. |
| `COOEE_NO_GRADLE_INIT=1` | Don't write the Maven mirror init script, nor `$GRADLE_USER_HOME/init.d/cooee-desktop-gl.init.gradle`, the init script that gives the Compose Desktop GL libs to each forked JVM that can load them and withholds them from each one that cannot — see [the `compose` module](#curated-targets). Implied by `COOEE_NO_GRADLE_PROPS=1`. |
| `COOEE_NO_MAVEN_MIRROR=1` | Don't write `$GRADLE_USER_HOME/init.d/cooee-maven-mirror.init.gradle`, which resolves from Google's Maven Central mirror ahead of Central (and retires one an earlier run wrote) — see [Maven Central rate limits](#maven-central-rate-limits-http-429). The network-retry settings still apply. Also skipped by `COOEE_NO_GRADLE_INIT=1`. |
| `COOEE_MAVEN_MIRROR_URL` | The Central mirror the init script puts first (default `https://maven-central.storage-download.googleapis.com/maven2/`). |
| `COO_MAVEN_URL`, `COO_MAVEN_USER`, `COO_MAVEN_TOKEN` | A private Maven cache. With all three set when Gradle runs, the init script resolves Central, Google Maven and the plugin portal through it; `COO_MAVEN_URL` alone puts the cache's token-free `<base>/cached` view in front of them — see [A private Maven cache](#a-private-maven-cache). |
| `COO_MAVEN_CACHED=false` | Leave out the cache's token-free `<base>/cached` view — see [Its token-free view](#its-token-free-view-basecached). |
| `COOEE_MAVEN_CACHE_BYPASS` | `group:module` entries, comma-separated, that skip the private Maven cache and resolve from the GCS mirror (default `org.jetbrains.kotlin:kotlin-native-prebuilt`, which the cache won't serve) — see [A private Maven cache](#a-private-maven-cache). |
| `COOEE_GRADLE_RETRY_ATTEMPTS` / `COOEE_GRADLE_RETRY_BACKOFF_MS` | Gradle network retries written to the user-dir `gradle.properties` (default `6` / `2000`); a value already there wins. |
| `COOEE_NO_GRADLE_PROPS=1` | Don't write the cloud JVM flags, nor the daemon idle timeout, to the user-dir `gradle.properties` (`$GRADLE_USER_HOME/gradle.properties`). The `java` module writes each flag as a `systemProp.<name>=<value>` line (merge-safe, never overriding a property you set yourself; a line it wrote itself is refreshed each run, so a sandbox proxy port that moved since an earlier session never sticks — what it wrote is recorded in `$GRADLE_USER_HOME/.coo-ee-gradle-props`): the proxy host/port + `nonProxyHosts`, the extra-CA truststore, and `file.encoding=UTF-8`. It never writes `org.gradle.jvmargs` there, which would replace every project's own (its `-Xmx`), and it takes back off the line an earlier version wrote. This is the **primary** channel for those flags — see [JVM flags and `JAVA_TOOL_OPTIONS`](#jvm-flags-and-java_tool_options). |
| `COOEE_GRADLE_DAEMON_IDLE_MS` | Gradle's daemon idle timeout, written to the user-dir `gradle.properties` as `org.gradle.daemon.idletimeout` (default `900000`, 15 minutes, in an agent sandbox only; Gradle's own is 3 hours). Idle daemons from checkouts an agent has moved on from otherwise hold gigabytes. Set it to apply anywhere, `0` to leave Gradle's default; a value already there wins. |
| `COOEE_NO_NSS_CA=1` | Don't import the extra/proxy CAs into the browser NSS database at `~/.pki/nssdb`. By default every run (fast path included) does, whenever extra CAs exist: Chromium on Linux — Playwright's, or one the provider's image ships — ignores `SSL_CERT_FILE`, `NODE_EXTRA_CA_CERTS` and the system store, so behind a TLS-terminating sandbox proxy every HTTPS page fails with `net::ERR_CERT_AUTHORITY_INVALID` without it. Install NSS tools to provide `certutil` on PATH. |
| `COOEE_SWIFT_SYSTEM_DEPS=0` | `swift`: print the distro packages the official toolchain links against instead of installing them as root. |
| `COOEE_NO_COMPOSE_CLI=1` | `compose`: link the skill but don't install the `compose-preview` CLI; the skill then bootstraps it on first use. |
| `COOEE_AGENTS` | Which agents besides Claude Code get skills and the environment guides: a comma list of `codex`, `gemini`, or `none`. Replaces the detection described in [Agent homes](#agent-homes). |
| `COOEE_BASE_URL` | Service base URL baked into the installed SessionStart hook (default `https://env.coo.ee`). |


The provisioning stamp lives at `~/.config/coo-ee/provisioned` (the canonical
module set); delete it to force the next run to re-probe.

## Agent homes

Skills and the environment-wide guides (today the [`build-brief`](#gradle-output-build-brief)
usage rules) only help an agent that reads them, and each agent reads its own
home:

| Agent | Skills | Global rules |
| --- | --- | --- |
| Claude Code | `~/.claude/skills/` | `~/.claude/CLAUDE.md` (`$CLAUDE_CONFIG_DIR`) |
| Codex | `~/.agents/skills/` | `$CODEX_HOME/AGENTS.md` (default `~/.codex/AGENTS.md`), or `AGENTS.override.md` when that is non-empty |
| Gemini CLI, Antigravity | `~/.agents/skills/` | `~/.gemini/GEMINI.md`, plus the file `context.fileName` names in the system or `~/.gemini/settings.json` when that differs |
| OpenCode | reads Claude Code's | reads Claude Code's |

Claude Code's home is always written. Codex and Gemini are added when their CLI
is on `PATH`, their config dir exists, or the run detected them as the
[provider](#cloud-built-ins--short-circuit); `COOEE_AGENTS` replaces that
detection. OpenCode needs nothing of its own because it reads Claude Code's
home, but it scans `~/.agents/skills/` too: on a box with OpenCode beside Codex
or Gemini it sees each skill twice. Set `COOEE_AGENTS=none` there if that
matters more than the other agents' copy.
A skill directory another installer already owns (`npx skills`, the
compose-preview installer) is kept rather than replaced. A repo that carries a
skill twice (yschimke/skills keeps generated copies under `plugins/` for its
marketplace) has each name linked once, from the copy outside `plugins/`.

A skill an enabled Claude Code plugin already ships (the `compose-skills`
bundle from yschimke/skills or compose-agent-plugins' marketplace, say) is not
linked into `~/.claude/skills/`, and a link an earlier run left there is
removed: the plugin and the link would load every skill twice. The plugin's
skills are read from Claude Code's plugin cache, or from the cloned repo's
`plugins/<bundle>/` before the first session fills that cache. Codex and Gemini
still get their `~/.agents/skills/` copy.

Antigravity 1.2.12 does not load `~/.agents/skills/`; install skills there as
plugins (see [compose-agent-plugins](https://github.com/yschimke/compose-agent-plugins#antigravity)).

The SessionStart hook and the permission allowlist under
[Auto-activation](#auto-activation) stay Claude Code only: Codex cloud runs its
setup script once per container and reads the persisted env from `~/.bashrc`,
and neither Codex nor Gemini takes a Claude-style allowlist.

## Agent plugins

`agent-plugins` installs plugins from the
[compose-agent-plugins](https://github.com/yschimke/compose-agent-plugins)
marketplace into the agent, rather than linking bare skills: by default
`compose-render`, `android-simulator`, `compose-ui-builder` and `pr-watch`.

- **Claude Code.** With the `claude` CLI on PATH (it is in Claude Code's cloud
  image), `claude plugin marketplace add yschimke/compose-agent-plugins` then
  `claude plugin install <plugin>@compose-agent-plugins --scope user` for each
  plugin not already installed. That enables it in `~/.claude/settings.json`
  and fills the plugin cache, so the session that starts after the environment's
  setup script loads the plugins and their MCP servers. Without the CLI the same
  `extraKnownMarketplaces` and `enabledPlugins` entries are merged into the
  settings for Claude Code to install when it starts. A box that already has the
  combined `compose-preview@compose-agent-plugins` enabled keeps it, and the
  targeted plugins that would duplicate it are skipped.
- **Codex**, when it is on the box (see [Agent homes](#agent-homes)):
  `codex plugin marketplace add` and `codex plugin add`.
- **Antigravity, Cursor, OpenCode** install plugins through their own scripts
  in compose-agent-plugins; this module does not drive them.

A plugin ships its MCP server's configuration, not the command the server runs:
`compose-render` starts `compose-render mcp serve`, which the `compose` module
puts on PATH, and `android-simulator` starts `android-simulator mcp serve`, from
the `android-simulator` module. `compose` implies both modules, so
`env.coo.ee/compose` is the whole setup. With the plugins installed, the
`compose-preview` and `compose-ui-builder` skills load from them, and the links
an earlier run made in `~/.claude/skills/` are removed (see
[Agent homes](#agent-homes)). `COOEE_AGENT_PLUGINS=none` keeps the plugins out
and the skills linked as before.

`compose-preview mcp serve` itself downloads the MCP server it runs from
[yschimke/compose-preview-mcp](https://github.com/yschimke/compose-preview-mcp)'s
releases on first use, so `compose` fetches it during setup into
`~/.cache/composeai/preview-mcp/`; the CLI falls back to that copy whenever it
cannot look up a newer release. A cloud sandbox whose GitHub proxy reaches only
the repositories attached to the session refuses the newest-release lookup (HTTP
403) but not the download itself, so setup then reads the version from that
repository's release manifest on `raw.githubusercontent.com` and fetches it by
name. If that fails too, the setup log says so: add
`yschimke/compose-preview-mcp` to the environment or session. Until a copy is
cached, each session's hook tries again.
`COOEE_NO_COMPOSE_MCP=1` skips it.

A plugin installed from the SessionStart hook loads from the next session on;
in a cloud environment the setup script runs before Claude Code starts, so the
first session already has them.

## Devcontainer output (experimental)

The same module selection can drop a [Dev Container](https://containers.dev/)
into your repo instead of provisioning the current box. This is for **real Dev
Container consumers** — VS Code Dev Containers, GitHub Codespaces, the
`devcontainer` CLI, JetBrains, and GitHub Copilot. It is **not** for Claude Code
web sessions, which ignore `.devcontainer/` entirely (they run behind a
managed agent proxy whose allowlist is set at environment creation, not from
repo files). In the picker it is therefore a **target** of its own — an
alternative to Claude / Codex / GitHub — not a toggle layered onto them.

Add the `?devcontainer` query flag (alias `?format=devcontainer`) and the server
returns an **apply script** — pipe it to `bash` and it writes
`.devcontainer/devcontainer.json`:

```bash
# from your repo: writes .devcontainer/devcontainer.json
curl -fsSL 'https://env.coo.ee/java,android?devcontainer' | bash
# inspect the raw file without writing anything
curl -fsSL 'https://env.coo.ee/java,android?devcontainer=json'
```

The apply script targets the **git repo root** when run inside one (else the
current directory; override with `COOEE_DEVCONTAINER_DIR`) and refuses to
overwrite an existing `devcontainer.json` unless `COOEE_FORCE=1` — the same
force convention the installer uses. The file is embedded via a quoted heredoc,
so nothing in it is shell-expanded.

This is the **thin** strategy (option A): rather than re-expressing each module
as Docker layers, the generated config picks a mainstream base image and runs
the existing `curl … | bash` one-liner as its `postCreateCommand`, so all the
provisioning logic is shared with the shell endpoint. Implementation lives in
[`api/env/devcontainer.js`](./api/env/devcontainer.js).

- **Base image, by host affinity.** Default is
  `mcr.microsoft.com/devcontainers/base:ubuntu`; `?base=codex` (alias
  `?image=codex`) targets `ghcr.io/openai/codex-universal:latest`, the image
  Codex cloud mirrors and that this service already aligns with via the
  `CODEX_ENV_*` selectors. The maintained Claude Code dev container
  [Feature](https://github.com/anthropics/devcontainer-features)
  (`ghcr.io/anthropics/devcontainer-features/claude-code`) is layered on so the
  CLI is present in-container.
- **Firewall allowlist for free.** Every module already declares the hosts it
  `need_host`/`want_host`s; the renderer unions them (the same list the shell
  script probes and the picker shows) into `containerEnv.COOEE_ALLOWED_DOMAINS`
  — a minimal, correct egress allowlist to paste into the host's network policy
  (Claude Code `init-firewall.sh`, Codex `/etc/codex/allowed_domains.txt`, or
  the Codex cloud / Claude web allowlist UI).

### Image strategy with an enforcing firewall (option B)

`?devcontainer=image` renders a richer **apply script** that writes a four-file
`.devcontainer/` bundle instead of a lone `devcontainer.json`:

```bash
curl -fsSL 'https://env.coo.ee/java,android?devcontainer=image' | bash
```

| File | Purpose |
| --- | --- |
| `devcontainer.json` | Builds the `Dockerfile`, grants `--cap-add=NET_ADMIN`/`NET_RAW`, provisions at `postCreate`, and runs the firewall at `postStart`. |
| `Dockerfile` | Adds the firewall tooling (`iptables`, `ipset`, `dnsutils`, `sudo`) to the host-affinity base (`BASE` build arg). |
| `init-firewall.sh` | **Default-deny egress firewall.** Resolves the allowlist to IPs while egress is still open, builds an `ipset`, then drops all output except loopback, established traffic, DNS, the docker network, and the allowed IPs. Modeled on the Claude Code / Codex reference firewalls. |
| `allowed-domains.txt` | The egress allowlist — concrete hosts active (one per line, resolved + enforced), wildcard hosts listed as advisory comments (the IP firewall can't match by name). |

Unlike option A, this **enforces** egress in-container rather than only
surfacing the host list. The firewall is generated from the same
`need_host`/`want_host` metadata; opt out by removing the `runArgs` caps and the
`postStartCommand`. The static templates live in `modules/_devcontainer-*`
(kept out of the catalog by the `_` prefix, so they're lint/`bash -n`-checkable).

**Still thin underneath:** provisioning still runs at `postCreate` (so it
executes as the remote user with a correct `PATH`). Baking provisioning into a
build-cached `RUN` layer — the true per-module-layer translation — is the next
step; it needs the build-user story validated in a live container
(no Docker in CI yet, so the bundle is currently verified by generation +
`bash -n`, not a real build).

## JVM flags and `JAVA_TOOL_OPTIONS`

Three cloud fixes need JVM system properties: the sandbox proxy (the JVM ignores
`http(s)_proxy`), the extra CA truststore (a standalone JDK ignores the system trust
store), and `-Dfile.encoding=UTF-8`. They are applied through **two** channels,
and the split is deliberate.

`JAVA_TOOL_OPTIONS` is set for the provisioning run and written to
`~/.config/coo-ee/env.sh` (`export KEY=<shell-quoted>`), so any shell that
sources the profile gets it. It is **not** forwarded to a harness env file, and
it is **restored to its entry value** before the script exits.

The reason is that harnesses replay their env files as *unquoted shell*, one
`KEY=value` line at a time — Claude Code inlines the file as the preamble of
every Bash call. `JAVA_TOOL_OPTIONS` is unavoidably space-separated, and its
`nonProxyHosts` value is pipe-separated, so the line stops being one assignment:

```
JAVA_TOOL_OPTIONS=-Dhttp.proxyHost=p -Dhttp.proxyPort=8080 -Dhttp.nonProxyHosts=a|b
#                 ^ assignment       ^ "command not found"  ^ …and a pipeline of more
```

That sprays dozens of `command not found` lines into the output of *every*
command for the rest of the session. Restoring the variable matters as much as
not forwarding it: a harness snapshot is a diff of what the hook changed, so a
variable left exactly as found never enters the preamble at all — which is also
the only way to keep the *container's own* (equally space-laden) value out of it.

Gradle — the consumer that actually needs these flags — gets them as
`systemProp.<name>=<value>` lines in the user-dir `gradle.properties` instead,
the channel Gradle documents for a proxy and a truststore. That file is parsed
as properties rather than shell (spaces and pipes are simply fine), needs no
environment inheritance, and reaches the client and its daemon, including a
daemon started by an IDE or a bare `./gradlew` that never saw the provisioning
shell. Opt out with `COOEE_NO_GRADLE_PROPS=1`.

Not `org.gradle.jvmargs`: a user-dir property *replaces* the project's, so a
user-dir `org.gradle.jvmargs` silently drops every checkout's own `-Xmx` and GC
settings and leaves each daemon uncapped (a quarter of RAM). An earlier version
wrote the flags there; the `java` module now removes a line holding only them,
and takes them off a line of your own while leaving your arguments. In an agent
sandbox it also sets `org.gradle.daemon.idletimeout` to 15 minutes
(`COOEE_GRADLE_DAEMON_IDLE_MS`), so daemons from checkouts the agent has left
stop holding memory.

Adding a new JVM flag? Route it through `cooee_add_jvm_flag` so it reaches both
channels; a bare `add_env JAVA_TOOL_OPTIONS …` would reach only the profile.

## Build-dependency prefetch

Installing the toolchain is only half the job — the first real build still has
to download the project's dependencies, and in a sandbox that's exactly when
egress may be locked down. So once a language module finishes, it **warms the
build cache** while the registries are still reachable:

- **`java`** resolves every resolvable configuration's *files* across all
  projects (via a transient init script), so the dependency **artifacts** — not
  just the metadata that the `dependencies` report task alone fetches — land in
  the Gradle cache, along with the Gradle distribution and plugins, without
  compiling. It prefers the project's `./gradlew` (pinned version) over any
  system `gradle`. Set `COOEE_GRADLE_DEPS_TASK` to run a specific task instead
  (e.g. `assemble -x test`).
- **`node`** runs `npm ci` when there's a clean lockfile (falling back to
  `npm install`), otherwise `npm install`.
- **`ruby`** apt-installs the headers the bundle's native gems need, then runs
  `bundle install` (see [Ruby](#ruby-what-ruby-installs)).

The step targets the consuming project (`$CLAUDE_PROJECT_DIR`, else the current
directory) and is a no-op when there's no Gradle build / `package.json` / `Gemfile` there.
It is **best-effort**: a failure (e.g. a registry host that isn't allowlisted)
warns but never fails provisioning, since the toolchain itself is already in
place. Opt out entirely with `COOEE_NO_DEPS=1`.

The trivial Gradle project under [`examples/gradle-sample/`](examples/gradle-sample)
exercises this end-to-end: the [`prefetch`](.github/workflows/prefetch.yml)
workflow renders the `java` module, runs it against the sample, and asserts the
dependency JAR is downloaded into the Gradle cache (and that `COOEE_NO_DEPS=1`
skips it).

## Maven Central rate limits (HTTP 429)

Cloud sessions leave through a few shared egress IPs, Maven Central rate-limits
per IP, and every new session starts with an empty dependency cache, so builds
fail with *"Received status code 429 from server: Too Many Requests"* even when
no single build downloads much. The `java` module writes two things into the
Gradle user home, so every checkout on the box gets them without a change to any
repository:

- **`$GRADLE_USER_HOME/init.d/cooee-maven-mirror.init.gradle`** puts Google's
  Maven Central mirror (`maven-central.storage-download.googleapis.com`) first in
  every repository list that declares Central: plugin, settings, buildscript and
  project repositories. Central stays behind it for anything too new to be
  mirrored yet. When the same list also declares Google Maven, Google's groups
  (`androidx`, `com.android`, Play services, Material, Firebase) are kept off
  Central, the mirror and the Gradle Plugin Portal: the portal proxies to Central,
  so a `gradlePluginPortal()` listed before `google()` would otherwise send AGP's
  own dependencies there first, and a 429 fails the build where a 404 would have
  moved on. `androidx` is kept off them even without Google Maven declared.
  A list that never declares Central gains no repository.
- **Longer network retries** in `$GRADLE_USER_HOME/gradle.properties`:
  `systemProp.org.gradle.internal.network.retry.max.attempts=6` and
  `…initial.backOff=2000`. Gradle already retries a 429, but by default only 3
  times from a 1s backoff. A value you set yourself is left alone.

Both run before the [prefetch](#build-dependency-prefetch), so it benefits too.
Opt out of the mirror with `COOEE_NO_MAVEN_MIRROR=1` (the retries stay); point it
elsewhere with `COOEE_MAVEN_MIRROR_URL`; tune the retries with
`COOEE_GRADLE_RETRY_ATTEMPTS` / `COOEE_GRADLE_RETRY_BACKOFF_MS`.

### A private Maven cache

The same init script routes builds through a private Maven cache when the
environment configures one: `COO_MAVEN_URL` (the cache's base URL),
`COO_MAVEN_USER` and `COO_MAVEN_TOKEN`. It reads them when Gradle runs, not when
the module provisions, so the token is never written to disk and a variable set
only in CI or in a cloud provider's environment settings still applies. Nothing
in the script names a host.

With all three set, the build's own Central, Google Maven and Gradle Plugin
Portal repositories resolve through `<base>/central`, `<base>/google` and
`<base>/gradle-plugins` with those credentials. Each keeps its place and its
content filters, so a build only ever reaches the upstreams it already declares.
The GCS mirror is not added, since the cache already absorbs Central's rate
limit. Other repositories (jitpack, …) stay direct. With any of the three unset,
builds behave exactly as described above. When `COO_MAVEN_URL` is set at
provision time, its host also joins the network-access check.

A few modules are too large for the cache to proxy. It answers their POM and
404s the artifact, and Gradle never asks a second repository for an artifact
once one has answered for the module, so the build fails instead of falling
through. `COOEE_MAVEN_CACHE_BYPASS` lists them as comma-separated
`group:module` entries. The default is `org.jetbrains.kotlin:kotlin-native-prebuilt`,
the 220 MB Kotlin/Native toolchain that ABI dumps and native targets need. Those
modules are excluded from every repository the cache takes over, and resolve
from the GCS mirror through a repository that serves nothing else. Set it empty
to send everything through the cache.

#### Its token-free view: `<base>/cached`

`COO_MAVEN_URL` alone, with no user or token, also turns on the cache's
token-free view, `<base>/cached/{central,google,gradle-plugins}`: the artifacts
the cache already stores, which in practice is whatever these builds already use.
The init script puts it in front of every handler that declares Central, Google
Maven or the plugin portal, ahead of the GCS mirror and of the token routing. It
is built so that it can only help:

- It answers only with a stored file or a 404, never a fetch and never a 5xx,
  and Gradle (8.14 and 9.9, checked) moves on to its next repository on a 404.
  It does fail on a 5xx, a hang, or a POM whose jar then 404s.
- It serves a POM only when the module's main jar, aar or klib is stored beside
  it, because Gradle takes all of a module's artifacts from the repository that
  answered its metadata. It never serves `maven-metadata.xml`, so dynamic versions
  and snapshots resolve from the build's own repositories.
- It is added only after a 3-second probe sees it answer, once per build, so an
  unreachable or hanging cache costs at most the probe.
- It is added only to handlers that already declare one of those repositories,
  like the mirror, so a build with no `pluginManagement` repositories keeps the
  plugin portal and a `FAIL_ON_PROJECT_REPOS` build is unaffected.

`COO_MAVEN_CACHED=false` turns it off. The one gap: a module whose main artifact
is cached but which also needs a classifier artifact these builds never fetched
(natives for another platform) gets a 404 for it, and Gradle does not look
elsewhere.

In GitHub Actions:

```yaml
env:
  COO_MAVEN_URL: ${{ vars.COO_MAVEN_URL }}
  COO_MAVEN_USER: ${{ vars.COO_MAVEN_USER }}
  COO_MAVEN_TOKEN: ${{ secrets.COO_MAVEN_TOKEN }}
```

In a cloud agent sandbox, set the same three in the provider's environment
settings.

## Gradle output: `build-brief`

An agent session runs `check` and full render pipelines in-session, and those
bury their one real line in thousands. So when the `java` module is provisioning
**for Gradle**, it also installs
[`build-brief`](https://bb.staticvar.dev) ([`static-var/build-brief`](https://github.com/static-var/build-brief),
MIT, a single Go binary with no runtime deps): it keeps the full log on disk and
prints only what decides the next move — failed tasks, failed tests, warnings,
build scan URLs, artifact paths — and passes Gradle's exit code through
unchanged, so it is safe anywhere a bare `./gradlew` was.

**"For Gradle"** means one of: a Gradle wrapper in one of the side-by-side
checkouts (the same scan that seeds the wrapper distribution — so the two can
never disagree), `gradle` already on PATH, or `tools[gradle]` in the request. A
Maven-only or plain-JDK request installs nothing, since the reducer only reduces
Gradle.

The binary comes from the GitHub release (checksum-verified against the
release's `SHA256SUMS`; a mismatch refuses the install), falling back to
upstream's `bb.staticvar.dev/install.sh` when that download is blocked. Like the
dependency prefetch, the whole step is **best-effort**: Gradle still builds
without the reducer, so a blocked CDN warns and provisioning continues.

It also installs the part that makes the tool actually get used: a **usage
guide**, written as a managed block in each agent's global rules file — the
global Claude config's `CLAUDE.md` (`$CLAUDE_CONFIG_DIR/CLAUDE.md`, default
`~/.claude/CLAUDE.md`), plus Codex's and Gemini's when they are on the box (see
[Agent homes](#agent-homes)) — which every session in the container loads,
whichever checkout it opens. The block is
delimited by markers and rewritten in place, so re-provisioning updates it
rather than stacking copies, and surrounding content is preserved. It carries
build-brief's own per-command rules plus two environment-specific ones: prefer a
repo's own Gradle launcher when it ships one (a shared-host wrapper like
compose-ai-tools' `scripts/agent-gradle.sh` wraps `build-brief` and *requires* it
on PATH — which is the other reason to provision it here), and don't run
`build-brief --install` in a checkout, because that rewrites the repo's
git-tracked `AGENTS.md`. Dirtying provisioned working trees is what this project
avoids everywhere else (see [Auto-activation](#auto-activation)), so the rules
live in the environment instead.

The step also runs on the **already-provisioned fast path**. The stamp only
proves each module's tool is on PATH, and the SessionStart hook re-runs the
one-liner every session — so on a box provisioned before this existed, the fast
path is the common case and `build-brief` would otherwise never arrive. It is a
`command -v` when there is nothing to do.

`Bash(build-brief:*)` is pre-approved along with the rest of the JVM toolchain.

| Variable | Effect |
| -------- | ------ |
| `COOEE_NO_BUILD_BRIEF=1` | Skip the whole step |
| `COOEE_BUILD_BRIEF=1` | Install even when no Gradle build was detected |
| `COOEE_BUILD_BRIEF_VERSION=x.y.z` | Pin a release (default: latest); a different version already on PATH is replaced rather than adopted |
| `COOEE_BUILD_BRIEF_BIN_DIR=dir` | Install location (default `~/.local/bin`) |
| `COOEE_NO_BUILD_BRIEF_GUIDE=1` | Install the binary but write no guide |

## Auto-activation

Persisting the env to `~/.config/coo-ee/env.sh` doesn't help if nothing loads
it. So a normal run also **wires up activation** for the consuming project — no
manual `source`, no per-project boilerplate:

- **Shell rc.** A guarded block is appended to `~/.bashrc`, `~/.profile` (and
  `~/.zshrc` when zsh is in play) that sources the persisted env, so every
  future shell has the toolchain on `PATH`. The block is fenced by
  `# >>> coo.ee/env >>>` markers and added at most once. A second block goes at
  the top of `~/.bashrc` for non-interactive shells, which is what an agent's
  commands run in: distro `.bashrc` files return early for those. Claude Code
  also resets `PATH` for each command, so `android` links `adb`, `sdkmanager`,
  `avdmanager` and `emulator` into `~/.local/bin`.
- **Claude Code SessionStart hook + permissions.** The script installs (or
  merges) a `SessionStart` hook into the **global** Claude config —
  `~/.claude/settings.json` (or `$CLAUDE_CONFIG_DIR/settings.json`) — that
  re-runs the *same request* —
  `curl -fsSL https://env.coo.ee/<your,modules> | bash` — so a fresh web session
  re-provisions automatically. It reconstructs the request (modules + params)
  from the run itself, merges with `jq`/`python3`/`node` so existing settings
  are preserved (and warns with the snippet if none is available), and is
  idempotent — the hook is added at most once. The global config is part of the
  **environment** (the container's home) and applies to every session no matter
  which repo it opens, so a single write provisions the toolchain everywhere.
  Deliberately **no project checkout is touched**: a repo's
  `.claude/settings.json` is git-tracked, and writing into it would dirty a
  committed file and nag the agent to commit environment plumbing that doesn't
  belong in the repo.

  In the same write it seeds a **permission allowlist** (`permissions.allow`)
  for the toolchain it just installed, so the agent isn't prompted the first
  time it runs the obvious commands — `Bash(gradle:*)` / `Bash(java:*)` for
  `java`, `Bash(npm:*)` / `Bash(npx:*)` for `node`, `Bash(adb:*)` for `android`,
  and so on. A `tools[...]` request allowlists each binary it installs (so
  `tools[ripgrep]` grants `Bash(rg:*)`). Rules are unioned into any existing
  `permissions.allow` — never removing what's already there — and deduped, so
  re-runs and hand-added rules coexist. Each module declares its own rules via
  `provides_perms` in [`modules/`](./modules).

  The allowlist also carries two things that aren't tied to any toolchain:

  - **Environment-wide harness defaults** (declared on `base`, so always
    present): the scheduling / trigger MCP the harness exposes
    (`send_later`, `create_trigger`, …, in both the `Claude_Code_Remote` and
    `claude-code-remote` server spellings) and the routine, mostly read-only
    GitHub collaboration operations a cloud session uses to open and shepherd a
    PR (`create_pull_request`, `update_pull_request`,
    `add_reply_to_pull_request_comment`, `get_job_logs`, `subscribe_pr_activity`,
    …). A fresh box gets these without a prompt.
  - **Merged-in checkout allowlists.** Claude Code only auto-loads the settings
    of the session's *own* project dir, so a repo checked out **beside** it
    (the classic cloud layout, many repos under one workspace root) never gets
    its own `permissions.allow` applied. The activation step scans the workspace
    root's checkouts, reads each `.claude/settings.json`'s `permissions.allow`,
    and unions those rules into the global config — so a repo's pre-approvals
    hold no matter which sibling the session opens, still without writing into
    any tracked tree. Opt out with `COOEE_NO_CHECKOUT_PERMS=1`; point the scan
    at a specific workspace root with `COOEE_CHECKOUTS_DIR`.

**Requests are cumulative.** A box is usually provisioned more than once with
different requests: the environment's setup asked for `java,android`, then a
Ruby project runs `ruby,postgres,playwright`. The second request **adds to** the
first instead of replacing it:

- the previous request (recorded in `~/.config/coo-ee/request`, or read back from
  an older run's hook) is merged with this one by module, with this request's
  params winning for a module both name;
- the global config keeps **one** coo.ee SessionStart hook, for the merged
  request (`…/android,java,postgres,ruby,…`). An earlier request's hook is
  replaced, and hooks that aren't coo.ee's are left alone;
- the earlier modules' persisted env (`JAVA_HOME`, their `PATH` entries) is
  kept, and the stamp names every module, so the next session's merged hook
  takes the fast path.

Before this, the second request truncated the persisted env (fresh shells lost
`JAVA_HOME`) and added a second hook. The two hooks then overwrote each other's
stamp on every session, so neither ever took the fast path. Set
`COOEE_REPLACE=1` to make a request replace the previous one, e.g. to drop
modules.

This is generic plumbing baked into the bootstrapper, so **any** project that
pulls in coo.ee/env gets it — nothing is specific to one repo. GitHub Actions
has its own activation (`$GITHUB_ENV` / `$GITHUB_PATH`), so the step is skipped
there. Opt out entirely with `COOEE_NO_ACTIVATE=1`.

## How rendering works

The served script is just a concatenation (plus, for parameterized requests, a
small injected `set_params` block between the header and the modules):

```
_header.sh  +  [set_params ...]  +  base.sh  +  <module>.sh ...  +  _footer.sh
```

The [`modules/`](./modules) directory holds the source fragments — the single
source of truth. [`api/env/render.js`](./api/env/render.js) is the renderer the
live service goes through, so there is only one way to produce a script. To
render a module set locally and syntax-check it after editing the fragments:

```bash
node -e 'process.stdout.write(require("./api/env/render").render("java,android").body)' | bash -n -
```

`render()` canonicalizes the module list — it dedupes, forces `base` first, and
sorts the rest alphabetically — so `java,android` and `android,java` render
byte-identically (the `android` block comes before the `java` block in both).
Parameterized modules canonicalize the same way: their bracketed params are
deduped and sorted, and a module named twice merges its params, so
`skills[b,a]` and `skills[a,b]` (and `skills[a],skills[b]`) all share one cache
entry. To preview a different combination, pass a different segment to
`render()`.

## Recommendations

Given what you've already picked, the service can suggest what to add next —
sibling modules and `tools[...]` bundles that commonly go with your selection:

```bash
# JSON, for tooling / a UI
curl -fsSL https://env.coo.ee/recommend/java
# human-readable, for the terminal
curl -fsSL -H 'Accept: text/plain' https://env.coo.ee/recommend/java
```

```jsonc
{
  "selected": ["base", "java"],
  "recommendations": [
    { "kind": "module", "spec": "android", "score": 5,
      "reasons": ["Android builds run on the JDK you just added."] },
    { "kind": "tools", "spec": "tools[gradle,kotlin]", "score": 3,
      "reasons": ["Gradle + Kotlin are the usual JVM build/CLI companions."] }
    // ... plus the universal CLI kit and agent skills
  ],
  "next": "base,android,java,skills,tools[bat,fd,fzf,gh,gradle,jq,kotlin,ripgrep]"
}
```

Each `spec` is an appendable request, and `next` is the whole selection plus
every suggestion, already canonicalized — so `curl .../$next | bash` just works.
A CI check asserts every recommendation (and `next`) actually renders, so the
service can never suggest something uninstallable.

The rules live in [`api/env/recommend.js`](./api/env/recommend.js) as a static
affinity table (`BASELINE_TOOLS`, per-module `RULES`, `COOCCURRENCE`). The
engine takes the affinities as an argument — `recommend(segment, { knowledge })`
— so the hand-written table can later be swapped for one derived from real
usage (co-occurrence counts from request logs) without touching the scoring.

## Wiring it into an agent environment

Because it is one idempotent line, it drops into either layer:

**Cloud setup script** (Claude Code on the web environment, Codex setup
script) — runs once, result is cached:

```bash
curl -fsSL https://env.coo.ee/java,android | bash
```

**Global config / `SessionStart` hook** (`~/.claude/settings.json`) — runs in
both local and cloud sessions; idempotency keeps it cheap. You usually don't
write this by hand: the first run [auto-installs](#auto-activation) exactly this
hook into the global Claude config. The shape it writes (or merges) is:

```json
{
  "hooks": {
    "SessionStart": [
      { "hooks": [ { "type": "command",
        "command": "curl -fsSL https://env.coo.ee/java,android | bash" } ] }
    ]
  },
  "permissions": {
    "allow": [
      "Bash(./gradlew:*)", "Bash(adb:*)", "Bash(gradle:*)", "Bash(java:*)"
    ]
  }
}
```

**GitHub Actions** — GitHub is just another cloud target. Use the bundled
composite action:

```yaml
- uses: yschimke/coo-ee-env@v1
  with: { modules: java,android }
- run: ./gradlew build          # JAVA_HOME etc. already exported
```

or drop to the raw step (identical effect):

```yaml
- run: curl -fsSL https://env.coo.ee/java,android | bash
```

The rendered script is runner-aware: `add_env` forwards `JAVA_HOME` /
`ANDROID_HOME` / `JAVA_TOOL_OPTIONS` to `$GITHUB_ENV`, so the toolchain is on
`PATH` for every later step; each module is wrapped in a collapsible `::group::`
and failures surface as `::error::` annotations. The [example workflow](./.github/workflows/env-example.yml)
is a runnable example — `workflow_dispatch`-only, since the action exercises the
live service rather than a branch's code, so gate per-commit on a local render
instead (as [`setup.yml`](./.github/workflows/setup.yml) does).

Either way, make sure the module hosts above are on your environment's
allowlist — the script tells you precisely which are missing if not. This is
the same allowlist discussed in the `skills` repo's
[`compose-preview/references/agent-cloud.md`](https://github.com/yschimke/skills/blob/main/skills/compose-preview/references/agent-cloud.md).

## The dynamic service

```
modules/                       shell fragments — the single source of truth
api/env/render.js              pure renderer: canonicalize + concatenate (unit-testable)
api/env/[modules].js           Vercel handler wrapping render()
api/env/recommend.js           pure recommender: affinity table + scoring (unit-testable)
api/env/recommend/[modules].js Vercel handler wrapping recommend()
api/modules.js                 JSON module catalog (name + software blurb) for the picker
public/index.html              landing page: autocomplete picker -> the one-liner
vercel.json                    routes /env/:modules, /recommend/:modules, /:modules (raw slashes
                               allowed inside brackets: skills[owner/repo])
```

`render()` sorts + dedupes modules and always puts `base` first, so
`java,android` and `android,java` produce byte-identical output and share one
CDN cache entry; bracketed params (`skills[a,b]`) are canonicalized the same
way. Unknown modules — or malformed names/params — return `400` with the
available list.

### Landing page (the picker)

Visiting `env.coo.ee/` (no module segment) serves a
[gitignore.io](https://www.toptal.com/developers/gitignore)-style picker
([`public/index.html`](./public/index.html)): type to autocomplete modules, add
them as chips, and copy the generated `curl … | bash` one-liner (or follow
*View script* to read it inline). It builds the command against
`location.origin`, so the copied line works from production, a Vercel preview,
or `vercel dev` alike, and the selection round-trips through the URL hash
(`/#java,android`) so a configuration is shareable.

Below the one-liner the picker shows the **required hosts** for the current
selection — the union of every active module's `need_host` declarations
(`base` plus your picks plus anything they imply), deduped and each with the
reason it's needed. A small **target** toggle (Claude / Codex / GitHub /
Devcontainer) is the environment you're setting up. For the cloud agents it
tailors the guidance and copy format: *Copy hosts* drops the bare hostnames
straight into the chosen target's allowlist — newline-separated for Claude Code
(Network access → Custom → Allowed domains) and GitHub Actions egress policies,
or comma-separated for Codex's domain allowlist, which wants a single CSV line.
The **Devcontainer** target is different in kind: it switches the one-liner to
the [devcontainer apply script](#devcontainer-output-experimental) (for real Dev
Containers — VS Code / Codespaces / Copilot — not Claude Code web) and lists the
hosts that get baked into the generated bundle. The choice is remembered across
visits. A collapsible *Recommended for builds* list adds the `want_host`
entries — the registries a build needs but the install doesn't — with a *Copy
all* for the full set. This is the same host set the rendered script probes and
prints on a blocked install, surfaced up front so you can configure egress
before the first run.

The picker's module list isn't hardcoded — it fetches
[`/api/modules`](./api/modules.js), which derives the catalog (each module's
name + `software:` blurb, the params it takes, what it implies, and its
`need_host`/`want_host` set) straight from the `modules/` fragments. Add or
edit a fragment and the picker updates with no extra wiring. `base` is shown as
a fixed, always-included chip. Static files are matched before the `/:modules`
rewrite, so `/` and `/api/*` resolve to the page and the catalog while
`/java,android` still falls through to the renderer.

**Run it locally:**

```bash
node -e 'process.stdout.write(require("./api/env/render").render("java,android").body)' | bash -n -
npx vercel dev        # serves http://localhost:3000/env/java,android
```

CI runs two checks on each push/PR:

- [`render.yml`](./.github/workflows/render.yml) renders every module set and
  syntax-checks the output, so a fragment that breaks `bash -n` never lands.
- [`setup.yml`](./.github/workflows/setup.yml) renders `android,java` and
  actually runs it on a clean runner, then asserts `java` and `adb`
  work from the persisted profile and that a second run is a no-op — an
  end-to-end check that the setup really installs a usable environment.

## Tests

Two complementary suites, mirrored by two CI workflows:

- **Renderer unit tests** ([`test/`](./test), `node --test`, run by
  [`render.yml`](./.github/workflows/render.yml)) — the pure
  renderer/recommender: canonicalization, params, implications, recommendations.
  No browser, no network.
- **End-to-end tests** ([`tests/`](./tests),
  [`@playwright/test`](https://playwright.dev/), run by
  [`e2e.yml`](./.github/workflows/e2e.yml)) — the browser behaviour of the
  landing-page picker (`public/index.html`): autocomplete, chip selection, the
  live `curl … | bash` one-liner, the host allowlist, clipboard copy, and
  `#hash` sharing, plus committed screenshot baselines.

```bash
npm test            # renderer unit tests (node --test)
npm run test:e2e    # Playwright UI tests + screenshot comparison
npm run serve       # serve the app locally on :3000 (the picker + /api/*)
```

`tests/server.js` is a tiny stand-in for `vercel dev` (which needs a Vercel
login): it serves `public/` and mounts the real `api/**` handlers with the same
routing as `vercel.json`, so the picker behaves identically with no account or
secrets. Playwright boots it automatically via the `webServer` block in
[`playwright.config.js`](./playwright.config.js).

**Screenshots.** Each meaningful state yields two images: a committed
visual-regression baseline in
[`tests/__screenshots__/`](./tests/__screenshots__) (compared on every run, so a
UI change that alters pixels fails CI) and a labelled artifact PNG in
[`screenshots/`](./screenshots) (living documentation of the UI). Because
baselines are font/OS-sensitive, both the CI job and the baselines run **inside
the matching Playwright container** (`mcr.microsoft.com/playwright:v<version>`)
so rendering is identical. Regenerate them the same way after an intentional UI
change:

```bash
docker run --rm --ipc=host --network=host -v "$PWD":/work -w /work \
  mcr.microsoft.com/playwright:v1.60.0-noble npm run test:e2e:update
```

## Hosting roadmap

- **M1 — hardcoded.** *(superseded by M2)* Began as a single checked-in
  pre-rendered `java,android` artifact — zero infrastructure, demonstrating the
  contract — now removed in favour of the renderer below.
- **M2 — dynamic renderer.** *(built, see [`api/`](./api))* A Vercel Node
  function parses `/env/:modules`, canonicalizes the list, concatenates the
  `modules/` fragments, and streams `text/x-shellscript`.
- **M3 — domain.** *(done)* Live at `env.coo.ee/<modules>` (see "Domain" below).
- **M4 — picker.** *(done)* A landing page at `env.coo.ee/` autocompletes the
  module list and generates the one-liner (see [Landing page](#landing-page-the-picker)).

## Deploying

Deployed on Vercel behind `env.coo.ee`. These were the one-time account-level
steps (no secrets live in the repo), kept here for reference:

1. **Vercel Git integration** — import this repo once at
   <https://vercel.com/new>. Push to `main` → production deploy; PRs → preview
   URLs. Vercel auto-detects the `api/` functions and `vercel.json` routes.
2. **Domain** — Vercel project → Settings → Domains → add `env.coo.ee`, then in
   DNS add `CNAME  env -> cname.vercel-dns.com`.

## Domain

`env.coo.ee/<modules>` is the recommended shape:

- **Subdomain, not apex path** — isolates the curl-serving app, gets its own
  Vercel project + TLS, and avoids apex→www redirect chains that break
  `curl | bash`. Keep the apex `coo.ee` for a human landing page.
- **Comma path** is fine (the gitignore.io precedent); order is canonicalized
  server-side so it caches well.
- **Renders inline in a browser** — the handler negotiates on `Accept`: a
  browser (`Accept: text/html`) gets `text/plain` so the script displays in the
  tab for review instead of downloading, while `curl` and other tools get the
  semantically correct `text/x-shellscript`. Both send
  `Content-Disposition: inline` (no save-as), and `Vary: Accept` keeps the two
  representations cached separately. HTTPS only.
- **Later:** version pinning (`/java,android@v1`) for reproducible installs.

## Maven cache

[`maven-cache/`](./maven-cache) is the read-only Maven cache behind `maven.coo.ee`. It is not part of the
`env.coo.ee` service; it is here so that its tests run in public.

## License

[Apache License 2.0](./LICENSE).
