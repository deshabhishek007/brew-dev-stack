#!/usr/bin/env bash
#
# brew-dev-stack — a self-owned local PHP dev environment on Homebrew.
# nginx + dnsmasq + php-fpm + mkcert (+ optional MySQL / PostgreSQL / phpMyAdmin)
#
# Usage:
#   ./install.sh                        # defaults: ~/sites, .test, php@8.3
#   SITES_DIR=~/code TLD=localdev PHP_VERSION=8.4 ./install.sh
#
set -euo pipefail

# Settings resolve as: environment variable > the config an earlier install
# recorded > default. A plain re-run therefore keeps the layout you chose, and
# naming a value changes it. The config is read in a subshell so nothing else
# in it (ADMIN_*, DB_ADMIN_*) leaks into this script's variables.
CFG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/brew-dev-stack"
CFG="$CFG_DIR/config"
cfg_get() {  # cfg_get KEY → its value in the existing config, or nothing
  [[ -f "$CFG" ]] || return 0
  # shellcheck source=/dev/null
  ( . "$CFG" >/dev/null 2>&1; eval "printf '%s' \"\${$1:-}\"" )
}
OLD_SITES_DIR="$(cfg_get SITES_DIR)"; OLD_TLD="$(cfg_get TLD)"; OLD_PHP_VERSION="$(cfg_get PHP_VERSION)"
SITES_DIR="${SITES_DIR:-${OLD_SITES_DIR:-$HOME/sites}}"
TLD="${TLD:-${OLD_TLD:-test}}"
PHP_VERSION="${PHP_VERSION:-${OLD_PHP_VERSION:-8.3}}"
WITH_MYSQL="${WITH_MYSQL:-1}"
WITH_PHPMYADMIN="${WITH_PHPMYADMIN:-1}"
WITH_POSTGRES="${WITH_POSTGRES:-0}"
PG_VERSION="${PG_VERSION:-18}"
WITH_PGVECTOR="${WITH_PGVECTOR:-0}"
WITH_ADMINER="${WITH_ADMINER:-1}"
WITH_MAILPIT="${WITH_MAILPIT:-1}"
DRY_RUN="${DRY_RUN:-0}"

usage() {
  cat <<'EOF'
brew-dev-stack — a self-owned local PHP dev environment on Homebrew.
nginx + dnsmasq + php-fpm + mkcert, optionally MySQL and phpMyAdmin.

Serves every directory under your sites folder at https://<name>.test

Usage:
  ./install.sh [options]

Options:
  -n, --dry-run     Show what would change without modifying anything
  -h, --help        This message

Environment:
  SITES_DIR         Project directory        (default: ~/sites)
  TLD               Local TLD, no dot        (default: test)
  PHP_VERSION       Homebrew PHP version     (default: 8.3)

  A re-run keeps the SITES_DIR / TLD / PHP_VERSION recorded by the last
  install unless you name a new value.
  WITH_MYSQL        Install and tune MySQL   (default: 1)
  WITH_PHPMYADMIN   Install phpMyAdmin       (default: 1)
  WITH_POSTGRES     Install PostgreSQL       (default: 0)
  PG_VERSION        PostgreSQL major         (default: 18)
  WITH_PGVECTOR     Install pgvector         (default: 0; needs WITH_POSTGRES=1)
  WITH_ADMINER      Install Adminer          (default: 1)
  WITH_MAILPIT      Install Mailpit          (default: 1)

Examples:
  ./install.sh --dry-run
  SITES_DIR=~/code TLD=localdev PHP_VERSION=8.4 ./install.sh
  WITH_MYSQL=0 WITH_PHPMYADMIN=0 ./install.sh

The three steps that need sudo (trusting the CA, the /etc/resolver entry, and
starting nginx/dnsmasq) are printed at the end for you to run yourself.
EOF
}

for arg in "$@"; do
  case "$arg" in
    -n|--dry-run) DRY_RUN=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PHPSHORT="${PHP_VERSION//./}"
GROUP="$(id -gn)"

bold()  { printf '\033[1m%s\033[0m\n' "$*"; }
dry()   { printf '  \033[36m→\033[0m would %s\n' "$*"; }
is_dry() { [[ "$DRY_RUN" == "1" ]]; }
info()  { printf '  %s\n' "$*"; }
ok()    { printf '  \033[32m✓\033[0m %s\n' "$*"; }
warn()  { printf '  \033[33m!\033[0m %s\n' "$*"; }
die()   { printf '\033[31mError:\033[0m %s\n' "$*" >&2; exit 1; }

# --- preflight -------------------------------------------------------------
is_dry && bold "DRY RUN — nothing will be modified"
bold "Preflight"
[[ "$(uname -s)" == "Darwin" ]] || die "macOS only."
command -v brew >/dev/null || die "Homebrew not found. See https://brew.sh"
BREW="$(brew --prefix)"
ok "Homebrew at $BREW"

[[ "$TLD" =~ ^[a-z][a-z0-9-]*$ ]] || die "TLD must be a single lowercase label (got '$TLD')."
[[ "$PHP_VERSION" =~ ^[0-9]+\.[0-9]+$ ]] || die "PHP_VERSION must look like 8.3 (got '$PHP_VERSION')."
# Every script sources the config, so recorded values must be safe inside "".
[[ "$SITES_DIR" != *[\"\$\`\\]* ]] || die "SITES_DIR may not contain a quote, \$, backtick or backslash."
[[ -n "$OLD_TLD" && "$OLD_TLD" != "$TLD" ]] && info "TLD changes from .$OLD_TLD to .$TLD"
[[ -n "$OLD_SITES_DIR" && "$OLD_SITES_DIR" != "$SITES_DIR" ]] && info "sites directory changes from $OLD_SITES_DIR to $SITES_DIR"

# Tools this stack replaces. They hold the same ports and resolver; the
# symptoms look like this stack being broken.
[[ -d "$HOME/.config/valet" ]] && warn "Laravel Valet is configured (~/.config/valet). Run 'valet uninstall --force' first, or its nginx/dnsmasq/php pools will fight this stack."
pgrep -qf '/Applications/Herd.app' && warn "Herd is running and binds ports 80, 443 and 53 — quit it before starting this stack."
pgrep -qf '/Applications/MAMP' && warn "MAMP is running — it may hold ports 80, 443 and 3306."
# Reserved-for-testing TLDs never resolve publicly, so they are safe to hijack.
case "$TLD" in
  test|localhost|example|invalid|localdev) ;;
  *) warn "'$TLD' is not an IANA reserved TLD. If it becomes a real domain, you will shadow it." ;;
esac

if is_dry; then
  [[ -d "$SITES_DIR" ]] || dry "create $SITES_DIR"
  ok "Sites directory: $SITES_DIR"
else
  mkdir -p "$SITES_DIR"
  ok "Sites directory: $SITES_DIR"
fi
info "PHP: $PHP_VERSION   TLD: .$TLD"

# --- packages --------------------------------------------------------------
bold "Installing packages"
# composer: the vhost supports Laravel/Symfony docroots, so PHP dependency
# management belongs in the base install, not as an afterthought.
FORMULAE=(nginx dnsmasq mkcert nss wp-cli composer "php@${PHP_VERSION}")
# Any MySQL-compatible server already installed counts: installing `mysql`
# next to mysql@8.4 gives two servers on one data directory, and next to
# mariadb brew refuses and the installer would abort.
EXISTING_MYSQL="$(brew list --formula 2>/dev/null | grep -E '^(mysql|mariadb|percona-server)(@[0-9.]+)?$' | head -1 || true)"
if [[ "$WITH_MYSQL" == "1" ]]; then
  if [[ -n "$EXISTING_MYSQL" ]]; then
    ok "$EXISTING_MYSQL (already installed — using it)"
  elif lsof -nP -iTCP:3306 -sTCP:LISTEN >/dev/null 2>&1; then
    warn "something already listens on 3306 (DBngin, MAMP, Docker?) — not installing MySQL; set DB_ADMIN_USER/DB_ADMIN_PASS in $CFG if it has a root password"
    WITH_MYSQL=0
  else
    FORMULAE+=(mysql)
  fi
fi
[[ "$WITH_PHPMYADMIN" == "1" ]] && FORMULAE+=(phpmyadmin)
# pgvector's Homebrew bottle is built only against recent PostgreSQL majors.
# Installing it alongside an older postgres appears to succeed, then
# CREATE EXTENSION vector fails — so default to a version it supports.
[[ "$WITH_POSTGRES" == "1" ]] && FORMULAE+=("postgresql@${PG_VERSION}")
[[ "$WITH_PGVECTOR" == "1" ]] && FORMULAE+=(pgvector)
for f in "${FORMULAE[@]}"; do
  if brew list --versions "$f" >/dev/null 2>&1; then
    ok "$f (already installed)"
  else
    if is_dry; then dry "brew install $f"; else
      info "installing ${f}…"
      brew install "$f" >/dev/null && ok "$f"
    fi
  fi
done

# --- render templates ------------------------------------------------------
# install_file <new-content-file> <destination>: replace only when the content
# differs, and back up only what is replaced — so a re-run that changes
# nothing writes nothing, and .bak files do not pile up.
install_file() {
  if [[ -f "$2" ]] && cmp -s "$1" "$2"; then rm -f "$1"; return 0; fi
  [[ -f "$2" ]] && cp "$2" "$2.bak-$(date +%Y%m%d%H%M%S)" && info "backed up $(basename "$2")"
  mv "$1" "$2"
}
render() {  # render <template> <destination>
  if is_dry; then dry "write $2"; return 0; fi
  local tmp; tmp="$(mktemp)"
  sed -e "s|{{BREW}}|$BREW|g" \
      -e "s|{{SITES}}|$SITES_DIR|g" \
      -e "s|{{TLD}}|$TLD|g" \
      -e "s|{{USER}}|$USER|g" \
      -e "s|{{GROUP}}|$GROUP|g" \
      -e "s|{{PHPSHORT}}|$PHPSHORT|g" \
      -e "s|{{REPO}}|$SCRIPT_DIR|g" \
      "$1" > "$tmp"
  chmod 644 "$tmp"
  install_file "$tmp" "$2"
}
sed_file() {  # sed_file <file> <sed args…> — in place, backed up only if it changes
  local f="$1" tmp; shift
  tmp="$(mktemp)"
  /usr/bin/sed "$@" "$f" > "$tmp"
  chmod "$(stat -f %Lp "$f")" "$tmp"
  install_file "$tmp" "$f"
}

bold "Writing configuration"
is_dry || mkdir -p "$BREW"/etc/nginx/{servers,certs} "$BREW"/var/log/nginx "$BREW"/var/run "$BREW"/etc/dnsmasq.d

render "$SCRIPT_DIR/config/nginx.conf.template"    "$BREW/etc/nginx/nginx.conf"
render "$SCRIPT_DIR/config/local-dev.conf.template" "$BREW/etc/nginx/servers/local-dev.conf"
render "$SCRIPT_DIR/config/tunnel.conf.template"     "$BREW/etc/nginx/servers/zz-tunnel.conf"
if ! is_dry; then
  # The vhosts include three generated files; nginx refuses to start if any is
  # missing. devstack php and devstack tunnel rewrite them later, but the
  # installer must seed them or the very first `nginx` start fails with
  # [emerg] on a clean machine.
  # The map's default follows PHP_VERSION (kept in step by `devstack php`);
  # per-site pins survive.
  MAP="$BREW/etc/nginx/php-versions.map"
  if [[ -f "$MAP" ]]; then
    { printf 'default %s;\n' "$BREW/var/run/php${PHPSHORT}-fpm.sock"; awk '$1 != "default" && NF' "$MAP"; } > "$MAP.tmp" && mv "$MAP.tmp" "$MAP"
  else
    printf 'default %s;\n' "$BREW/var/run/php${PHPSHORT}-fpm.sock" > "$MAP"
  fi
  # Leave a running tunnel's target alone; otherwise seed an inert one.
  tunnel_pid="$(sed -n 3p "$BREW/var/run/devstack-tunnel" 2>/dev/null || true)"
  if [[ -z "$tunnel_pid" ]] || ! kill -0 "$tunnel_pid" 2>/dev/null || ! grep -q t_local "$BREW/etc/nginx/tunnel-target.conf" 2>/dev/null; then
    printf 'set $t_root "/var/empty";\nset $t_sock "/dev/null";\nset $t_local "placeholder.invalid";\n' > "$BREW/etc/nginx/tunnel-target.conf"
    printf 'sub_filter "http://placeholder.invalid" "https://$host";\n' > "$BREW/etc/nginx/tunnel-subs.conf"
  fi
fi
ok "nginx"

render "$SCRIPT_DIR/config/dnsmasq-tld.conf.template" "$BREW/etc/dnsmasq.d/${TLD}-tld.conf"
if ! grep -q "^conf-dir=$BREW/etc/dnsmasq.d" "$BREW/etc/dnsmasq.conf" 2>/dev/null; then
  if is_dry; then dry "append conf-dir=$BREW/etc/dnsmasq.d/ to $BREW/etc/dnsmasq.conf"
  else echo "conf-dir=$BREW/etc/dnsmasq.d/,*.conf  # added by brew-dev-stack" >> "$BREW/etc/dnsmasq.conf"; fi
fi
# A TLD change leaves the old one's resolver rule and certificate behind.
if [[ -n "$OLD_TLD" && "$OLD_TLD" != "$TLD" ]]; then
  if is_dry; then dry "remove the .$OLD_TLD dnsmasq rule and certificate"
  else
    rm -f "$BREW/etc/dnsmasq.d/${OLD_TLD}-tld.conf" "$BREW/etc/nginx/certs/local-${OLD_TLD}.pem" "$BREW/etc/nginx/certs/local-${OLD_TLD}-key.pem"
    ok "removed the .$OLD_TLD dnsmasq rule and certificate"
  fi
  [[ -f "/etc/resolver/$OLD_TLD" ]] && warn "remove the old resolver yourself:  sudo rm /etc/resolver/$OLD_TLD"
fi
ok "dnsmasq"

# php-fpm: unix socket avoids port collisions with other PHP versions.
FPM_POOL="$BREW/etc/php/$PHP_VERSION/php-fpm.d/www.conf"
FPM_CONF="$BREW/etc/php/$PHP_VERSION/php-fpm.conf"
if is_dry; then
  dry "point $FPM_POOL at $BREW/var/run/php${PHPSHORT}-fpm.sock (mode 0600, owner $USER)"
  dry "set per-version error log in $FPM_CONF"
  dry "write zz-error-log.ini (errors, 512M memory, 128M uploads) and zz-mailpit.ini into EVERY installed PHP's conf.d"
elif [[ -f "$FPM_POOL" ]]; then
  # Mode 0600: nginx's workers run as you (nginx.conf `user`), so nothing else
  # needs the socket. Group access would hand every account in `staff` —
  # every standard macOS user — PHP execution as you.
  sed_file "$FPM_POOL" \
    -e "s|^listen = .*|listen = $BREW/var/run/php${PHPSHORT}-fpm.sock|" \
    -e "s|^;\{0,1\}listen.owner = .*|listen.owner = $USER|" \
    -e "s|^;\{0,1\}listen.group = .*|listen.group = $GROUP|" \
    -e "s|^;\{0,1\}listen.mode = .*|listen.mode = 0600|"
  # Per-version error log: a root-owned shared php-fpm.log from another version
  # makes launchd fail this service with status 78 before php-fpm even starts.
  sed_file "$FPM_CONF" -e "s|^;\{0,1\}error_log = .*|error_log = $BREW/var/log/php-fpm-${PHP_VERSION}.log|"
  touch "$BREW/var/log/php-error.log"
  ok "php-fpm ($PHP_VERSION) on unix socket, errors to $BREW/var/log/php-error.log"
else
  die "php-fpm pool config not found at $FPM_POOL"
fi

if [[ "$WITH_MYSQL" == "1" ]]; then
  if is_dry; then dry "write $BREW/etc/my.cnf (development tuning)"; else
    # Replace only Homebrew's stock file (bind-address lines and comments) or
    # a missing one. A my.cnf with the user's own port, datadir or sql_mode is
    # left alone; and so is ours from an earlier run, which may carry a
    # `devstack mysql perf` choice.
    MYCNF="$BREW/etc/my.cnf"
    if [[ -f "$MYCNF" ]] && grep -q 'tuned for a local development machine' "$MYCNF"; then
      ok "mysql (already tuned — kept as is)"
    elif [[ ! -f "$MYCNF" ]] || ! grep -vE '^[[:space:]]*(#.*|\[mysqld\]|(mysqlx-)?bind-address[[:space:]]*=[[:space:]]*127\.0\.0\.1)?[[:space:]]*$' "$MYCNF" | grep -q .; then
      tmp="$(mktemp)"; cp "$SCRIPT_DIR/config/my.cnf.template" "$tmp"; chmod 644 "$tmp"
      install_file "$tmp" "$MYCNF"
      ok "mysql (tuned for development)"
    else
      warn "kept your own $MYCNF — the stack's laptop tuning is in config/my.cnf.template if you want it"
    fi
  fi
fi

if [[ "$WITH_PHPMYADMIN" == "1" ]]; then
  if is_dry; then
    dry "write $BREW/etc/phpmyadmin.config.inc.php with a fresh 32-char blowfish_secret"
    dry "symlink $SITES_DIR/phpmyadmin -> $BREW/share/phpmyadmin"
  else
  # Pipe-free: `tr | head -c` SIGPIPEs tr, which `set -o pipefail` turns into
  # an abort. Intermittent, so it would have looked like a flaky installer.
  PMA_CFG="$BREW/etc/phpmyadmin.config.inc.php"
  # Keep the secret across re-runs: a new one signs everyone out.
  SECRET="$(sed -nE "s/^\\\$cfg\['blowfish_secret'\] = '([A-Za-z0-9]{32})';.*/\1/p" "$PMA_CFG" 2>/dev/null | head -1 || true)"
  if [[ -z "$SECRET" ]]; then
    SECRET="$(openssl rand -base64 48)"; SECRET="${SECRET//[^A-Za-z0-9]/}"; SECRET="${SECRET:0:32}"
  fi
  tmp="$(mktemp)"
  sed -e "s|{{SECRET}}|$SECRET|" -e "s|{{BREW}}|$BREW|g" \
      "$SCRIPT_DIR/config/phpmyadmin.config.inc.php.template" > "$tmp"
  # 600: php-fpm runs as you; the admin group has no reason to read the secret.
  chmod 600 "$tmp"
  install_file "$tmp" "$PMA_CFG"
  chmod 600 "$PMA_CFG"
  mkdir -p "$BREW/var/tmp/phpmyadmin" && chmod 700 "$BREW/var/tmp/phpmyadmin"
  # Never nest a link inside, or replace, a phpmyadmin folder that is yours.
  if [[ -e "$SITES_DIR/phpmyadmin" && ! -L "$SITES_DIR/phpmyadmin" ]]; then
    warn "$SITES_DIR/phpmyadmin exists and is not the stack's link — left alone"
  else
    ln -sfn "$BREW/share/phpmyadmin" "$SITES_DIR/phpmyadmin"
    ok "phpmyadmin → https://phpmyadmin.$TLD (symlinked into $SITES_DIR)"
  fi
  fi
fi

if [[ "$WITH_ADMINER" == "1" ]]; then
  if is_dry; then
    dry "download Adminer to $SITES_DIR/adminer/index.php"
  else
    if [[ -f "$SITES_DIR/adminer/index.php" && ! -f "$SITES_DIR/adminer/.brew-dev-stack" ]]; then
      warn "$SITES_DIR/adminer is your own — left alone"
    else
      SITES_DIR="$SITES_DIR" TLD="$TLD" "$SCRIPT_DIR/bin/devstack" install adminer >/dev/null 2>&1 \
        && ok "adminer → https://adminer.$TLD" \
        || warn "adminer install failed — run: bin/devstack install adminer"
    fi
  fi
fi

# Persist the layout so the CLI uses the same values. Without this, installing
# with a non-default SITES_DIR or TLD leaves every devstack command falling back
# to ~/sites and .test, silently operating on the wrong paths. Everything else
# in the file (ADMIN_*, DB_ADMIN_*) is carried over untouched.
if is_dry; then
  dry "record SITES_DIR / TLD / PHP_VERSION in $CFG"
else
  mkdir -p "$CFG_DIR"
  tmp="$(mktemp)"
  {
    echo "# brew-dev-stack configuration."
    echo
    echo "# Stack layout (written by install.sh; environment variables still override)."
    printf 'SITES_DIR="%s"\nTLD="%s"\nPHP_VERSION="%s"\n' "$SITES_DIR" "$TLD" "$PHP_VERSION"
    if [[ -f "$CFG" ]]; then
      kept="$(grep -vE '^(# brew-dev-stack configuration\.|# Stack layout .*|SITES_DIR=.*|TLD=.*|PHP_VERSION=.*)$' "$CFG" | sed '/./,$!d' || true)"
      [[ -n "$kept" ]] && { echo; printf '%s\n' "$kept"; }
    fi
  } > "$tmp"
  mv "$tmp" "$CFG"
  chmod 600 "$CFG"
  ok "settings recorded in $CFG"
fi

# Every installed PHP version gets the stack's conf.d (mail catcher, limits,
# error log) and the version that serves sites gets its socket and restart.
# One implementation, in devstack, rather than a copy here that drifts.
if ! is_dry; then
  SITES_DIR="$SITES_DIR" TLD="$TLD" PHP_VERSION="$PHP_VERSION" "$SCRIPT_DIR/bin/devstack" php sync \
    | sed 's/^  //' | while IFS= read -r line; do info "$line"; done
  # The CLI follows the serving version; Homebrew links its newest `php` when
  # composer or wp-cli is installed, which is the drift doctor warns about.
  brew unlink php >/dev/null 2>&1 || true
  brew link --overwrite --force "php@$PHP_VERSION" >/dev/null 2>&1 && ok "cli php linked to $PHP_VERSION" \
    || warn "could not link cli php to $PHP_VERSION — run: brew link --overwrite --force php@$PHP_VERSION"
fi

if [[ "$WITH_MAILPIT" == "1" ]]; then
  if is_dry; then
    dry "install Mailpit, route php mail() to it, serve https://mailpit.$TLD"
  else
    SITES_DIR="$SITES_DIR" TLD="$TLD" "$SCRIPT_DIR/bin/devstack" install mailpit >/dev/null 2>&1 \
      && ok "mailpit → https://mailpit.$TLD" \
      || warn "mailpit install failed — run: bin/devstack install mailpit"
  fi
fi

# Put `devstack` on PATH. A symlink into $BREW/bin (already on PATH for any
# Homebrew user) rather than a copy, so a git pull updates the command. The
# script resolves its own symlink, so it still finds its siblings.
if is_dry; then
  dry "symlink $BREW/bin/devstack -> $SCRIPT_DIR/bin/devstack"
else
  ln -sfn "$SCRIPT_DIR/bin/devstack" "$BREW/bin/devstack"
  ok "devstack on PATH ($BREW/bin/devstack)"
fi

# The dashboard is served from the repo itself, so it stays in step with the
# CLI it reports on. A symlink means the existing wildcard vhost picks it up
# with no extra nginx config.
if is_dry; then
  dry "symlink $SITES_DIR/devstack -> $SCRIPT_DIR/web  (dashboard at https://devstack.$TLD)"
else
  if [[ -e "$SITES_DIR/devstack" && ! -L "$SITES_DIR/devstack" ]]; then
    warn "$SITES_DIR/devstack exists and is not the stack's link — dashboard not linked"
  else
    ln -sfn "$SCRIPT_DIR/web" "$SITES_DIR/devstack"
    ok "dashboard → https://devstack.$TLD"
  fi
fi

# --- certificates ----------------------------------------------------------
bold "Certificates"
if [[ ! -d "$(mkcert -CAROOT 2>/dev/null)" ]] || ! security find-certificate -c mkcert /Library/Keychains/System.keychain >/dev/null 2>&1; then
  warn "mkcert CA is not installed in your trust store yet."
  info "Run:  mkcert -install     (asks for your password)"
fi
if is_dry; then
  dry "generate $BREW/etc/nginx/certs/local-$TLD.pem with one SAN per project"
else
  SITES_DIR="$SITES_DIR" TLD="$TLD" "$SCRIPT_DIR/bin/site-cert-regen" || warn "cert generation reported a problem"
fi

# --- done ------------------------------------------------------------------
is_dry && { echo; bold "Dry run complete — no changes made."; echo "  Re-run without --dry-run to apply."; exit 0; }
bold "Remaining steps (these need sudo — run them yourself)"
cat <<EOF

  1. Trust the local CA (once):
       mkcert -install

  2. Tell macOS to resolve .$TLD locally (once):
       sudo mkdir -p /etc/resolver
       echo "nameserver 127.0.0.1" | sudo tee /etc/resolver/$TLD >/dev/null

  3. Start the services (nginx and dnsmasq bind privileged ports, so root):
       brew services start php@$PHP_VERSION
       sudo brew services start dnsmasq
       sudo brew services start nginx
$([[ "$WITH_MYSQL" == "1" ]] && echo "       brew services start mysql")

  Then open the dashboard:
       open https://devstack.$TLD

  And create a project:
       mkdir -p $SITES_DIR/hello && echo '<?php phpinfo();' > $SITES_DIR/hello/index.php
       devstack reload
       open https://hello.$TLD

EOF
