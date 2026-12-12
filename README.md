# sbx

**English** · [Español](README.es.md)

One Docker container per project for the cron jobs and scripts that run on repeat, so your computer stays clean. It also ships two hooks so Claude Code can schedule work inside that container and find out how each job ended.

## What it solves

- **Your machine fills up with schedulers.** Cron entries, launchd plists and `brew services` pile up across projects, and nobody remembers which one belongs to what. With `sbx`, every project's jobs live in its own `.sandbox/` folder, versioned with the project. Remove the project and nothing is left behind on the host.
- **Jobs written by an AI agent run with your full permissions.** The container mounts your code **read-only** at `/workspace` and gives jobs a single writable folder, `/out`. It runs with `no-new-privileges` and CPU and memory limits.
- **Claude Code can't see what happened after it schedules something.** Every job is wrapped by `sbx-run`, which saves its log and appends an event to `out/events.jsonl`. A hook hands Claude the jobs that finished since it last looked, so it can react without polling.
- **Agents reach for the host scheduler by habit.** A `PreToolUse` hook blocks `crontab`, `at`, `launchctl` and `brew services`, and tells Claude to use `sbx` instead.
- **Secrets leak into the container.** Each project's secrets live outside the repo, in `~/.config/sbx/<project>.env` (mode 600). Any `.env` inside the repo is masked with `/dev/null`, so jobs can't read it.
- **Docker Desktop leaves some containers stopped after a reboot, and their cron silently stops.** `sbx levantar` and `sbx vigia` bring them back.

## Requirements

bash, `jq`, `python3` (for the hook) and Docker with `docker compose`. Built and tested on macOS with Docker Desktop. Linux hasn't been tested.

## Installation

> **Before you install:** `install.sh` changes your Claude Code configuration. It adds three hooks (PreToolUse, SessionStart and UserPromptSubmit) to `~/.claude/settings.json`, links two scripts into `~/.claude/hooks/` and creates `~/.local/bin/sbx`. Before touching `settings.json` it saves a copy to `settings.json.bak-sbx`, and any file already at a destination is renamed to `.antes-de-sbx`. To undo it, restore that copy and delete the links.
>
> The hook `bloquear-cron-host.py` blocks `crontab`, `at`, `launchctl` and `brew services` on that machine, for every project.

```bash
git clone https://github.com/paso1studio/sbx.git ~/sbx
~/sbx/install.sh
```

It links `bin/sbx` → `~/.local/bin/sbx` and the hooks → `~/.claude/hooks/`, registers the hooks in `~/.claude/settings.json` and builds the base image. You can run it as many times as you like.

## Per-project sandbox

Each project gets a `.sandbox/` folder with its own Docker container. Cron jobs run inside it with [supercronic](https://github.com/aptible/supercronic), never on the host.

```
project/
└── .sandbox/
    ├── Dockerfile        FROM sbx-base:alpine | sbx-base:ubuntu
    ├── compose.yaml      project → /workspace (read-only), .sandbox/out → /out
    ├── crontab           the cron jobs, versioned with the project
    ├── packages.txt      apk/apt packages
    ├── requirements.txt  pip dependencies
    └── out/              logs, results and events.jsonl (git-ignored)
```

Quick start:

```bash
cd my-project
sbx init                                  # or: sbx init ubuntu (if you need glibc)
sbx up
sbx run hello python3 scripts/hello.py    # try a job once, right now
sbx cron add "*/15 * * * *" hello python3 scripts/hello.py
sbx inbox                                 # jobs that finished
```

| Command | What it does |
|---|---|
| `sbx init [alpine\|ubuntu]` | creates `.sandbox/` |
| `sbx up` / `down` / `sh` / `logs` | manages the container |
| `sbx cron add "*/15 * * * *" name python3 scripts/x.py` | adds a cron job and reloads it |
| `sbx cron ls` / `rm name` | lists or removes jobs (and reloads) |
| `sbx cron reload` | re-reads the crontab after editing it by hand: the container doesn't notice on its own |
| `sbx run name command...` | runs a job once, now |
| `sbx red` | can the container reach the internet? (`sbx-run` checks before every job) |
| `sbx inbox [--all\|--follow]` | jobs that finished |
| `sbx claude` | Claude Code inside the container (to run `/login`) |
| `sbx ps` | every sandbox on the machine |
| `sbx levantar` | starts every stopped sandbox on the machine |
| `sbx vigia up` / `down` / `logs` | a container that restarts them when Docker starts |

Cron times use the host's time zone: `sbx` passes it to the container as `TZ`.

Inside the container the code is read-only at `/workspace`. Everything a job writes goes to `/out` (`.sandbox/out/` on the host).

## Base image

`sbx base build` builds the base image on your machine, in two stages (`sandbox/base/Dockerfile`):

- **`base`**: Alpine or Ubuntu, [supercronic](https://github.com/aptible/supercronic), `uv` (pinned), `sbx-run` and the entrypoint. No Claude Code.
- **`claude`**: `base` plus Claude Code, downloaded from Anthropic's installer on your machine. This is what `sbx base build` tags as `sbx-base:alpine` / `sbx-base:ubuntu`, and what `sbx claude` needs.

### Prebuilt image (GitHub Container Registry)

The `base` stage is also published, public, at [`ghcr.io/paso1studio/sbx-base`](https://github.com/orgs/paso1studio/packages/container/package/sbx-base). It doesn't include Claude Code: Anthropic's software isn't redistributed.

| Tag | What it is |
|---|---|
| `alpine` | latest release, Alpine 3.22 |
| `ubuntu` | latest release, Ubuntu 24.04 (needed for glibc) |
| `alpine-v0.1.0`, `ubuntu-v0.1.0` | a specific release, which never changes |

There is no `latest` tag. Both images are multi-arch (`linux/amd64`, `linux/arm64`), run as the non-root user `sbx` and include supercronic, `uv` 0.13.9, `sbx-run` and the entrypoint. The time zone is UTC unless the container sets `TZ`.

```bash
docker pull ghcr.io/paso1studio/sbx-base:alpine
```

To skip the local build, point your project at it:

```dockerfile
# .sandbox/Dockerfile
FROM ghcr.io/paso1studio/sbx-base:alpine
```

For reproducible builds, use a release tag (`alpine-v0.1.0`) or pin the digest (`ghcr.io/paso1studio/sbx-base:alpine@sha256:...`). Releases are built by [a workflow](.github/workflows/publish-base.yml) that runs when a `v*` tag is pushed.

If you also want Claude Code in that image, install it in your project's Dockerfile, as a `USER sbx` step:

```dockerfile
ENV CLAUDE_CONFIG_DIR=/home/sbx/.claude DISABLE_AUTOUPDATER=1 USE_BUILTIN_RIPGREP=0
RUN curl -fsSL https://claude.ai/install.sh | bash
```

The published image is in UTC. The project's `compose.yaml` sets `TZ` from your machine's time zone (`SBX_TZ`, which `sbx` passes), so your cron times still follow your clock.

## Sandboxes that are down after a restart

Sandboxes use `restart: unless-stopped`, but Docker Desktop doesn't always bring all of them back when it starts: one may end up `Exited`, and which one changes from boot to boot. While it's down, its cron jobs don't run.

- `sbx levantar` starts every stopped `sbx-*` container as it was (it doesn't rebuild the image or recompute the `.env` masks). It skips those whose project folder no longer exists, so Docker doesn't create empty folders when mounting.
- `sbx vigia up` leaves a container running (`sandbox/vigia/`) that starts with Docker and, 30 seconds later, restarts the sandboxes that boot left down; it retries once a minute, up to 10 times. It doesn't touch a sandbox you stopped by hand later, or one that was already down before: `sbx levantar` is for those. You install it once for the whole machine.

The watchdog mounts the Docker socket, so it can control all of Docker. That's why it runs with no network, a read-only filesystem, no capabilities and its script baked into the image. It only helps if Docker itself starts: turn on "Start Docker Desktop when you sign in" in Docker Desktop.

The watchdog also checks every 2 minutes that each sandbox can reach the internet, using `docker exec` against two different providers. A sandbox that loses its network while the others still have it is restarted after 2 failed checks, at most 3 times per hour. If every sandbox fails at once, the Mac or Docker itself is offline, so nothing is restarted and the failure is only recorded. Both the outage and the recovery show up as `red` events in the project's inbox, and once the network is back `sbx-autoreparar` relaunches the jobs that failed. Settings: `VIGIA_RED_CADA`, `VIGIA_RED_FALLAS`, `VIGIA_RED_MAX_REINICIOS`. Apply changes with `sbx vigia up`.

## Automatic repair (`sbx-autoreparar`)

A job that watches what broke and fixes it with Claude Code agents before alerting. Every 15 minutes it checks the last event of each sandbox job and, if the project sets `AUTOREPARAR_REPO`, the last run of each GitHub Actions workflow on the main branch. Each failure goes through three agents (`claude -p`, using the sandbox's Claude Code login, never the API): **investigate** (classifies it as transient, code or external), **fix** (in its own clone under `out/autoreparar/<id>/repo`, branch `autoreparar/<id>`) and **test** (runs the repo's checks; up to two fix rounds). Then it opens the PR, waits for CI and relaunches what failed. It merges only with `AUTOREPARAR_MERGE=1`. Telegram gets one line once things are fixed, and a request for help only when a person is needed. Settings are documented at the top of `sandbox/base/sbx-autoreparar`.

```bash
sbx cron add "*/15 7-23 * * *" autoreparar sbx-autoreparar
AUTOREPARAR_SECO=1 sbx run autoreparar-test sbx-autoreparar   # dry run: investigate and report, change nothing
```

## No network in the container (`sbx-red`)

Before every job, `sbx-run` checks whether the container can reach the internet (`curl` to `https://api.github.com`, falling back to `https://www.google.com`: DNS, TCP and TLS). If it can't, the job doesn't run (exit 69) and the inbox gets **one** `red-caida` event whose log shows what each target answered and says Docker Desktop needs a restart. While the outage lasts there's one reminder per hour, not one event per skipped job. When the network is back, a `red-volvio` event lists the jobs that didn't run: they run at their next scheduled time, or by hand with `sbx run`. `sbx-autoreparar` ignores both events, and since it also runs through `sbx-run`, it doesn't spend agents investigating connection errors while offline.

`sbx red` runs the same check from the Mac. Settings: `SBX_CHEQUEO_RED=0` turns it off (jobs that don't need the network), `SBX_RED_DESTINOS` changes the URLs and `SBX_RED_AVISO_CADA` the reminder interval (3600 s). A container with `network_mode: none` isn't checked. To get it into an existing sandbox: `sbx base build`, then `sbx up` in the project.

Why inside the container and not in the watchdog: on 2026-12-11 the Mac went to sleep, Docker Desktop's network was down for almost 6 hours, and jobs failed with errors that looked like a database problem. The watchdog never noticed because the Docker API answered every `docker ps` with a 500. Inside the container, supercronic and `sbx-run` kept running.

**Restarting Docker Desktop automatically: no.** The alert is enough:

- The watchdog lives inside Docker's VM and can't restart Docker Desktop. On the Mac it would need something scheduled on the host, which this setup forbids; a Claude Code hook only acts while a session is open, and then someone is already there to be told.
- Restarting Docker stops every container on the Mac: jobs halfway through, other sandboxes, other projects' development databases.
- That same day, after the 20:17 restart the network broke again at 20:47 and Docker ended up in an error dialog that needed a person. An automatic restart loop would have made it worse.

The `sandbox-inbox.sh` hook asks Claude to report an unresolved `red-caida` and not to restart Docker without the user's OK.

## How Claude Code finds out

`sbx-run` wraps every job: it saves the log in `out/runs/` and appends a line to `out/events.jsonl`. The `sandbox-inbox.sh` hook (SessionStart and UserPromptSubmit) passes Claude the events it hasn't seen yet. To wait for a job live: Monitor with `sbx inbox --follow`.

## Blocking cron on the host

`bloquear-cron-host.py` (PreToolUse) blocks `crontab`, `at`, `launchctl load/bootstrap`, `brew services start` and writes to `~/Library/LaunchAgents`, and tells Claude to use `sbx`. It ignores the body of heredocs, which is text and not commands.

## Suggested rule for your CLAUDE.md

The hook enforces the rule; this explains to Claude how to work with it from the start.

```markdown
## Cron jobs run in the project's sandbox

- Every cron job or repeating process runs inside the project's container, never on the host. No `crontab`, `launchctl`, `brew services` or `at`.
- The sandbox is the project's `.sandbox/` folder, managed with `sbx`: `sbx init` (or `sbx init ubuntu`) → `sbx up`, then `sbx cron add "<expr>" <name> <command...>`. `sbx run <name> <command...>` tries it once.
- Inside the container the code is at `/workspace`, read-only. Anything a job generates goes to `/out` (`.sandbox/out/` on the host).
- Each finished job leaves an event in `.sandbox/out/events.jsonl`; a hook passes you the new ones. To wait for one, use Monitor with `sbx inbox --follow`.
```

## License

[MIT](LICENSE)
