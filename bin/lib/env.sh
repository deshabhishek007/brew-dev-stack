# Shared by bin/devstack and bin/site-cert-regen (sourced, not run): settings,
# Homebrew's prefix and a usable PATH. One copy, so the two cannot drift.
# shellcheck shell=bash

# Settings resolve as: environment variable > config file > default.
# The config file is written by install.sh so every command uses the same sites
# directory, TLD and PHP version the stack was actually configured with.
CONFIG_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/brew-dev-stack/config"
_env_TLD="${TLD:-}"; _env_SITES="${SITES_DIR:-}"; _env_PHP="${PHP_VERSION:-}"
# shellcheck source=/dev/null
[[ -f "$CONFIG_FILE" ]] && . "$CONFIG_FILE"
TLD="${_env_TLD:-${TLD:-test}}"
SITES_DIR="${_env_SITES:-${SITES_DIR:-$HOME/sites}}"
PHP_VERSION="${_env_PHP:-${PHP_VERSION:-8.3}}"
unset _env_TLD _env_SITES _env_PHP

# Locate Homebrew without relying on PATH. php-fpm, launchd agents and cron
# all run with a minimal or empty environment, where `brew` is not found and
# every command would fail on the first line.
if command -v brew >/dev/null 2>&1; then BREW="$(brew --prefix)"
elif [[ -x /opt/homebrew/bin/brew ]]; then BREW="$(/opt/homebrew/bin/brew --prefix)"
elif [[ -x /usr/local/bin/brew ]]; then BREW="$(/usr/local/bin/brew --prefix)"
else echo "Homebrew not found (looked on PATH, /opt/homebrew, /usr/local)" >&2; exit 1
fi
# System directories are listed explicitly: when PATH is unset (php-fpm),
# "$PATH" expands to nothing and tools like lsof in /usr/sbin vanish —
# checks that shell out then report the opposite of the truth.
export PATH="$BREW/bin:$BREW/sbin:/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"
# postgresql@N is keg-only: its psql, createdb and pg_isready are not linked
# into $BREW/bin. With none on PATH, use the newest installed one.
if ! command -v psql >/dev/null 2>&1; then
  _pgbin=""
  for _pg in "$BREW"/opt/postgresql@*/bin; do [[ -x "$_pg/psql" ]] && _pgbin="$_pg"; done
  [[ -n "$_pgbin" ]] && PATH="$PATH:$_pgbin"
  unset _pg _pgbin
fi
