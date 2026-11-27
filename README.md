# deploy-backup

The nightly backup of a server of the Societal Analytics Lab: `/opt` with [restic](https://restic.net), encrypted, after checking that the apps' database dumps are recent. Cloned to `/opt/backup` on every server. (The other layer, whole-server backups, is done by VU IT.)

| File | Contents |
| --- | --- |
| `backup.sh` | The backup: checks the dumps, `restic backup`, removes old backups, `restic check`, reports to the monitoring URL |
| `backup.service`, `backup.timer` | Run it every night (03:30, within half an hour) |
| `setup.sh` | Sets it all up on a server: `sudo /opt/backup/setup.sh [<ping url>]` |
| `restic.sh` | restic with this server's settings, for checks and restores: `sudo ./restic.sh snapshots` |

Everything needed to restore an app is in its folder in `/opt`: its `compose.yml` and `.env`, its files (`data/`) and its databases as dumps (`backups/`), made every day by the app itself ([Docker Compose](https://vu-societal-analytics.github.io/societal-analytics-lab-infra/docker/)).

Every night it:

1. **checks the database dumps:** every `/opt/<app>/backups` folder must have a dump from the last 26 hours, otherwise the app's backup service has stopped;
2. **backs up `/opt`** with [restic](https://restic.net): encrypted on the server, before anything leaves it, and only the changes since the last backup;
3. **removes old backups:** it keeps the last 7 daily, 4 weekly and 6 monthly backups, so data deleted on the server can remain in these backups for up to 6 months;
4. **checks the backups:** the structure every night, and on Sundays also a sample of 5% of the data itself;
5. **copies the new backups off-site,** if set up ([Off-site copy](#off-site-copy));
6. **reports the result** to the monitoring, which emails us when a backup failed or didn't run ([Monitoring](#monitoring)).

> [!WARNING]
> **Local backups alone don't survive losing the server**
>
> The backups are stored on the server itself (`/var/backups/restic`). They protect against mistakes (a deleted file, a failed upgrade), but **not against losing the server**: for that, set up the [off-site copy](#off-site-copy) (besides the server backups of VU IT).
>
> The database server is not covered by this page yet. **TODO**

## Setting up a server

First create a check for the server in the lab's healthchecks.io project ([Monitoring](#monitoring)), and copy its ping URL. Then clone the job, and run its setup script with that URL:

```bash
sudo git clone https://github.com/vu-societal-analytics/deploy-backup.git /opt/backup
```

```bash
sudo /opt/backup/setup.sh https://hc-ping.com/<uuid>
```

The script ([`setup.sh`](https://github.com/vu-societal-analytics/deploy-backup/blob/main/setup.sh)) can safely run again: it never replaces a password or a repository that exists. It:

1. makes `/opt/backup` readable only by root (the job must read every app's files and secrets, so it runs as root);
2. creates the encryption password in `/etc/restic/password`, readable only by root;
3. puts the ping URL in `/etc/restic/env`;
4. creates the repository, where restic keeps the backups (for now `/var/backups/restic`);
5. turns on the timer: every night between 03:30 and 04:00, and catching up after a night the server was off.

> [!CAUTION]
> **Store the password in the password manager**
>
> Without the password, the backups can't be read: not by us, and not by anyone else. Store it in the lab's password manager, accessible to at least two people: `sudo cat /etc/restic/password`.

Then make the first backup, and check it (healthchecks.io should show it too):

```bash
sudo systemctl start backup.service
```

```bash
journalctl -u backup.service -n 50
```

Updating the job later: `sudo git -C /opt/backup pull`. For every other restic command, use `restic.sh` from `/opt/backup`: it runs restic with this server's settings (`/etc/restic/env`).

## Monitoring

A backup that silently stopped is the most common way to lose data. So every run reports to [healthchecks.io](https://healthchecks.io): a ping at the start, and one with the result at the end. Healthchecks.io emails us when a run failed, and also when no run arrived for a day (e.g. the server was off, or the timer broke). It only receives these pings, no data. The free plan covers 20 checks.

For each server, in the lab's healthchecks.io project (**TODO: create the account and project; who has access**): add a check named after the server, with **Period** 1 day, **Grace** 2 hours, and the email addresses to notify. Its ping URL goes to `setup.sh`, or later in `/etc/restic/env` as `PING_URL=<url>`.

## Checking

* **When it last ran, and when it runs next:** `systemctl list-timers backup.timer`.
* **Whether it worked:** `systemctl status backup.service` (`status=0/SUCCESS`), and the details with `journalctl -u backup.service -n 50`. A missing dump or unreadable files make the run fail, even though the rest is backed up.
* **The backups:** `sudo ./restic.sh snapshots`, and what is in the latest: `sudo ./restic.sh ls latest`.

While there are fewer than 7 days of backups, restic keeps a few extra; that sorts itself out.

## Leaving something out

`/etc/restic/excludes` (optional, readable only by root) lists what to leave out, one pattern per line, e.g. large files in an app's folder that can be downloaded again:

```
/opt/<app>/models
```

## Restoring

From `/opt/backup`. Restore into a separate folder first, and copy back what you need:

```bash
sudo ./restic.sh restore latest --target /tmp/restore --include /opt/<app>/<file or folder>
```

The files are then in `/tmp/restore/opt/<app>/...`. Stop the app (`sudo docker compose down`, without `-v`), copy the files back with `sudo cp -a`, and start it again. An older backup: use its ID from `snapshots` instead of `latest`.

* **A database:** restore its dump the same way (`--include /opt/<app>/backups`), and load it ([Restoring a dump](https://vu-societal-analytics.github.io/societal-analytics-lab-infra/docker/#restoring-a-database-dump); Keycloak: [Backups](https://github.com/vu-societal-analytics/deploy-keycloak/blob/main/INSTALL.md#9-backups)).
* **A whole app on a new server:** restore `/opt/<app>`, and start it with `sudo docker compose up -d`; then load its database dump.

**Test a restore** after setting up the backups, and then twice a year: a backup that can't be restored is no backup.

## Off-site copy

Every night, after the local backup, the new backups are copied to a second repository elsewhere (`restic copy`: only what is new, still encrypted), and old ones are removed there too. Restores normally come from the local copy; the off-site copy is for losing the server. We use Cloudflare R2 (S3-compatible, the first 10 GB free); any S3 storage works the same way.

**In Cloudflare** (a lab account that at least two people can access):

1. **R2 → Create bucket:** one per server, named after it (e.g. `sal-keycloak`), with **Location: Jurisdiction EU**.
2. **The bucket → Settings → Bucket lock rules:** one rule per prefix, each with **30 days** retention:

    | Rule name (anything) | Prefix |
    | --- | --- |
    | `data` | `data/` |
    | `snapshots` | `snapshots/` |
    | `keys` | `keys/` |
    | `config` | `config` (a single file: no slash) |

    Nothing under these can then be deleted or overwritten for 30 days, whatever key is used, and the rules can only be changed in the dashboard: someone who breaks into the server can't wipe the off-site history. Don't make one rule for the whole bucket (an empty prefix): `locks/` and `index/` must stay unlocked, because restic deletes its own lock files after each run and rewrites its index (which it can rebuild from the data).
3. **An access key, on R2's own page** (not the general API tokens page under your profile, which gives keys for Cloudflare's API, not for S3): **R2 → Manage API tokens → Create API token**:
    * an **Account** token (it belongs to the lab's account, not to a person),
    * **Permissions:** Object Read & Write,
    * **Specify bucket(s):** only this server's bucket (for an EU bucket: in the EU jurisdiction),
    * **TTL:** unlimited (an expired key stops the copies).

    The next page shows three secrets, **only once**. restic needs the **Access Key ID** (32 characters) and the **Secret Access Key** (64 characters), not the **Token value** (which is for Cloudflare's own API). Store both in the password manager, next to this server's restic password.

**On the server,** add to `/etc/restic/env` (`sudo nano /etc/restic/env`):

```
OFFSITE_REPOSITORY=s3:https://<account id>.eu.r2.cloudflarestorage.com/<bucket>
AWS_ACCESS_KEY_ID=<Access Key ID>
AWS_SECRET_ACCESS_KEY=<Secret Access Key>
AWS_DEFAULT_REGION=auto
```

* `OFFSITE_REPOSITORY` is the S3 API address from the bucket's settings page, with `s3:` in front and `/` plus the bucket name at the end. An EU bucket is only reachable through the address with `.eu.`.
* The two `AWS_` names are what restic reads for any S3 storage, R2 included; the values go after `=`, without quotes.

Check what you entered, without showing the secrets (the keys should be 32 and 64 characters):

```bash
sudo grep -E "OFFSITE|AWS_DEFAULT" /etc/restic/env
```

```bash
sudo awk -F= '/AWS_ACCESS_KEY_ID|AWS_SECRET_ACCESS_KEY/ {print $1, length($2), "characters"}' /etc/restic/env
```

Then run the setup again: it creates the off-site repository (with the same password as the local one, and the same chunking, so copies only send what is new):

```bash
sudo /opt/backup/setup.sh
```

The next nightly run copies everything that is there; to try it now: `sudo systemctl start backup.service`, then `sudo ./restic.sh --offsite snapshots`.

* **What is kept there:** everything from the last 35 days, and the newest backup of each of the last 6 months (`OFFSITE_KEEP` in `/etc/restic/env`). Never anything younger than 35 days is removed, so the job doesn't try to delete what the 30-day lock still protects.
* **A failed copy** makes the run fail, so healthchecks.io emails about it.
* **Restoring from the off-site copy:** the same as above, with `--offsite`: `sudo ./restic.sh --offsite restore latest --target /tmp/restore --include /opt/<app>`. On a new server: set up `/etc/restic/password` (from the password manager) and `/etc/restic/env` first.

**Troubleshooting:**

| Message | Cause |
| --- | --- |
| `invalid backend` | `OFFSITE_REPOSITORY` lacks `s3:` at the start. |
| `Access Denied` | For an EU bucket, the address without `.eu.`; or the Token value instead of the Access Key ID and Secret Access Key; or a token that is read-only, or not for this bucket. |
| `NoSuchBucket` | The bucket name at the end of the address is wrong. |
| The nightly run fails while removing old data off-site | Now and then it tries to delete a file the 30-day lock still protects. Nothing is lost, and a later night succeeds; if it keeps happening, the removal needs adjusting. |

Tested with a local S3 server (November 2026): setting up the off-site repository, nightly copies (only what is new), a restore from the off-site copy, and the removal of old backups there (everything from the last 35 days kept, plus the newest of each month). Not tested here: R2 itself and its bucket lock rules.
