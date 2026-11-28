# Changelog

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
