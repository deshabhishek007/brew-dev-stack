# ☕ brew-dev-stack

[![lint](https://github.com/deshabhishek007/brew-dev-stack/actions/workflows/lint.yml/badge.svg)](https://github.com/deshabhishek007/brew-dev-stack/actions/workflows/lint.yml)
[![fresh install](https://github.com/deshabhishek007/brew-dev-stack/actions/workflows/install-test.yml/badge.svg)](https://github.com/deshabhishek007/brew-dev-stack/actions/workflows/install-test.yml)

**Your entire local PHP environment in plain files you can read.**
One `install.sh` on top of Homebrew. No app owns your ports, no helper of its own,
nothing listens beyond `127.0.0.1`.

| | |
|---|---|
| **Web** | nginx · trusted local HTTPS via mkcert · `*.test` DNS via dnsmasq |
| **PHP** | every Homebrew `php@8.x` — switchable globally **or per site** · Xdebug (trigger-based) |
| **Databases** | MySQL · PostgreSQL + pgvector · Redis · Adminer & phpMyAdmin UIs |
| **Sites** | one-command **WordPress**, **Laravel** or plain PHP — database (MySQL **or Postgres**), config, certificate included |
| **Rust** | Cargo projects, **Laravel for Rust** and **WPRS** run as their own servers behind nginx, with HTTPS, rebuilt on save |
| **Mail** | Mailpit — every `mail()` captured (SMTP plugins: see [Mail](#mail)) |
| **Laravel** | managed `queue:work` and `schedule:work` workers per site |
| **Webhooks** | Cloudflare quick tunnels — public URL, no account, hostname rewritten on the fly |
| **Cockpit** | read-only dashboard at `https://devstack.test` · `devstack` CLI · `--json` for scripts |

![the devstack dashboard](docs/dashboard.png)

## Sixty seconds after installing

```bash
devstack config                   # once: your name and email for WordPress admins
devstack new blog                 # a full WordPress: database, config, admin login
devstack new api --type=laravel   # composer create-project, .env wired, migrated
devstack tunnel blog              # a public URL for Stripe / GitHub webhooks
devstack php 8.2 --site=legacy    # pin one site; every other stays on the default
devstack logs blog                # its debug.log, live
devstack creds blog               # forgot the database password? here it is
```

Every directory under `~/sites` serves at `https://<name>.test` (and `*.<name>.test`, for
subdomain multisite) with a certificate your browser trusts. `devstack new` adds a
site to the certificate itself; for a folder you create by hand, run `devstack reload`:

```
~/sites/blog        →  https://blog.test
~/sites/shop        →  https://shop.test          (Laravel: serves shop/public)
~/sites/anything    →  https://anything.test
```

## Why this exists

It grew out of cleaning up a real machine: years of Valet-then-Herd leftovers — a
root php-fpm daemon from an uninstalled tool, a dnsmasq chain pointing into an empty
directory, TLS still served from a CA of a tool abandoned two migrations ago. Those
tools work, but they keep their state in places of their own, ship their own PHP
builds — and when you leave, the leftovers stay, invisibly, for years. This stack also
runs nginx and dnsmasq as root on ports 80, 443 and 53 (see [Security model](#security-model));
the difference is that every file involved is plain Homebrew configuration, listed
below, and `uninstall.sh` puts back what was there.

Here the same conveniences are plain configuration you own:

| Layer | Package | Config |
|---|---|---|
| DNS for `*.test` | `dnsmasq` | `$(brew --prefix)/etc/dnsmasq.d/test-tld.conf` |
| Web server | `nginx` | `$(brew --prefix)/etc/nginx/servers/local-dev.conf` |
| PHP, per site | `php@8.x` | `$(brew --prefix)/etc/nginx/php-versions.map` |
| TLS | `mkcert` | one certificate, one SAN per site |
| Mail | `mailpit` | `sendmail_path` redirected — nothing escapes |
| Databases | `mysql`, `postgresql` | tuned for a laptop, not a server |

Also there when you want them: `wp-cli`, `composer`, `phpmyadmin`, Adminer, Xdebug,
Redis, `pgvector`, Cloudflare quick tunnels, and managed Laravel queue/schedule
workers.

Everything comes from Homebrew except two things, both by necessity: **Adminer** (no
formula exists — fetched over HTTPS from adminer.org and sanity-checked: it must be a
PHP file of plausible size; Adminer publishes no checksum to verify against) and
**WordPress core** (downloaded from wordpress.org when you create a site, checked
against wordpress.org's published SHA-1, then against its core file checksums).

Nothing is hidden. `brew upgrade` maintains the rest.

## Install

```bash
git clone https://github.com/deshabhishek007/brew-dev-stack.git
cd brew-dev-stack
./install.sh
```

See exactly what it would change first:

```bash
./install.sh --dry-run
```

The installer links `devstack` into Homebrew's bin, so the command works from
anywhere afterwards — no alias, no PATH edits.

Then follow the three printed steps (they need `sudo`, so the script does not run
them for you): trust the CA, add the resolver file, start the services.

Options — `./install.sh --help` lists them all:

```bash
SITES_DIR=~/code TLD=localdev PHP_VERSION=8.4 ./install.sh
WITH_MYSQL=0 WITH_PHPMYADMIN=0 ./install.sh
```

## Creating a WordPress site

One-time, so sites can be created without prompts afterwards:

```bash
devstack config     # your name, email, admin username → ~/.config/brew-dev-stack/config
```

Then, per site:

```bash
devstack new myblog                    # WordPress (default)
devstack new myapp --type=laravel      # Laravel
devstack new thing --type=plain        # empty PHP project
devstack new svc --type=rust           # an axum server (see Rust sites)
```

Every type gets a database and a **dedicated database user** — not root, so one site
cannot drop another's data — plus a certificate entry for its hostname.

| Type | What you get |
|---|---|
| `wordpress` | core downloaded and installed, `wp-config.php` with debug logging and `WP_ENVIRONMENT_TYPE=local`, pretty permalinks, and a generated admin password shown once |
| `laravel` | `composer create-project`, `.env` wired to the database and `APP_URL`, migrations run |
| `plain` | a `public/` docroot with a starter `index.php`, and the credentials in `README.md` |
| `rust`, `laravel-rust`, `wprs` | see [Rust sites](#rust-sites) |

The file holding a site's database password (`wp-config.php`, `.env` or `README.md`) is
written mode `600`: nginx and php-fpm run as you, so no other account needs to read it.

**MySQL root with a password** (DBngin, MAMP, or one you set): put the admin account in
`~/.config/brew-dev-stack/config` and every command uses it. The password reaches
`mysql` through `MYSQL_PWD`, never the command line, where `ps` would show it.

```bash
DB_ADMIN_USER="root"
DB_ADMIN_PASS="…"
```

## Where your settings live

`SITES_DIR`, `TLD` and `PHP_VERSION` are chosen at install time and recorded in
`~/.config/brew-dev-stack/config` (or `$XDG_CONFIG_HOME/brew-dev-stack/config`), so every
command afterwards uses the same values. Environment variables still override them for
a single invocation of any command; only `install.sh` records the values it is given
(`devstack config` changes the admin name, email and username and nothing else).

```bash
SITES_DIR=~/code TLD=localdev ./install.sh   # recorded, not just used once
./install.sh                                 # a later re-run keeps ~/code and .localdev
```

Re-running the installer is safe: a file is rewritten (and backed up) only when its
content would change, your `my.cnf` and the phpMyAdmin secret are kept, and changing the
TLD removes the old one's dnsmasq rule and certificate. `devstack php <ver>` keeps
`PHP_VERSION` in step, so the installer never undoes a switch.

## Managing sites

```bash
devstack list
```

```
SITE              TYPE            DOCROOT  REPO                        URL
shop              Laravel         public/  you/shop                    https://shop.test
api               PHP (composer)  public/  you/api                     https://api.test
blog              WordPress       root     you/blog                    https://blog.test
phpmyadmin        PHP (composer)  root     -                           https://phpmyadmin.test →link
```

Type is detected from what is on disk (`wp-config.php`, `artisan`, `bin/console`,
`composer.json`), and the repo column only reports a repository **rooted at that
directory** — without that check, a symlinked site walks up the tree and reports
whatever repo happens to contain its target.

```bash
devstack rm oldsite                    # files + database + db user
devstack rm oldsite --keep-db          # keep the data
devstack rm oldsite --keep-files       # keep the code
```

`rm` shows exactly what it will delete, warns about uncommitted or unpushed git work,
and requires you to type the site name — `y` is too easy to hit by reflex for something
that drops a database.

## Database administration

```bash
devstack install adminer
```

Installs [Adminer](https://www.adminer.org/) at `https://adminer.test` — a single PHP
file that administers **MySQL, PostgreSQL and SQLite** through one UI. It is served by
the stack you already have, so it costs nothing when you are not looking at it.

That matters for PostgreSQL specifically: pgAdmin is an Electron application that stays
resident, which is a poor trade on a machine with limited RAM.

| | |
|---|---|
| MySQL | system `MySQL`, server `127.0.0.1`, a site's user and password from `devstack creds <site>` |
| PostgreSQL | system `PostgreSQL`, server `127.0.0.1:5432`, your macOS username |

Adminer refuses to log in with an empty password, so MySQL `root` as Homebrew ships it
(no password) cannot sign in there — use a site's own user, or phpMyAdmin, which is
available at `https://phpmyadmin.test` and allows it. Homebrew's PostgreSQL trusts
local connections by default, so no password is needed.

### PostgreSQL and pgvector

```bash
devstack install postgres        # any time after installing
devstack install pgvector        # vector search; then CREATE EXTENSION vector;
```

Or opt in at install time:

```bash
WITH_POSTGRES=1 WITH_PGVECTOR=1 ./install.sh
```

Postgres-backed sites need no password — local connections are trusted:

```bash
devstack new myapp --type=laravel --db=pgsql
```

`PG_VERSION` defaults to **18**. This matters: Homebrew's `pgvector` bottle is built
only against recent PostgreSQL majors, so installing it next to an older postgres
*appears to succeed* and then `CREATE EXTENSION vector` fails with "extension not
available" — a confusing failure, because nothing errored at install time.

## Catching outgoing mail

```bash
devstack install mailpit
```

Every WordPress and Laravel site sends mail. Without a catcher, PHP's `mail()` hands off
to the system MTA — on macOS, postfix — which attempts **real MX delivery**. It usually
fails from a home connection, but it fails *silently*, and "usually" is not "never". A
local test of a password reset or an order confirmation can reach a real person.

Mailpit fixes that at the stack level rather than per site:

| | |
|---|---|
| Inbox | `https://mailpit.test` |
| SMTP | `127.0.0.1:1025` |
| Bound to | **127.0.0.1 only** — captured mail contains password-reset links |

`sendmail_path` is set in **every installed PHP version's** `conf.d`, so everything that
sends through `mail()` is captured — WordPress's default mailer included, and `wp-cli` under
whichever `php` Homebrew linked last. A version Homebrew adds later (installing or
upgrading `composer` or `wp-cli` pulls in the newest `php`) has none of the stack's
settings until you run `devstack php sync`; `devstack doctor` checks every version and
says so. New Laravel sites additionally get `MAIL_*` written into `.env`, so queued
mail and mailable previews work natively.

**What `sendmail_path` cannot catch:** code that talks SMTP itself. A site cloned from
production with WP Mail SMTP, FluentSMTP, Post SMTP or an SES / SendGrid / Mailgun
plugin configured sends through that provider, to real people. Turn the plugin off, or
drop this into the site's `wp-content/mu-plugins/mailpit.php` to force every PHPMailer
send to Mailpit:

```php
<?php // Local only: every wp_mail() goes to Mailpit, whatever the SMTP plugin says.
add_action( 'phpmailer_init', function ( $m ) {
    $m->isSMTP(); $m->Host = '127.0.0.1'; $m->Port = 1025;
    $m->SMTPAuth = false; $m->SMTPSecure = ''; $m->SMTPAutoTLS = false;
}, PHP_INT_MAX );
```

(API-based plugins that do not use PHPMailer at all still need turning off.) Laravel
sites made elsewhere: check `MAIL_MAILER` / `MAIL_HOST` in `.env`.

Binding to 127.0.0.1 is not enough on its own: a web page can use **DNS rebinding** to
point its own hostname at 127.0.0.1 and read Mailpit's API as a same-origin request.
Mailpit therefore runs with `--allowed-hosts` and answers only `127.0.0.1:8025`,
`localhost:8025` and `mailpit.test`.

Homebrew's own `mailpit` service is deliberately not used: it passes no arguments, so
mailpit listens on every interface, and brew rewrites its plist on each `brew services`
call, so the bind flags cannot live there.

## Debugging

```bash
devstack install xdebug              # for the PHP that serves sites
devstack install xdebug --php=8.2    # for a pinned version
devstack logs php          # PHP errors
devstack logs mysite       # a site's WordPress debug.log
devstack logs all          # nginx and PHP together
```

Xdebug is configured with `xdebug.mode = debug` and `start_with_request = trigger`, so
it stays dormant until you ask for it — always-on step debugging slows every request
noticeably. Trigger with `?XDEBUG_TRIGGER=1`, or a browser helper extension. It
connects to your IDE on port 9003. For readable stack traces and `var_dump` output, add
`develop` (`xdebug.mode = debug,develop` in `zz-xdebug.ini`) — that mode runs on every
request and every wp-cli call.

**Xdebug is not in Homebrew.** It is a `pecl` build tied to one PHP version, so it lives
outside `brew upgrade` and must be built for each version you use — `devstack php <ver>`
says so when it finishes. It is built and checked with that version's own `php` and
`pecl`, never the `php` on your PATH, which is often a different, newer formula.
`devstack doctor` flags a version configured for an extension it cannot load.

New sites also get `WP_DEBUG` / `WP_DEBUG_LOG` (WordPress) and `.env` debug defaults
(Laravel), and PHP errors are written to `$(brew --prefix)/var/log/php-error.log`.
Every PHP version gets development limits: 512M memory, 512M uploads, 300s execution
(nginx waits as long), and 5000 input variables for big WordPress menus.

## Redis

```bash
devstack install redis [--php=8.2]
```

Installs Redis, binds it to 127.0.0.1, and builds the **phpredis** extension — Laravel
can fall back to the pure-PHP `predis` package, but WordPress object-cache plugins need
the extension.

Sites sharing one Redis read each other's cache unless they are kept apart — two
WordPress sites with the default `wp_` prefix share `alloptions`, and one can redirect to
the other's `siteurl`. `devstack new` sets `WP_CACHE_KEY_SALT` to the site's name; for
other sites add `define( 'WP_CACHE_KEY_SALT', 'mysite:' );` (or the plugin's own
`WP_REDIS_PREFIX` / `WP_REDIS_DATABASE`). Laravel prefixes keys with `APP_NAME`, so keep
those distinct.

## Laravel workers

```bash
devstack queue myapp on        # queue:work as a managed agent
devstack schedule myapp on     # schedule:work, the scheduler as a long-running worker
devstack queue myapp           # status
```

Both run under launchd, survive logout, and log to the site's own
`storage/logs/devstack-{queue,schedule}.log`. launchd never rotates it; the log is
started over when it is past 10 MB at the time a worker is (re)started — a worker that
runs for weeks is not trimmed meanwhile. The queue worker uses `--max-time=3600` so it recycles hourly — a
long-lived worker otherwise keeps running stale code after you edit a job.

- **Same PHP as the web.** Workers run the version nginx serves the site with, pinned or
  default, and are rewritten automatically when you `devstack php` either.
- **A real PATH.** launchd starts agents with `/usr/bin:/bin:/usr/sbin:/sbin`; workers get
  Homebrew's bin as well, so jobs that call Homebrew's `node`, `composer` or `pg_dump`
  work. A `node` from nvm, fnm or volta is not on that PATH — call it by full path.
- **"Started" means running.** A worker that exits at once (a bad `.env`, a missing
  extension) is reported with its last log lines and removed, so launchd does not
  relaunch it every 10 seconds.
- `devstack rm` stops a site's workers before dropping its database (with
  `--keep-files` too). `devstack queue <site> off` works for a site folder you already
  deleted, and `devstack doctor` lists workers whose site is gone.

### Vite and Reverb over HTTPS

A page on `https://myapp.test` cannot load scripts from `http://localhost:5173`, and
`laravel-vite-plugin` only discovers Valet's and Herd's certificates. Point Vite at
the stack's certificate in `vite.config.js`:

```js
import fs from 'node:fs';
// $(brew --prefix)/etc/nginx/certs/local-<TLD> — /usr/local on Intel Macs,
// and local-test only while your TLD is .test.
const cert = '/opt/homebrew/etc/nginx/certs/local-test';
export default defineConfig({
  server: {
    host: 'myapp.test',
    https: { key: fs.readFileSync(`${cert}-key.pem`), cert: fs.readFileSync(`${cert}.pem`) },
    hmr: { host: 'myapp.test' },
    // Vite 6.0.9+ allows only localhost origins by default; laravel-vite-plugin
    // sets this for you, plain Vite (Symfony, Craft) needs it.
    cors: { origin: 'https://myapp.test' },
  },
  // plugins: [laravel({ … })],
});
```

Reverb takes the same pair: set `REVERB_SCHEME=https`, `REVERB_HOST=myapp.test`, and
the `tls` options in `config/reverb.php` to those two files. Also set
`REVERB_SERVER_HOST=127.0.0.1`: Reverb's default, `0.0.0.0`, serves it to your whole
network. PHP broadcasting to Reverb over https trusts the certificate only if the mkcert
CA is in Homebrew's OpenSSL bundle — if broadcasts fail with cURL error 60, run
`mkcert -install` again, then `brew postinstall ca-certificates`.

## Rust sites

A Rust site is its own HTTP server, not files for php-fpm. devstack gives it a port
(from 4100 up), runs it as a launchd agent, and writes a vhost for `<site>.test` that
proxies to that port — so it gets the same name, certificate and HTTPS as a PHP site.

```bash
devstack new svc --type=rust                  # Cargo + axum, rebuilt on every save
devstack new shop --type=laravel-rust         # Laravel for Rust (beta), on Postgres
devstack new blog --type=wprs                 # WPRS, WordPress rewritten in Rust
devstack app svc                              # running? answering on its port?
devstack logs svc                             # build and server output
devstack app svc restart | off | on
```

| Type | Runs | Needs |
|---|---|---|
| `rust` | `watchexec -r -- cargo run`: a save in `src/` or `Cargo.toml` rebuilds and restarts it | Rust (`brew install rustup`); watchexec is installed on first use |
| `laravel-rust` | `laravel dev`: the app, a queue worker and Vite, rebuilt on save | the Laravel CLI (`curl -fsSL https://laravel.com/install.sh \| sh`), Rust 1.99+, Node |
| `wprs` | `wprs serve --config wprs.toml` | a `wprs` binary you built (see below) |

Every type gets a database and its own user, as PHP sites do, with `DATABASE_URL` in
`.env` (mode `600`). The `rust` starter does not connect to it; load `.env` with the
`dotenvy` crate when your app needs it. Laravel for Rust defaults to Postgres; pass
`--db=mysql` and devstack switches its Cargo feature to `database-mysql`.

The agent gets `PORT` and `HOST=127.0.0.1` (the starter reads `PORT`),
`SERVER_PORT`/`SERVER_HOST` (Laravel for Rust's names), and `APP_ENV=local` —
Laravel for Rust runs as production when it is unset and then answers only
`APP_URL`'s host. A folder you made yourself (a `Cargo.toml`, or a `wprs.toml`) is
served with `devstack app <site> on`. While the app is down or still compiling, the
page says so instead of a bare 502.

- **Laravel for Rust behind HTTPS:** it builds `http://` URLs until it trusts the
  proxy. Add `middleware.trust_proxies(["127.0.0.1"])` in `src/app.rs`. Its Vite dev
  server is on `localhost:5173`; see [Vite and Reverb over HTTPS](#vite-and-reverb-over-https)
  for the certificate settings (in `vite.config.ts`).
- **Not tunnelled yet:** `devstack tunnel` serves PHP and static sites from their
  docroot, and refuses app sites.

## Public tunnels for webhooks

```bash
devstack tunnel myapp
```

The first run installs `cloudflared` (Cloudflare's tunnel client) from Homebrew. It opens a Cloudflare quick tunnel — a random `trycloudflare.com` URL, no account needed,
gone when you press ctrl-c. This is how you test Stripe, Twilio or GitHub callbacks
against a local site.

It prints the address and nothing else — cloudflared's own output is ~30 lines of
connectivity pre-checks that bury it. Anything at warning level or above still shows.

**This makes the site reachable by anyone with the URL.** Local sites often run with no
credentials — do not tunnel one holding anything you would not publish.

### Why tunnelled sites are not broken

WordPress stores absolute URLs in the database — `siteurl`, `home`, and inside post
content. Laravel has `APP_URL`. Reached on a tunnel address, a site would emit asset URLs
for its `.test` name, which the visitor cannot resolve: the page loads completely
unstyled.

The tunnel rewrites the local hostname out of every response, so **nothing in your site
or database changes**, and it catches URLs baked into post content, which
`WP_HOME`/`WP_SITEURL` cannot reach. It works in two layers:

- **Static files** (CSS, JS) never reach PHP, so nginx's `sub_filter` rewrites them.
  Three rules are generated, scheme'd forms first — `//site.test` is a substring of
  `http://site.test`, and WordPress emits the protocol-relative form for its
  `dns-prefetch` hint.
- **PHP responses** go through `config/tunnel-prepend.php`, loaded only for tunnel
  requests. On the way out it also rewrites JSON-escaped URLs (`https:\/\/site.test`,
  from `wp_localize_script` and the REST API root), URL-encoded ones, and the
  `Location`, `Link` and `Refresh` headers — so logging in through the tunnel does not
  redirect to `.test`. On the way **in** it maps the public hostname back to the local
  one in everything the browser submits — `$_GET`, `$_POST` and WordPress's REST body —
  so saving *Settings → General* or a post during a demo never stores the temporary
  `trycloudflare.com` address. (Frameworks that read `php://input` themselves, such as
  Laravel's JSON requests, still receive the public hostname in a JSON body.)

What else the tunnel does:

- **Refuses what should never be public:** `debug.log` (which `devstack new` turns on),
  `.sql`/`.log`/`.bak`/`.db`/`.csv` files, archives, editor leftovers, backup-plugin
  folders, `vendor/` and `node_modules/`, `composer.json`/`package.json` and their
  locks, and PHP files under `wp-content/uploads/` return 404. Everything else in the
  docroot is served.
- **Hides PHP errors from visitors:** `display_errors` is off for tunnel requests (the
  local vhost keeps it on). An app that turns it back on wins, so the tunnel warns about
  `WP_DEBUG` with `WP_DEBUG_DISPLAY` not false, and about Laravel's `APP_DEBUG=true`.
  Requests carrying an Xdebug trigger (query or cookie) are refused.
- **Never the stack's own tools:** `devstack`, `phpmyadmin`, `adminer` and `mailpit` run
  with no passwords and cannot be tunnelled.
- **Passes the visitor's address:** every request arrives from cloudflared on
  127.0.0.1, so the real one is taken from Cloudflare's `CF-Connecting-IP`. Login rate
  limiters see visitors, not one trusted localhost.
- **Warns about Vite's dev server** (`public/hot`): remote visitors cannot reach it, so
  run `npm run build` first.
- **One tunnel at a time**, since the target and metrics port are shared.

`Accept-Encoding` is cleared for PHP requests, because `sub_filter` cannot rewrite a compressed body: if
PHP gzips its own output the substitution quietly does nothing. The vhost also sets
`HTTPS on`, since Cloudflare terminates TLS and forwards plain HTTP — without it the app
emits `http://` assets onto an `https` page and browsers block them.

## Dashboard

Once installed, open **`https://devstack.test`**.

Five tabs, each a single screen:

| | |
|---|---|
| **Overview** | anything down, a live tunnel with its public URL, the tools, and every service with its port and running state |
| **Sites** | all of them, searchable — each with its HTTP status code as a visible badge, a per-site count of recent PHP errors, its PHP version when pinned, and any running workers |
| **Logs** | the last 120 lines of the PHP, nginx error, nginx access or php-fpm log, newest first, with a filter box — reading logs is read-only by nature, so it belongs here |
| **CLI commands** | why the page is read-only, the current default values (sites dir, TLD, PHP version), and the full reference parsed from `devstack help` so it cannot drift from the CLI |
| **Reference** | each layer, its package and config path, and the reasoning behind the non-obvious decisions |

Your own projects only — `devstack`, `adminer` and `phpmyadmin` are this stack's tooling
and belong under Tools, not in a list of your work. Directories with nothing servable in
them are left out too. Health checks appear **only when something is wrong**.

Sites are checked over HTTPS (with the real hostname, verified against the mkcert CA),
**three at a time** so the checks do not crowd out php-fpm's workers, for at most 4
seconds per page load. Each result is cached for 2 minutes and the oldest are rechecked
first, so a large site list fills in over a couple of loads instead of blocking one. A site with no answer in 6 seconds is shown as slow and one not checked yet as
unknown — never as down. **401 and 403 are treated as protected rather than broken**,
404 at a root is often deliberate for an API, and a redirect to a host outside `.test`
(common after importing a production database) is flagged. Only a server error or a
TLS failure raises an alarm.

The dashboard keeps its cache in `~/Library/Caches/brew-dev-stack` (mode 700), not in
the shared temporary directory where another account could plant or read it, and links
only `http`/`https` URLs.

PHP errors from the last day are attributed to the site whose path appears in them and
shown as a count on that site's row — an error belongs next to the thing that produced
it, not in a global feed.

A live tunnel is called out with its address, read from cloudflared's own
`/quicktunnel` endpoint, so it works for a tunnel that was already running.

It is **read-only by design**.

## MCP: let your coding agent use the stack

From the repository checkout:

```bash
claude mcp add -s user devstack "$(pwd)/bin/devstack-mcp"
```

`bin/devstack-mcp` is an MCP server — a single dependency-free PHP script speaking
JSON-RPC over stdio, a thin layer over the same `--json` output everything else uses.
It starts even when a GUI app (Cursor, Claude Desktop) launches it with no Homebrew on
PATH, keeps PHP warnings out of the protocol stream, and marks failures `isError`.
An agent debugging your app can check the stack, read the logs, verify the site
serves, and **read the email the app just sent**:

| Tool | |
|---|---|
| `stack_status` | every doctor check, pass/warn/fail |
| `list_sites` / `check_site` | what exists · does it actually serve: HTTPS status, redirect target, whether the site exists at all |
| `read_log` | tail of the PHP, nginx, access or php-fpm log |
| `list_mail` / `read_mail` | captured messages — verify the password-reset your code just triggered |
| `site_credentials` | the database credentials, so the agent can wire an app |
| `create_site` | new WordPress/Laravel/plain site (your MCP client confirms the call) |

**Deliberately absent: `delete_site`, `rm`, `tunnel`.** MCP clients confirm tool calls,
but an agent acting on an injected instruction from a README or webpage must not be
able to drop a database or expose a site to the internet. Destructive and
outward-facing operations stay in the human's terminal.

Logs and captured mail contain text written by other people — a web visitor can put
anything into the access log, an email sender anything into a message. The
`read_log`, `list_mail` and `read_mail` tool descriptions tell the agent that this text
is untrusted and is not to be followed as instructions; your client's confirmation of
`create_site` is the backstop.

## Machine-readable output

```bash
devstack list --json
devstack doctor --json
```

```json
[
  { "name": "shop", "type": "Laravel", "docroot": "public",
    "repo": "you/shop", "url": "https://shop.test",
    "path": "/Users/you/sites/shop", "symlink": false }
]
```

`doctor --json` returns `{status, message}` per check, where status is `pass`, `warn`
or `fail` — so a script can act on the result rather than parse a table.

Encoding goes through PHP's `json_encode` rather than string-building in shell, because
hand-rolled JSON gets escaping wrong the first time a site name contains a quote.

## Daily use

```bash
devstack help       # grouped command reference
devstack status     # what is running, what is listening
devstack doctor     # diagnose why something is not working
devstack reload     # regenerate the certificate + reload nginx
devstack logs       # tail the error log
```

`status` is an inventory — services, listeners, sockets, site count. `doctor` is a
diagnosis — it checks the things that actually break (resolver file, dnsmasq answering,
CA trust, certificate shape, php-fpm log ownership, mail routing in **every** PHP that
serves a site and in the CLI, a CLI `php` that differs from the served one, PHP versions
missing the stack's settings, extensions that fail to load, MySQL access, and Valet,
Herd or MAMP still running) and tells you what to do about each.

### PHP versions, globally or per site

```bash
devstack php                      # what is in use, and any overrides
devstack php 8.4                  # change the default for every site
devstack php 8.2 --site=legacy    # pin one site
devstack php --site=legacy        # back to the default
devstack php sync                 # the stack's settings into every installed PHP
```

Each installed version runs its own php-fpm pool on its own socket, and nginx picks
between them with a `map` keyed on the hostname. Changing a site's PHP version is a
config reload, not a new vhost — several versions serve side by side.

Changing the **default** also relinks the CLI to match. A CLI/FPM mismatch is easy to
miss and resolves dependencies against one version while running them under another.

Xdebug is built per version, so after switching run `devstack install xdebug --php=<ver>`.
Changing the default also records it as `PHP_VERSION`, and rewrites the site workers.

### MySQL performance_schema

```bash
devstack mysql perf         # show configured + running state and current memory
devstack mysql perf off     # ~200 MB back
devstack mysql perf on      # when you need query analysis
```

Toggling restarts MySQL and waits for the socket to actually accept connections —
`brew services restart` returns before MySQL is ready, so a fixed sleep is unreliable.

With it off, `performance_schema.*` and `information_schema.global_variables` are
unavailable; use `SHOW VARIABLES` and `SHOW STATUS` instead.

After creating a new project directory, run `devstack reload` so the certificate
covers the new hostname.

## Design decisions

These are the non-obvious ones, each learned the hard way.

### No `*.test` wildcard certificate

A wildcard sitting directly under a TLD is rejected by **both OpenSSL and Apple's TLS
stack** — the same rule that prevents `*.com`. The trap is that `openssl s_client`
displays such a certificate happily, so it passes a naive check and then fails in
every browser and every `curl`. `bin/site-cert-regen` enumerates explicit SANs instead:
`site.test` and `*.site.test` for each project — a wildcard one level *below* a site is
accepted everywhere, and is what subdomain multisite needs. Re-run it (or
`devstack reload`) when you add a project.

### Multisite

Both forms work with no configuration. **Subdomain** installs (`blog.site.test`): the
vhost serves `*.site.test` from `site`, and the certificate covers it. **Subdirectory**
installs (`site.test/blog/`): for WordPress sites, requests for `/<sub>/wp-admin/…`,
`/<sub>/wp-includes/…` and `/<sub>/*.php` (`wp-login.php`, `xmlrpc.php`…) that match no
real file are served from the main install, as WordPress's own nginx rules do.

### Bound to 127.0.0.1, not `*`

Local sites routinely run with no credentials — phpMyAdmin with a passwordless root,
half-configured WordPress admins. Listening on all interfaces exposes every one of
them to anyone on the same network who sends the right `Host` header. On a café or
coworking network that is a real exposure, so the default here is loopback only.

### php-fpm on a unix socket, with a per-version log

Two things bite when several PHP versions are installed. Port 9000 collides, and the
default shared `php-fpm.log` gets created root-owned by whichever version starts
first — after which launchd fails the other version with **status 78** before php-fpm
even runs, and the php-fpm error log stays empty because the failure happens earlier.
A socket and a per-version log avoid both.

### Docroot detected, not configured

The docroot is `public/` when it holds an `index.php` or `index.html` (Laravel, Symfony,
a built front end), else `web/` when it holds an `index.php` (Bedrock, Craft), else the
project root (WordPress, plain PHP). A WordPress site with a `public/` folder of assets
is not mistaken for a Laravel app. `devstack list` and the tunnel use the same rule.

### Security model, honestly

What holds:

- Every service listens on 127.0.0.1 only, and nginx answers only `*.test` hostnames —
  on port 80 and 443 alike, a request with a foreign `Host` (DNS rebinding, a local tool
  setting its own) gets the connection closed, never the sites folder. Mailpit, which listens on
  its own port, checks `Host` itself (see *Catching outgoing mail*).
- The dashboard is read-only, so there is nothing for a cross-site request to trigger.
- php-fpm sockets are mode `0600`: nginx's workers run as you, and no other account can
  connect. (Group access would have let every account in `staff` — every standard Mac
  user — run PHP as you.)
- Generated secrets — the config file, the phpMyAdmin secret, each site's credentials
  file — are mode `600`.

What does not, and why:

- **nginx and dnsmasq run as root** (they bind ports 80, 443 and 53) **from Homebrew
  files your account owns**: the binary and `$(brew --prefix)/etc/nginx`. Anything that
  runs as you can therefore change what root runs at the next `sudo nginx -s reload` or
  boot. Valet, Herd and every Homebrew service started with `sudo` share this. Treat
  code you run as you — a cloned repo's composer or npm scripts — accordingly.
- **Other accounts on the same Mac** can reach your local databases: Homebrew's
  PostgreSQL trusts every local user, and MySQL's root has no password out of the box.
  On a shared Mac, set a MySQL root password (and `DB_ADMIN_PASS`), and change
  `trust` to `scram-sha-256` in `pg_hba.conf`.
- **Any page you visit can make your browser request a `*.test` URL** — it cannot read
  the response, but the request runs that site's PHP. Do not keep a repository you do
  not trust in `~/sites`.

### MySQL tuned for a laptop

Stock MySQL sizes itself for a dedicated server: roughly **550 MB resident while
completely idle**, of which `performance_schema` alone pre-allocates about 200 MB.
The bundled `my.cnf` brings that to **~250 MB**. Re-enable `performance_schema` when
you actually need query analysis — the file documents how.

## Troubleshooting

Start with `devstack doctor`: DNS, the certificate (presence, expiry, CA), nginx syntax,
ports, every PHP version in use (installed, socket, stack settings, extensions, mail
routing), MySQL, leftover Valet/Herd/MAMP, workers of deleted sites, a moved checkout,
and a sites folder macOS privacy protection guards. [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)
covers those and what doctor cannot check, including migrating away from Valet or Herd.

## Uninstalling

```bash
./uninstall.sh
```

It removes everything the stack created — services, agents and workers, vhosts and
certificates, the stack's PHP settings in every version, the dnsmasq rule, the
dashboard and tool links, caches, logs and the config file — and **restores** the files
it replaced (`nginx.conf`, `my.cnf`, each php-fpm pool) from the backups taken before
the first install, re-enabling any Valet pools it had disabled. The original is the newest
backup that is not itself a stack file (`.bak-*`, or older installs' `.backup-*` /
`.orig-*`); with none, Homebrew's `.default` copy; with neither, the file is left as is
and listed — a config a service needs is never just deleted.

It removes only what is the stack's: an `adminer` folder without the stack's marker, a
`phpmyadmin` folder of your own, a dnsmasq `conf-dir` line it did not add, and
`/etc/resolver/test` while Valet or Herd still uses it all stay. A running tunnel is
closed. Your projects, databases and Homebrew packages are not touched; it lists what it
deliberately left, and anything it could not put back.

**Mail afterwards is discarded, not delivered:** each PHP's `zz-mailpit.ini` is
rewritten to `sendmail_path = /usr/bin/true`, so a test site cannot email a real person
once Mailpit is gone. Delete those files to send through the system MTA again — or
before moving to Valet or Herd, which use the same Homebrew PHP.

## Requirements

macOS (Apple Silicon or Intel) with Homebrew. Works alongside Docker, `nvm`, and
per-project tooling; conflicts with anything else that wants ports 80/443 — including
Herd, Valet, and a system Apache.

## License

MIT
