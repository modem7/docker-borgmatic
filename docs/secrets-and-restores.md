# Secrets and restores

## Two secret-file mechanisms

The image has two ways to read a secret from a file, and they reach different places. The README's [Secret files](../README.md#secret-files) section describes only the `_FILE` form.

| | `FILE__NAME=/path` | `BORG_NAME_FILE=/path` (also `YOUR_*`) |
| --- | --- | --- |
| Handled by | `init-envfile` oneshot, early in startup (`init-envfile/run:3-22`) | `svc-cron` service, when it starts (`svc-cron/run:46-67`) |
| Writes the value to | `/run/s6/container_environment/NAME` | The `crond` process environment **and**, since 2026-12-12, `/run/s6/container_environment/NAME` (`svc-cron/run:58-60`) |
| Visible to `docker exec <c> /command/with-contenv ...` | Yes | Yes, once `svc-cron` has started (images from 2026-12-12) |
| Visible to the command of `docker run IMAGE <command>` | Yes (`Dockerfile:30`, `S6_CMD_ARG0=/command/with-contenv`) | **No**: the command can start before `svc-cron` has run |
| Visible to scheduled backups | Yes | Yes |
| Overwrites an existing variable | Yes | Yes, and logs a note (`svc-cron/run:56`) |

So for one-shot `docker run IMAGE borgmatic ...` commands, pass the secret with `-e BORG_PASSPHRASE=...` or use `FILE__BORG_PASSPHRASE=/path`; `BORG_PASSPHRASE_FILE` is fine for scheduled backups and `docker exec`. The README's [Secret files](../README.md#secret-files) section says the same.

History: on images before 2026-12-12 `BORG_*_FILE` reached only `crond`, so `docker exec` sessions did not see it either. That was measured on 2026-12-12 on the published image (one container with both `BORG_PASSPHRASE_FILE` and `FILE__YOUR_X` set: only `YOUR_X` appeared in `/run/s6/container_environment/` and in `with-contenv`, while `/proc/<crond pid>/environ` had both) and fixed in [PR #309](https://github.com/modem7/docker-borgmatic/pull/309). The one-shot gap in the table is what #309 documents as still open; its author measured an empty value in 3 of 3 one-shot runs. `DEBUG_SECRETS=true` logs the values before and after expansion (`svc-cron/run:37-44,66`): it prints secrets into the container log.

Upstream borgmatic has its own credential mechanisms (container secrets, systemd credentials, KeePassXC and others). See [provide your passwords](https://torsion.org/borgmatic/how-to/provide-your-passwords/) and the [KeePassXC credential reference](https://torsion.org/borgmatic/reference/configuration/credentials/keepassxc/). This image adds a KeePassXC shim as an optional init script (`data/borgscripts/init-keepassxc-cli.sh`), because the real `keepassxc` package pulls in Qt.

## Restore paths

Restores run in the separate `borgmaticrestore` service from [`docker-compose.restore.yml`](../docker-compose.restore.yml), not in the scheduled container. A table fits better than a diagram here: the three paths differ by privilege and command, not by sequence.

| Need | Command | Service needs | Evidence |
| --- | --- | --- | --- |
| Restore known paths | `docker compose -f docker-compose.yml -f docker-compose.restore.yml run --rm borgmaticrestore borgmatic extract --archive latest --path mnt/source/... --destination /mnt/restore` | `/mnt/restore` mount (`BORG_RESTORE`). **No FUSE** | `README.md:399-412`, `docker-compose.restore.yml:12` |
| Browse an archive, copy selectively | Open a shell in `borgmaticrestore`, then `borgmatic mount --archive latest --mount-point /tmp/restore`, copy, `borgmatic umount` | `cap_add: SYS_ADMIN`, `/dev/fuse`, `apparmor:unconfined`, `label:disable` | `README.md:414-449`, `docker-compose.restore.yml:17-23,29` |
| Clear a stale lock | `borg break-lock /mnt/borg-repository` | The repository mount only | `README.md:451-457`, `docker-compose.restore.yml:11` |
| Restore a database dump | `borgmatic restore`, not `extract` | The database reachable from the container | `README.md:412`, [`restore` action](https://torsion.org/borgmatic/reference/command-line/actions/restore/) |

Details that are specific to the container:

- Archive names include the hostname by default, so `--archive latest` only finds archives made under the same hostname. The restore service sets `hostname: borgmatic` to match the main service (`docker-compose.restore.yml:9`); the main service does the same (`docker-compose.yml:8`).
- The restore service sets `CRON=false` so it never schedules backups (`docker-compose.restore.yml:28`). `command: /bin/bash` makes `run` open a shell (`docker-compose.restore.yml:29`).
- Mount archives somewhere other than `/mnt/restore` (the README uses `/tmp/restore`), because `/mnt/restore` is already the bind-mounted destination.
- A stale lock is what an interrupted backup leaves behind. Stopping the container with a backup still running longer than `stop_grace_period` is one way that happens, see [what `docker stop` does](backup-run.md#what-docker-stop-does). borgmatic also has a `break-lock` action ([reference](https://torsion.org/borgmatic/reference/command-line/actions/break-lock/)); break a lock only when you are sure no backup is running.

For how extraction works, how to extract single files and what the flags mean, use the upstream [extract a backup](https://torsion.org/borgmatic/how-to/extract-a-backup/) guide and [inspect your backups](https://torsion.org/borgmatic/how-to/inspect-your-backups/) for listing and mounting.
