# Environment options

Every variable this image reads. For Borg and borgmatic's own environment variables see the [Borg](https://borgbackup.readthedocs.io/) and [borgmatic](https://torsion.org/borgmatic/) documentation; they pass through unchanged.

**Booleans** (`DOCKERCLI`, `DEBUG_SECRETS`, `STRICT_INIT` and the other on/off options) are parsed by one function (`root/usr/local/lib/docker-borgmatic/common.sh`, `is_true`): `true`, `1`, `yes` or `on`, in any case, means on. Anything else, including unset and empty, means off. Exception: `CRON=false` is a schedule value, not a boolean, and only `false` (any case) disables.

| Variable | Read by | Behaviour |
| --- | --- | --- |
| `TZ` | `svc-cron/run` | Container time zone, default `Europe/London`. A name that is not in `/usr/share/zoneinfo` (and is not a POSIX string such as `CET-1CEST`) logs a warning and cron runs in UTC |
| `BORG_PASSPHRASE`, `BORG_PASSPHRASE_FILE`, `FILE__*` | `init-envfile/run` | See [Secrets and restores](secrets-and-restores.md). A missing file is logged; with `STRICT_INIT` it stops the container |
| `BORG_RSH` | Borg | Passed through unchanged; not validated |
| `CRON` | `svc-cron/run` | Schedule (five fields or an `@hourly`, `@daily`, `@weekly`, `@monthly`, `@yearly`, `@reboot` macro). `false` disables the default schedule. Empty counts as unset. An invalid value is logged as an error, because `crond` would silently ignore the line |
| `CRON_COMMAND` | `svc-cron/run` | Command for the `CRON` entry, default `borgmatic-start --stats -v 0 2>&1`. One line only. Ignored, with a warning, unless `CRON` is set |
| `EXTRA_CRON` | `svc-cron/run` | Extra crontab lines appended verbatim, also when `CRON=false`; each line's schedule is checked |
| `DOCKERCLI` | `init-custom-packages/run` | Boolean. Installs `docker-cli` and `docker-cli-compose` at every start (needs network) |
| `EXTRA_PKGS` | `init-custom-packages/run` | Space-separated Alpine packages, installed at every start. Entries starting with `-` are rejected |
| `DEBUG_SECRETS` | `init-envfile/run` | Boolean. Logs whether passphrase variables are set and their length, never the values |
| `STRICT_INIT` | `common.sh` | Boolean. Turns the logged errors below into a stop with exit code 1 |
| `INIT_REPO` | `init-borgmatic/run` | Boolean. Runs `borgmatic repo-create --encryption $ENCRYPTION` at startup. [`repo-create`](https://torsion.org/borgmatic/reference/command-line/actions/repo-create/) does nothing when the repository already exists, but a different `ENCRYPTION` than the existing repository's is an error. Needs a valid config. Back up the key it creates |
| `ENCRYPTION` | `init-borgmatic/run` | Mode for `INIT_REPO`, default `repokey-blake2` |
| `VALIDATE_CONFIG` | `init-borgmatic/run` | On by default: `borgmatic config validate` at startup, errors logged (fatal with `STRICT_INIT`). `false` (or `0`, `no`, `off`) skips it. Skipped when no config file exists |
| `BACKUP_ON_START` | `svc-cron/run` | Boolean. One backup when the container starts, using `CRON_COMMAND` or the default command, without jitter. Ignored with `CRON=false`. Combine with `BORGMATIC_LOCK` to avoid meeting a scheduled run |
| `GENERATE_SSH_KEY` | `init-ssh/run` | Boolean. Creates `/root/.ssh/id_ed25519` if missing and prints the public key at every start |
| `SSH_KNOWN_HOSTS` | `init-ssh/run` | Host key lines in `known_hosts` format, one per line; missing ones are appended. Pins the keys |
| `SSH_KEYSCAN_HOSTS` | `init-ssh/run` | Space-separated `host` or `host:port`; keys are fetched with `ssh-keyscan` unless already known. Trusts the network on first use, so pin with `SSH_KNOWN_HOSTS` where it matters. Writes `/root/.ssh/known_hosts`; a `BORG_RSH` that sets another `UserKnownHostsFile` bypasses it |
| `SSH_HOST_KEY_CHECK` | `ssh-host-key-check` | `warn` (default), `fail` or `off` (also `false`, `no`, `0`). See [SSH host key warnings](#ssh-host-key-warnings) |
| `SSH_HOST_KEY_NOTIFY_URL` | `ssh-host-key-check` | [Apprise](https://github.com/caronc/apprise/wiki) URL(s), space separated, sent a message when a check finds a problem. `FILE__SSH_HOST_KEY_NOTIFY_URL` reads it from a file. Off when unset |
| `SSH_HOST_KEY_HEALTHCHECK` | `healthcheck` | On by default: a recorded host key problem makes the container unhealthy. `false` (or `0`, `no`, `off`) keeps the warnings without that |
| `EXTRA_PIP` | `init-custom-packages/run` | Space-separated PyPI packages installed with `pip` at every start into the image's Python (shared with borgmatic: pin versions). No compiler is installed; add `build-base` to `EXTRA_PKGS` if a package must build |
| `HEALTHCHECK_MAX_AGE` | `healthcheck` | Seconds, or with a suffix `s`, `m`, `h`, `d` (`25h`). The image health check then also fails when no `borgmatic-start` run has succeeded within that time. Counted from container start until the first success. Off when unset |
| `BORGMATIC_LOCK` | `borgmatic-start` | Boolean. A run that finds another `borgmatic-start` still running logs a line and exits 75 instead of starting a second borgmatic. Per container: Borg's own repository lock still guards shared repositories |
| `CRON_JITTER` | `borgmatic-start` | Seconds. Sleeps a random 0 to N seconds before borgmatic starts. Skipped when stdin is a terminal (`docker exec -it`) |
| `NICE` | `borgmatic-start` | `nice` value for borgmatic, for example `10` |
| `IONICE` | `borgmatic-start` | `idle`, `best-effort[:0-7]` or `realtime[:0-7]`, using BusyBox `ionice` |

## Startup order and failures

`init-envfile`, `init-custom-packages` (apk, pip), `init-ssh`, `init-custom-scripts`, `init-borgmatic`, then `crond`. Custom scripts therefore see the SSH key and installed packages, and `INIT_REPO` sees anything they set up (a mounted drive, for instance). The repository is created before the first scheduled or startup backup.

## SSH host key warnings

With `StrictHostKeyChecking no`, ssh connects even when the server's host key has changed, and backups keep succeeding with only `Remote:` lines in the log. For every `ssh://` or `user@host:path` repository in your borgmatic config, the image checks two things:

- **Checking is off**: ssh's effective settings (`ssh -G`, so `~/.ssh/config`, `ssh_command` and `BORG_RSH` all count) have `StrictHostKeyChecking no`, or `accept-new` with `known_hosts` on `/dev/null`.
- **The key changed**: a connection with checking forced on, which does not log in, finds a key that does not match `known_hosts`. This runs even when checking is off.

It runs at startup and before every run that goes through `borgmatic`, including cron jobs that call `borgmatic` directly. A problem is logged as `[ssh-check] WARNING`, sent to `SSH_HOST_KEY_NOTIFY_URL` if set, and makes the [health check](#health-check-and-last-success) fail until a later check passes. To re-check after fixing it: `docker exec borgmatic ssh-host-key-check`.

Backups are not stopped. With `SSH_HOST_KEY_CHECK=fail`, a run with a problem exits 78 and borgmatic is not started, so borgmatic's own `fail` hooks do not fire: use the notification URL or monitor the health check. `INIT_REPO` is not blocked. Startup never stops the container, with or without `STRICT_INIT`.

The fix for a disabled check is `StrictHostKeyChecking accept-new` (or `yes`, with the key pinned through `SSH_KNOWN_HOSTS`). ssh then refuses a changed key, the backup fails and your borgmatic `fail` hooks run.

Limits:

- Each check opens one extra connection per repository. The server may log it as a connection closed before authentication.
- A key change cannot be detected when the server cannot be reached (an earlier finding still counts) or has no entry in `known_hosts` yet. The checking-off warning still appears.
- After an upgrade, a container with checking off turns unhealthy. With a tool that restarts unhealthy containers that becomes a restart loop (and `BACKUP_ON_START` backs up each time): fix the SSH setting or set `SSH_HOST_KEY_HEALTHCHECK=false`.
- An SSH command other than plain `ssh` (`sshpass`, a script) is not checked, and a note says so. Jump hosts are not checked.
- Only repositories in the config are checked, not one given just on the command line.

## Health check and "last success"

The image has a `HEALTHCHECK` (`Dockerfile:115-118`, script `root/usr/local/bin/healthcheck`): every 60 s it passes while `crond` runs and no [SSH host key problem](#ssh-host-key-warnings) is recorded. The five-minute start period covers package installs. With `HEALTHCHECK_MAX_AGE` it also fails when the last successful `borgmatic-start` run (a timestamp in `/root/.local/state/borgmatic/last-success`, on the state volume) is older than the limit. Any `borgmatic-start` invocation that exits 0 counts, including `list`; use one dedicated cron job per kind of work if that matters. A stale or absent container-wide health status only matters if something reads it (Compose `depends_on: condition: service_healthy`, autoheal tools, monitoring).

The shared option behaviours (lock, jitter, nice) only apply to commands that go through `borgmatic-start`, which is the default cron command. A one-shot `docker run IMAGE borgmatic ...` calls `borgmatic` directly and is unaffected. Variables are read from the container environment, so set them on the container, not with `docker exec -e`.

## Failure handling and `STRICT_INIT`

Without `STRICT_INIT`, init problems are logged as `ERROR` lines and the container carries on, so scheduled backups still run when, say, a package mirror is down. With `STRICT_INIT=true` the container stops with exit code 1 instead, so an orchestrator notices:

- `apk add` for `DOCKERCLI` or `EXTRA_PKGS` fails after three attempts (before this change a failing `EXTRA_PKGS` left the container running with no `crond`, so no backup ever ran, and nothing said so)
- `CRON` or an `EXTRA_CRON` line has an invalid schedule, or `CRON_COMMAND` has several lines
- `DOCKERCLI` is set but the Docker CLI is missing
- a `*_FILE` or `FILE__*` secret points at a missing or empty file
- a `/custom-cont-init.d/*.sh` script exits non-zero

## Reviewed, no change

`S6_LOGGING=1`, `S6_VERBOSITY=0`, `S6_CMD_WAIT_FOR_SERVICES=1` and `S6_CMD_WAIT_FOR_SERVICES_MAXTIME=0` stay as they are (`Dockerfile:43-50`): the zero maximum wait is what lets a slow `apk add` finish before a one-shot command runs. `S6_KILL_GRACETIME` keeps its default; see [what `docker stop` does](backup-run.md#what-docker-stop-does). `crond` keeps running with `CRON=false`: a one-shot command and the image health check expect it, and an idle `crond` costs nothing.
