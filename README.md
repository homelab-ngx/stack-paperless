# stack-paperless

[Paperless-ngx](https://docs.paperless-ngx.com), a document management system
that scans, runs OCR on, indexes and archives documents, as a stack for
[homelab-ngx](https://github.com/homelab-ngx/homelab-ngx).

Everything is built from nixpkgs: Paperless-ngx (web server, Celery beat
scheduler, Celery worker and document consumer), PostgreSQL 17, Redis,
[Apache Tika](https://tika.apache.org) and [Gotenberg](https://gotenberg.dev)
(pinned at 8.40.0 in `gotenberg.nix` until Paperless-ngx supports Gotenberg 9).
Tika and Gotenberg handle Office documents (`.docx`, `.xlsx`, `.odt`) and
email files alongside PDFs and images.

## Getting started

1. Add the stack: `homelab stacks add github:homelab-ngx/stack-paperless`, or
   Add stack on the dashboard's Stacks page.
2. Set `MEDIA_DIR` to the folder that will hold documents and thumbnails.
3. Optionally set `CONSUME_DIR` for a scan drop folder, `ADMIN_PASSWORD`,
   `PAPERLESS_OCR_LANGUAGE`, or the three OIDC variables.
4. Approve the grants and start the stack.
5. Open `https://paperless.<your domain>` and sign in as `admin`.

If `ADMIN_PASSWORD` is unset at the first start, the stack creates `admin` with
a random password and writes it to `/var/lib/paperless/first-admin-password` in
the stack. On the host, that file is
`/var/lib/homelab/appdata/stacks/paperless/root/var/lib/paperless/first-admin-password`.
Change the password in Paperless-ngx and delete that file.

The route accepts uploads up to 1 GB.

## Scan drop folder over Samba

Paperless-ngx watches `/pool/paperless/consume` and imports every file dropped
there, deleting the source file once it is archived. To feed scans from a
network scanner or another computer over SMB, share the same host folder with
[stack-samba](https://github.com/homelab-ngx/stack-samba).

1. Set `CONSUME_DIR` on this stack's page to a host folder.
2. In stack-samba, add the same host folder under Path mappings as a writable
   share.
3. Restart `samba` so the new share appears over SMB.
4. Point your scanner or file manager at `smb://<host address>/<share name>`.

From a shell, step 2 is
`homelab stacks folder add samba <host folder> scans --read-write`.

stack-samba writes new files with the shared folder's owner and group, which
match this stack's `paperless` user and group. Because both stacks bind-mount
the same host directory, the consumer picks up dropped files without polling.
If you leave `CONSUME_DIR` unset, Paperless-ngx keeps an empty folder inside
the stack root and web uploads still work.

## OCR languages

All Tesseract language packs are included in the stack's closure. Set
`PAPERLESS_OCR_LANGUAGE` to ISO 639-2 codes separated by `+` (for example
`eng+deu` or `eng+swe`) and restart the stack to apply it to the worker and
consumer. Unset, Paperless-ngx uses `eng`.

## Sign in through your OIDC provider

Any provider that serves `/.well-known/openid-configuration` works.

1. In your provider, add a confidential client with the redirect URL
   `https://paperless.<your domain>/accounts/oidc/sso/login/callback/`.
2. Set `OIDC_ISSUER_URL` to the issuer URL from its discovery document, such as
   `https://auth.example.com`.
3. Set `OIDC_CLIENT_ID` and `OIDC_CLIENT_SECRET` on the stack's page, or with
   `homelab stacks var set`.
4. Restart `paperless-web.service` on the stack's page, or run
   `homelab services restart paperless-web`.

Pass `--secret` and `--value-stdin` when setting `OIDC_CLIENT_SECRET` from the
CLI. All three variables must be set, or the login page shows no OIDC button.

Paperless-ngx asks for the scopes `openid profile email` and fetches claims
from the provider's userinfo endpoint. It takes the user name from
`preferred_username`, the address from `email`, and the display name from
`name`.

Every account your provider lets through gets a Paperless-ngx user on first
sign-in, so limit who may use the client in your provider. New OIDC accounts
are regular users until a superuser grants permissions under Settings, Users &
Groups, or in Django admin at `/admin/`. An existing local account is not
linked automatically by email; sign in with its local password and connect the
provider under My Profile.

A provider served by the same host, or on the internet, needs no grant. One
elsewhere on your network needs an egress grant:
`homelab stacks egress add paperless <address> 443/tcp`.

## Backup and restore

The stack recommends three folders: `/var/backup/postgresql` (a zstd dump made
by `postgresqlBackup-paperless.service`), `MEDIA_DIR` (original documents and
archived PDFs, without regenerated thumbnails), and `/var/lib/paperless`
(holds `nixos-paperless-secret-key.env` and `classification_model.pickle`,
without the Tantivy search index, logs or scheduler state).

To restore:

1. Stop `paperless-web`, `paperless-scheduler`, `paperless-task-queue` and
   `paperless-consumer` on the stack's page.
2. Restore the three folders from your backup.
3. Replace the `paperless` database from the dump in `/var/backup/postgresql`.
4. Start the four Paperless services again and rebuild the search index.

To replace the database from the host, run:

```bash
systemd-run -M paperless --wait --pipe --setenv=PATH=/run/current-system/sw/bin -- /bin/sh -c \
  'runuser -u postgres -- dropdb --if-exists paperless && \
   zstdcat /var/backup/postgresql/paperless.sql.zstd | runuser -u postgres -- psql -v ON_ERROR_STOP=1 -q postgres'
```

If `/var/lib/paperless/index` or `/documents/thumbnails` were excluded from the
backup, rebuild them after starting the services:

```bash
systemd-run -M paperless --wait --pipe --setenv=PATH=/run/current-system/sw/bin -- \
  /run/current-system/sw/bin/paperless-manage document_index reindex --no-progress-bar
systemd-run -M paperless --wait --pipe --setenv=PATH=/run/current-system/sw/bin -- \
  /run/current-system/sw/bin/paperless-manage document_thumbnails --no-progress-bar
```

<!-- manifest:start -->
<!-- Made from homelab-stack.json. Change the manifest, not these lines. -->

Paperless-ngx document management system with OCR, PostgreSQL, Redis, Apache Tika and Gotenberg.

## Services

- [Paperless-ngx](https://docs.paperless-ngx.com) (`paperless-web.service`): Document management system to scan, index and archive your documents.
- [PostgreSQL](https://www.postgresql.org) (`postgresql.service`)
- [Redis](https://redis.io) (`redis-paperless.service`)
- [Apache Tika](https://tika.apache.org) (`tika.service`)
- [Gotenberg](https://gotenberg.dev) (`gotenberg.service`)

## Grants

You approve each of these before the stack starts.

- Route: `paperless.<your domain>` to port 28981 in the stack, with requests up to 1GB.
- Storage: the folder in `MEDIA_DIR`, at `/pool/paperless/media` in the stack, read-write.
- Storage: the folder in `CONSUME_DIR`, at `/pool/paperless/consume` in the stack, read-write.

## Variables

| Name | Kind | Required | Default | Description |
| --- | --- | --- | --- | --- |
| `MEDIA_DIR` | path | yes |  | Paperless-ngx documents folder: originals, archive PDFs and thumbnails. The stack's paperless user and group take its owner and group. |
| `CONSUME_DIR` | path | no |  | Optional scan drop folder. Files added here are imported and deleted. Share the same host folder from stack-samba for network scanners. |
| `ADMIN_PASSWORD` | secret | no |  | Password for the initial admin account. Unset, the stack makes a random one at the first start and writes it to /var/lib/paperless/first-admin-password. |
| `PAPERLESS_OCR_LANGUAGE` | env | no |  | Tesseract OCR language codes joined by '+', such as eng+deu. Unset, Paperless uses eng. |
| `OIDC_ISSUER_URL` | env | no |  | Your OIDC provider's issuer URL, such as https://auth.example.com. Set it with the two below to sign in through the provider. |
| `OIDC_CLIENT_ID` | env | no |  | The client ID the provider gave Paperless-ngx. |
| `OIDC_CLIENT_SECRET` | secret | no |  | The client secret the provider gave Paperless-ngx. |

## Backup

The stack recommends these folders. None is backed up until you add it to a backup.

- Database dump: `/var/backup/postgresql` in the stack.
- Documents: the folder in `MEDIA_DIR`.
  - Without `/documents/thumbnails/**`. Generated thumbnails. Paperless-ngx makes them again.
- Paperless state: `/var/lib/paperless` in the stack.
  - Without `/index/**`. Search index. Paperless-ngx rebuilds it from the database.
  - Without `/log/**`. Log files.
  - Without `/celerybeat-schedule.db*`. Celery scheduler state. Rebuilt on start.

A backup run starts `postgresqlBackup-paperless.service` in the stack and waits for it before it copies.

## Health

An update is kept when all of this holds, and rolled back when it does not.

- `paperless-web.service` is active.
- `paperless-scheduler.service` is active.
- `paperless-task-queue.service` is active.
- `paperless-consumer.service` is active.
- `postgresql.service` is active.
- `redis-paperless.service` is active.
- `tika.service` is active.
- `gotenberg.service` is active.
- Port 28981 answers at `/accounts/login/`.

Manifest version 1.1, built with nixpkgs `nixos-unstable`. Runs on [homelab-ngx](https://github.com/homelab-ngx/homelab-ngx).

<!-- manifest:end -->

## License

MIT, see [LICENSE](LICENSE).
