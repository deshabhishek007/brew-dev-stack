# Changelog

## 0.3.0 — unreleased

### Rust sites
- `devstack new <name> --type=rust|laravel-rust|wprs`: a Cargo + axum starter,
  Laravel for Rust (beta) or WPRS, each with a database, `DATABASE_URL` in `.env`
  and a certificate entry, like the PHP types.
- `devstack app <site> [on|off|restart]`: runs an app site as a launchd agent on its
  own port (4100 up) behind an nginx vhost for `<site>.TLD`, with HTTPS. `rust`
  sites rebuild on save (watchexec); `laravel dev` watches by itself.
- `list` shows `Rust`, `Laravel Rust` and `WPRS` with `app:<port>`; `logs <site>`
  follows the app's output; `rm` stops the agent and removes its vhost;
  `uninstall.sh` removes app vhosts; `tunnel` refuses app sites; the dashboard shows
  the `app` agent next to queue and schedule workers.

### CI
- zizmor audits the workflows; checkouts no longer persist credentials.
- ShellCheck is pinned (v0.12.0), and the seven `grep -q`/`-m` pipelines its new
  SC2337 flagged no longer race under `pipefail`.

## 0.2.1 — 2026-11-30

Fixes from a second round of lifecycle persona audits.

### Uninstall
- No longer deletes a PHP version's `www.conf` / `php-fpm.conf` when it finds no
  backup: it falls back to Homebrew's `.default` copy, and never deletes a config
  a service needs. `devstack php` now backs those files up before its first edit.
- Recognises originals named `.backup-*` / `.orig-*` and pre-0.2.0 stack files, so
  it no longer "restores" an old copy of the stack's own `nginx.conf` or deletes
  `my.cnf`.
- Restores `phpmyadmin.config.inc.php` instead of deleting it; removes vhost
  backups that a stock `include servers/*` would load; removes only the dnsmasq
  `conf-dir` line it added; removes Adminer only when marked as the stack's (the
  same rule install uses); closes a running tunnel; says that `mail()` is then
  discarded; accepts `--help` and rejects unknown options.

### Install
- Stops before writing any configuration when a formula does not exist or fails to
  install (a bad `PHP_VERSION` used to point every site at a missing socket).
- Rejects a relative `SITES_DIR` or one with spaces or `& | ;` (they broke the
  nginx config), warns for `~/Documents`/`Desktop`/`Downloads` and `.local`.
- Probes ports 80/443/3306 with `nc` (lsof cannot see other users' sockets).
- The dry run compares content like a real run, and lists the CLI relink, the
  php-fpm restarts and the vhost-backup move.
- Final steps print `restart` (a running service ignores `start`), the installed
  MySQL formula, `devstack install postgres` when Postgres was installed, and
  `devstack config`. php-fpm edits now come only from `devstack php sync`.
- Vhost backups live in `etc/nginx/brew-dev-stack-backups/`, not `servers/`.

### Security
- nginx closes HTTPS connections for unknown hostnames; before, port 443 served
  the sites folder itself, outside every docroot.
- The tunnel refuses the stack's own tools, hides PHP errors from visitors,
  refuses Xdebug triggers, `vendor/`, `node_modules/`, lock files, data files and
  PHP under `wp-content/uploads/`, and warns about `WP_DEBUG_DISPLAY` and Vite.
- Adminer is a pinned release checked against its published SHA-256.
- `config --show` masks `DB_ADMIN_PASS`.

### CLI
- `doctor`: a served PHP version that is missing or has no socket, a moved
  checkout, certificate expiry and CA, workers of deleted sites, blocked ports, a
  privacy-protected sites folder; its nginx test no longer logs `[emerg]` lines.
- `rm`: refuses when MySQL is down, keeps a database another site's config uses
  (`foo-bar` / `foo_bar`), stops workers with `--keep-files`, names a config's
  database it will not drop; reserved names (`default`, `devstack`, `mailpit`,
  `phpmyadmin`, `adminer`) are refused by `new`, `rm` and `tunnel`.
- `new`: only WordPress needs `devstack config`; WordPress sites get
  `WP_CACHE_KEY_SALT`; Laravel no longer migrates against sqlite first, and a
  failed migration shows why.
- Workers: one that will not stay up is removed instead of relaunching forever;
  `off` works for a deleted site; a default-PHP change leaves pinned sites' workers
  alone.
- `mysql perf` restarts the installed MySQL formula and uses `DB_ADMIN_*`;
  `config` changes only the admin keys (one-off overrides are no longer saved).
- PHP limits: 512M uploads, 300s execution, 5000 input vars; Xdebug defaults to
  `mode = debug`. Multisite subsites get `xmlrpc.php` and every other root `.php`.
- `creds` reads Symfony `DATABASE_URL` and Craft `CRAFT_DB_*`; `logs <site>` finds
  Bedrock and Laravel logs; `list --json` keeps names as strings.

### MCP server and dashboard
- MCP: stderr of failed commands reaches the agent; `create_site` rejects unknown
  types; site names stay strings; schemas carry limits and annotations; untrusted
  fields are marked; mail bodies are capped; `read_log` has `nginx-main`.
- Dashboard: counts WordPress `debug.log` errors per site, reads any config
  quoting style, finds the Homebrew prefix like the CLI, names the tunnelled site
  from the tunnel state, shows full config paths.

## 0.2.0 — 2026-11-28

Fixes from a review of the codebase and eight persona audits (first install,
migration from Valet/Herd, daily WordPress and Laravel work, security, MCP
clients, maintenance and CI, upgrades and uninstalling).

### PHP versions
- `devstack php sync` applies the stack's settings — mail catcher, error log,
  512M memory, 128M uploads — to every installed PHP version. A version Homebrew
  added later (composer and wp-cli pull in the newest `php`) had none, so mail
  sent from it went to real inboxes and uploads stopped at 2 MB.
- `devstack php <ver>` records `PHP_VERSION` in the config and rewrites site
  workers, so later commands no longer target the old version.
- `install xdebug` and `install redis` build and check with one version's own
  `php`/`pecl` (`--php=X` to choose), not the `php` on PATH.
- `doctor` checks mail routing in every PHP that serves a site and in the CLI,
  warns when the CLI differs from the served version, and flags versions missing
  the stack's settings or failing to load a configured extension.
- `status`, `start`, `stop`, `logs fpm` and the tunnel use the version nginx
  actually serves.

### Install and uninstall
- A re-run keeps the recorded SITES_DIR / TLD / PHP_VERSION unless you name new
  ones, and no longer reverted new values halfway through.
- Files are rewritten and backed up only when their content changes; your own
  `my.cnf`, the phpMyAdmin secret, a running tunnel and your own `adminer`,
  `phpmyadmin` or `devstack` folders are left alone.
- `--dry-run` no longer appends to `dnsmasq.conf`.
- An existing `mysql@X`/MariaDB, or anything on port 3306, is detected.
- A TLD change removes the old dnsmasq rule and certificate.
- Valet, Herd and MAMP are detected and warned about.
- `uninstall.sh` restores `nginx.conf`, `my.cnf` and php-fpm pools from their
  original backups, re-enables Valet pools, removes the dnsmasq rule, caches,
  logs and config, and keeps `/etc/resolver/<tld>` when Valet or Herd uses it.

### Security
- Mailpit runs with `--allowed-hosts`: a web page could read captured mail
  through DNS rebinding.
- php-fpm sockets are mode 0600 (group `staff` could run PHP as you).
- Site credential files and the phpMyAdmin config are mode 600.
- The MySQL admin password goes through `MYSQL_PWD`, not the command line.
- Removed `web/_probe.php`, a debug page that ran a shell command per request.
- The tunnel refuses logs, dumps, backups and archives, and passes the visitor's
  real IP from `CF-Connecting-IP`.
- Config values that could break or inject into the sourced config are refused.
- The dashboard cache moved to a private directory; only http(s) URLs are linked.

### Sites
- Tunnel: a PHP prepend rewrites JSON-escaped URLs and redirect headers, and maps
  the public hostname back to the local one in submitted data, so saving a form
  through a tunnel no longer stores the temporary URL.
- Subdomain and subdirectory multisite work; certificates include `*.site.test`.
- Docroot rule: `public/` with an entry point, else `web/` (Bedrock, Craft),
  else the root.
- `new --db=pgsql` no longer requires MySQL; composer, migrations and wp-cli run
  under the PHP serving the site.
- `rm` drops only a database the site's config uses, stops workers before the
  drop, uses `dropdb --force` when needed, and removes PHP pins and workers.
- `creds` reads double-quoted defines, ignores commented ones, and unquotes
  `.env` values.
- Workers get a real PATH, use `schedule:work`, report a crash loop as a failure,
  and cap their log at 10 MB.
- Certificate generation works with `JAVA_HOME` set.

### MCP server, dashboard, CI
- MCP: warnings never reach the protocol stream; invalid UTF-8 no longer drops a
  reply; starts from GUI apps without Homebrew on PATH; `isError` on failures;
  version negotiation, batches and parse errors per spec; `check_site` checks
  HTTPS and reports redirects and missing sites.
- Dashboard: health checks no longer report working sites as down (bounded
  concurrency, caching, timeouts shown as slow); Intel prefix, configured TLD and
  sites directory are honoured.
- CI: syntax checks fail on any file, PHP files are linted, a macOS job runs
  everything under the stock bash 3.2 and proves `--dry-run` writes nothing, the
  install test runs on push and checks a second install changes nothing, actions
  are pinned and permissions are read-only.

## 0.1.0

Initial release.
