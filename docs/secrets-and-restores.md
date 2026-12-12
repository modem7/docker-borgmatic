# Secrets and restores

## Two secret-file mechanisms

The image has two ways to read a secret from a file, and they reach different places. The README's [Secret files](../README.md#secret-files) section describes only the `_FILE` form.

| | `FILE__NAME=/path` | `BORG_NAME_FILE=/path` (also `YOUR_*`) |
| --- | --- | --- |
| Handled by | `init-envfile` oneshot, early in startup (`init-envfile/run:3-22`) | `svc-cron` service, when it starts (`svc-cron/run:46-64`) |
| Writes the value to | `/run/s6/container_environment/NAME` | An exported variable in the `crond` process, inherited by cron jobs |
| Visible to `docker exec <c> /command/with-contenv ...` | Yes | No |
| Visible to the command of `docker run IMAGE <command>` | Yes (`Dockerfile:30`, `S6_CMD_ARG0=/command/with-contenv`) | No |
| Visible to scheduled backups | Yes | Yes |
| Overwrites an existing variable | Yes | Yes, and logs a note (`svc-cron/run:56`) |

Measured once on 2026-12-12 on the published `modem7/borgmatic-docker:latest`, with one container started with both `BORG_PASSPHRASE_FILE=/s/sec.txt` and `FILE__YOUR_X=/s/sec.txt`:

- The startup log showed `[init-envfile] Set YOUR_X from /s/sec.txt` and `Setting BORG_PASSPHRASE from the content of /s/sec.txt`.
- `/run/s6/container_environment/` contained `YOUR_X` with the file content, but no `BORG_PASSPHRASE`.
- `docker exec ... /command/with-contenv sh -c 'echo $YOUR_X'` printed the value; the same for `$BORG_PASSPHRASE` printed nothing.
- `/proc/<crond pid>/environ` contained both values.

So with only `BORG_PASSPHRASE_FILE` set, scheduled backups get the passphrase, but manual `docker exec` commands and one-shot `docker run ... borgmatic list` commands do not, and the README's "Manual commands with secrets" recipe (`cat /run/s6/container_environment/BORG_PASSPHRASE`) fails. For manual use, prefer `FILE__BORG_PASSPHRASE`, which both paths see. `DEBUG_SECRETS=true` logs the values before and after expansion (`svc-cron/run:37-44,66`): it prints secrets into the container log.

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
- A stale lock is what an interrupted backup leaves behind. The [`docker stop` measurement](backup-run.md#what-docker-stop-does) shows one way that happens with default settings. borgmatic also has a `break-lock` action ([reference](https://torsion.org/borgmatic/reference/command-line/actions/break-lock/)); break a lock only when you are sure no backup is running.

For how extraction works, how to extract single files and what the flags mean, use the upstream [extract a backup](https://torsion.org/borgmatic/how-to/extract-a-backup/) guide and [inspect your backups](https://torsion.org/borgmatic/how-to/inspect-your-backups/) for listing and mounting.
