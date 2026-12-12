# A backup run

## One scheduled run

`crond` starts `borgmatic-start`, a small wrapper that runs borgmatic in the background and waits for it. borgmatic then works through the hooks and actions you configured. Which hooks run is entirely your borgmatic config: the shipped [`data/borgmatic.d/config.yaml`](../data/borgmatic.d/config.yaml) only echoes text, and the Docker stop/start scripts are examples you opt into ([hook scripts](../README.md#hook-scripts)).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="diagrams/run-lifecycle-dark.svg">
  <img src="diagrams/run-lifecycle.svg" alt="Sequence diagram of one scheduled backup run. crond starts borgmatic-start, which runs borgmatic in the background. borgmatic stops labelled containers through the Docker socket, pings monitoring, dumps databases and creates the archive, then sends a finish ping or failure alerts, starts the containers again and returns its exit code." width="960">
</picture>

Optional parts are dashed. Steps 3, 4, 6 and 7 only happen if you configured them.

| Step | What happens | Evidence |
| :---: | --- | --- |
| 1 | `crond` runs the schedule. The default command is `borgmatic-start --stats -v 0 2>&1` | `svc-cron/run:73,82`, `svc-cron/run:110` |
| 2 | `borgmatic-start` starts `borgmatic "$@"` in the background and `wait`s for it | `root/usr/local/bin/borgmatic-start:5-7` |
| 3 | A `before: everything` hook runs `docker-stop.sh`, which stops every running container labelled `backup` (60 s per container) | `data/borgscripts/docker-stop.sh:29-30`, README "docker-stop.sh" (`README.md:558-579`) |
| 4 | borgmatic sends the Healthchecks "start" ping. **Dotted: the order relative to step 3 is not shown by any file here** | README "Healthchecks.io" (`README.md:153`), [upstream hook order](https://torsion.org/borgmatic/reference/configuration/command-hooks/#order-of-execution) |
| 5 | Database dumps (`postgresql_databases` and friends) and `borg create`, then prune and check as configured | README "Native database backup" (`README.md:673-688`), [upstream backup your databases](https://torsion.org/borgmatic/how-to/backup-your-databases/) |
| 6 | On success: a finish ping, plus Apprise if `states` includes `finish` | `README.md:153`, `README.md:301-319` |
| 7 | On error: a fail ping and Apprise alerts, plus any `after: everything` hook with `states: [fail]` | `README.md:290-299`, `data/borgscripts/docker-start.sh:12-19` |
| 8 | `after: everything` with `states: [finish, fail]` runs `docker-start.sh`, which restarts the compose stack with `docker compose start` | `data/borgscripts/docker-start.sh:12-19,30` |
| 9 | borgmatic exits and `borgmatic-start` ends with the status of `wait` | `root/usr/local/bin/borgmatic-start:7` |

Upstream owns the hook semantics: the [command hooks reference](https://torsion.org/borgmatic/reference/configuration/command-hooks/) lists the order of execution and the `states` filter, and [monitor your backups](https://torsion.org/borgmatic/how-to/monitor-your-backups/) and the [Healthchecks reference](https://torsion.org/borgmatic/reference/configuration/monitoring/healthchecks/) cover the pings.

### Where failure goes

- A failure during the backup (steps 5-7) sends the fail ping and runs `after` hooks whose `states` include `fail`. That is why the shipped example wires `docker-start.sh` to `[finish, fail]`: containers must not stay stopped after a failed backup.
- **A failing `before: everything` hook is different.** Upstream documents that errors in `everything` hooks "do not trigger error hooks or the fail state in monitoring hooks". `docker-stop.sh` runs with `set -euo pipefail` (`docker-stop.sh:26`), so if `docker container stop` fails, borgmatic errors but Healthchecks receives no fail ping. A missing success ping then has to be what alerts you. Whether the `after: everything` start hook still runs in that case is not shown by any file here; check upstream before relying on it.
- Soft failure: a `before` hook that exits 75 skips the run without raising an error (README "Soft failure", `README.md:377-391`).

## What `docker stop` does

`docker stop` (or `docker compose down`, or a host shutdown) sends SIGTERM to the container's PID 1, which is s6-overlay's `/init`. The wrapper `borgmatic-start` traps TERM, INT and HUP and forwards TERM to borgmatic (`borgmatic-start:3`), and the README says this lets borgmatic exit cleanly and release its repository lock (`README.md:217-231`).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="diagrams/stop-sequence-dark.svg">
  <img src="diagrams/stop-sequence.svg" alt="Sequence diagram of docker stop. Docker sends SIGTERM to s6-overlay, which stops cron and sends TERM to every process. borgmatic-start forwards it to borgmatic. With the default 3 second kill grace time s6 sends SIGKILL; with S6_KILL_GRACETIME raised borgmatic finishes and exits 0. Docker kills PID 1 itself when stop_grace_period runs out." width="960">
</picture>

| Step | What happens | Evidence |
| :---: | --- | --- |
| 1 | Docker sends SIGTERM to PID 1 and starts the `stop_grace_period` timer (`10m` in the example compose file) | `docker-compose.yml:47` |
| 2 | s6 stops `svc-cron`; `finish` logs `crond stopped by S6 shutdown (signal 15)` and keeps the container exit code | `svc-cron/finish:3-8`, `svc-cron/timeout-down:1` (5000 ms) |
| 3 | At the end of shutdown s6 sends TERM to all remaining processes, then KILL after `S6_KILL_GRACETIME` (default 3000 ms) | [s6-overlay README, `S6_KILL_GRACETIME`](https://github.com/just-containers/s6-overlay#customizing-s6-overlay-behaviour), measured below |
| 4 | `borgmatic-start` forwards TERM to borgmatic | `borgmatic-start:3` |
| 5 | borgmatic releases its lock and exits. **Dotted: that is borgmatic and Borg behaviour, not shown by a file here** | `README.md:219` |
| 6 | Default: s6 sends SIGKILL about 3 s after step 3 | measured below |
| 7 | With a larger `S6_KILL_GRACETIME`: borgmatic finishes, the container exits 0 | measured below |
| 8 | Docker kills PID 1 itself when `stop_grace_period` runs out. **Dotted: Docker behaviour, see [`docker stop`](https://docs.docker.com/reference/cli/docker/container/stop/)** | `docker-compose.yml:47` |

### Measured result: `stop_grace_period` alone is not enough

This contradicts the README's "Signal handling" section, which says to set `stop_grace_period` to give borgmatic time to finish. It was measured once on 2026-12-12 against the published `modem7/borgmatic-docker:latest`; treat it as one observation, not a benchmark.

Method: a stand-in `borgmatic` script was bind-mounted over `/usr/local/bin/borgmatic`. It answered `--version`, trapped TERM, logged, slept 20 s to simulate finishing up, then exited 0. The container ran `CRON='* * * * *'`, and `docker stop -t 120` was issued while the job was running.

| Setting | `docker stop -t 120` took | Stand-in backup |
| --- | --- | --- |
| Image defaults | 3.1 s | Received TERM, was killed before finishing |
| `-e S6_KILL_GRACETIME=60000` | 60.2 s | Received TERM, finished after 20 s, exit code 0 |

Two points follow from that:

- With the defaults, a long backup gets about three seconds after the signal, whatever `stop_grace_period` says. Borg then leaves a stale lock; see [Secrets and restores](secrets-and-restores.md#restore-paths) for clearing it.
- Raising `S6_KILL_GRACETIME` lets the backup finish, but in this run `docker stop` still waited the full 60 s although the stand-in had exited after about 20 s. Keep the value below `stop_grace_period`, or Docker's own SIGKILL (step 8) wins.

`S6_KILL_GRACETIME` can be set with `-e` or in the compose `environment:` block. Whether the image should ship a better default is a separate change; this page only records what was observed.

## Docker CLI support

`DOCKERCLI=true` installs `docker-cli` and `docker-cli-compose` at container start (`init-custom-packages/run:4-6`), and the version banner reports them (`svc-cron/run:9-15`). The CLI only works if you also mount `/var/run/docker.sock` (`docker-compose.yml:21-22`). Mounting that socket gives the container control of the host's Docker, so enable it only if you use the stop/start hooks.

Labelled containers are found by `docker ps -q -f label=backup` (`docker-stop.sh:21,29`). The start script runs `docker compose --project-directory "$COMPOSE_DIR" start`, which restarts only containers that already exist and does not recreate or pull (`docker-start.sh:8-10,30`). Without the CLI, the README shows talking to the socket API directly (`README.md:360-374`).

Using borgmatic's own hooks and variables is upstream behaviour; see [add preparation and cleanup steps](https://torsion.org/borgmatic/how-to/add-preparation-and-cleanup-steps-to-backups/).
