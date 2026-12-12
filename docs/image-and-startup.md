# Image and startup

## How the image is built

The [`Dockerfile`](../Dockerfile) is multi-stage and multi-arch (`linux/amd64`, `linux/arm64`).

| Step | What happens | Source |
| --- | --- | --- |
| Base | `python:<PYTHON_VERSION>-alpine<ALPINE_VERSION>`, with `uv` copied in from `ghcr.io/astral-sh/uv` for the install step only | `Dockerfile:3-9` |
| Architecture | A per-arch stage sets `S6_OVERLAY_ARCH` (`x86_64` or `aarch64`) from `TARGETARCH` | `Dockerfile:14-21` |
| System packages | Borg runtime libraries, database clients (MariaDB, PostgreSQL, MongoDB, SQLite), `fuse`, `sshfs`, `btrfs-progs`, `logrotate`, `curl` and others, in their own cacheable layer | `Dockerfile:33-58` |
| S6 overlay | Four tarballs unpacked over `/` | `Dockerfile:60-75` |
| Python packages | `requirements.txt` installed with `uv pip install --require-hashes`. Then `borgmatic-bash-completion` is added and the borgmatic entry point is renamed to `borgmatic.bin` | `Dockerfile:77-88` |
| Overlay files | `root/` copied over `/` with mode `744`. This supplies the s6 services, `borgmatic-start`, and a small `borgmatic` wrapper that `exec`s `borgmatic.bin` | `Dockerfile:90`, `root/usr/local/bin/borgmatic` |
| Volumes and entrypoint | Three `VOLUME`s (borgmatic state, Borg config, Borg cache), `ENTRYPOINT ["/init"]` | `Dockerfile:92-96` |

S6 behaviour is tuned by `ENV` at `Dockerfile:25-31`. `S6_KILL_GRACETIME` and `S6_SERVICES_GRACETIME` keep their s6-overlay defaults (3000 ms each); [what `docker stop` does](backup-run.md#what-docker-stop-does) explains how a running backup is waited for anyway.

Published tags are derived from `requirements.in` by the Woodpecker pipeline (`latest` and `<borgmatic>-<borg>`), see [`.woodpecker.yml`](../.woodpecker.yml). [`CI.yml`](../.github/workflows/CI.yml) lints the Dockerfile and runs the functional tests. Neither runs for changes under `docs/` or to `README.md`.

## What starts, in what order

`/init` is s6-overlay. It starts the `user` bundle, whose members and dependencies are plain files under `root/etc/s6-overlay/s6-rc.d/`.

| Order | Service | Type | What it does | Source |
| :---: | --- | --- | --- | --- |
| 1 | `init-envfile` | oneshot | For every `FILE__NAME=/path`, writes the file content to `/run/s6/container_environment/NAME` and removes the `FILE__` variable | `init-envfile/run:3-22` |
| 2 | `init-custom-packages` | oneshot | With `DOCKERCLI=true`, runs `apk add docker-cli docker-cli-compose`. With `EXTRA_PKGS`, installs those too | `init-custom-packages/run:3-18`, `dependencies.d/init-envfile` |
| 3 | `init-custom-scripts` | oneshot | Runs `/custom-cont-init.d/*.sh` in filename order. A non-zero exit only logs a warning | `init-custom-scripts/run:3-22`, `dependencies.d/init-custom-packages` |
| 4 | `init-config-end` | oneshot | Empty marker that ends init | `init-config-end/up:1`, `dependencies.d/` |
| 5 | `svc-cron` | longrun | Prints versions, expands `*_FILE` secrets, writes the crontab, then `exec`s `crond -f`. Its `finish` script holds shutdown until a running backup exits | `svc-cron/run`, `svc-cron/finish`, `dependencies.d/init-config-end` |
| 5 | `svc-cron-log` | longrun | Prefixes every line of `svc-cron` output with a timestamp. Everything goes to Docker's log driver | `svc-cron-log/run:3-5`, `svc-cron/producer-for` |

`DOCKERCLI=true` therefore installs the Docker CLI **at every container start**, not at build time. The container needs network access to an Alpine mirror at that moment.

## Scheduling

`svc-cron/run` decides the crontab in this order (the README's [Scheduling](../README.md#scheduling) section has the user-facing version):

1. `CRON=false` writes a comment-only crontab: no scheduled backups (`svc-cron/run:68-71`).
2. `CRON` set: `<CRON> <CRON_COMMAND>` becomes the only entry. `CRON_COMMAND` defaults to `borgmatic-start --stats -v 0 2>&1` (`svc-cron/run:72-75`).
3. Otherwise `/etc/borgmatic.d/crontab.txt` if present, else `0 1 * * *` plus the default command (`svc-cron/run:76-84`).
4. `EXTRA_CRON` is appended whichever branch ran (`svc-cron/run:86`).

A crontab that calls `borgmatic` directly instead of `borgmatic-start` produces a startup warning, because SIGTERM would not be forwarded (`svc-cron/run:90-106`). The cron expression syntax itself is BusyBox `crond`, not borgmatic.

## What the container touches

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="diagrams/architecture-dark.svg">
  <img src="diagrams/architecture.svg" alt="Architecture diagram. The borgmatic container reads mounted source data, hook scripts, secret files and an optional KeePassXC database, uses the config, Borg state and repository mounts, and calls the optional Docker socket, Healthchecks.io and Apprise. A separate restore container uses the repository and writes to a restore target." width="960">
</picture>

The diagram shows one container that mostly reads from the host and writes only to the repository and Borg state, plus the separate restore run. Dashed boxes are optional, `RO` marks a read-only mount, `EXT` marks a service outside your host.

| Arrow | Meaning | Evidence |
| :---: | --- | --- |
| 1 | Source data mounted read-only at `/mnt/source` | `docker-compose.yml:10` |
| 2 | Hook scripts, optional, mounted read-only at `/borgscripts` | `docker-compose.yml:17-18` (commented), README "Hook scripts" (`README.md:520-526`) |
| 3 | Secret files: `*_FILE` and `FILE__*` variables point at files | `svc-cron/run:46-64`, `init-envfile/run:3-22`, README "Secret files" (`README.md:233-244`) |
| 4 | KeePassXC database and shim, optional, mounted read-only | `data/borgscripts/init-keepassxc-cli.sh:1-17`, README "KeePassXC credential support" (`README.md:641-671`) |
| 5 | Docker socket, only useful with `DOCKERCLI=true` | `init-custom-packages/run:4-6`, `docker-compose.yml:21-22` (commented) |
| 6 | Healthchecks.io ping URL | README "Healthchecks.io" (`README.md:139-155`) |
| 7 | Apprise notification targets | README "Notifications with Apprise" (`README.md:286-322`) |
| 8 | Config directory with config files and `crontab.txt` | `docker-compose.yml:12`, `svc-cron/run:77-79` |
| 9 | Borg config, cache, SSH keys and borgmatic state | `docker-compose.yml:13-16` |
| 10 | Repository | `docker-compose.yml:11` |
| 11 | The restore container uses the same repository mount | `docker-compose.restore.yml:11` |
| 12 | Restore target `BORG_RESTORE` mounted at `/mnt/restore`, with FUSE privileges | `docker-compose.restore.yml:12,17-23` |

The restore container also shares the config, Borg config, SSH and cache mounts (`docker-compose.restore.yml:13-16`); only the repository edge is drawn to keep the picture readable.
