#!/usr/bin/env bash
#
# Remove everything brew-dev-stack installed or generated — the disease this
# project exists to cure is tools that leave invisible leftovers, so the
# uninstaller must know about every single thing the stack can create, and put
# back what was there before.
#
# It does NOT touch: your projects in $SITES_DIR, MySQL/PostgreSQL/Redis data
# (site databases and their users included), or any Homebrew package.
#
set -euo pipefail

# Settings resolve as everywhere else: environment > recorded config > default.
CONFIG_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/brew-dev-stack/config"
cfg_get() {
  [[ -f "$CONFIG_FILE" ]] || return 0
  # shellcheck source=/dev/null
  ( . "$CONFIG_FILE" >/dev/null 2>&1; eval "printf '%s' \"\${$1:-}\"" )
}
TLD="${TLD:-$(cfg_get TLD)}";             TLD="${TLD:-test}"
SITES_DIR="${SITES_DIR:-$(cfg_get SITES_DIR)}"; SITES_DIR="${SITES_DIR:-$HOME/sites}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if command -v brew >/dev/null 2>&1; then BREW="$(brew --prefix)"
elif [[ -x /opt/homebrew/bin/brew ]]; then BREW=/opt/homebrew
else BREW=/usr/local; fi
export PATH="$BREW/bin:$BREW/sbin:/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"

ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
skip() { printf '  \033[2m·\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }

# Valet and Herd use the same /etc/resolver file; removing it breaks them.
other_resolver_owner=""
[[ -d "$HOME/.config/valet" ]] && other_resolver_owner="Laravel Valet"
[[ -d "/Applications/Herd.app" || -d "$HOME/Library/Application Support/Herd" ]] && other_resolver_owner="Herd"

cat <<EOF
This removes everything brew-dev-stack installed or generated, and restores
the configuration files it replaced from their original backups:

  services   nginx, dnsmasq, the php@ FPMs serving sites, Mailpit, site workers
  nginx      vhosts, PHP-version map, tunnel targets, certificates; nginx.conf
             restored from its pre-install backup
  php        the stack's conf.d files in EVERY version; pool and php-fpm.conf
             edits restored; disabled Valet pools re-enabled
  mysql      my.cnf restored from its pre-install backup
  dnsmasq    the .$TLD rule and the conf-dir line the installer added
  tooling    the devstack command, the MCP registration, the dashboard,
             adminer and phpmyadmin (only the stack's own), config and caches
  logs       the stack's logs under $BREW/var/log
  system     /etc/resolver/$TLD (needs sudo)$([[ -n "$other_resolver_owner" ]] && printf ' — kept, %s uses it' "$other_resolver_owner")

It does NOT touch your projects, your databases (or their users), or any
Homebrew package.

EOF
read -r -p "Continue? [y/N] " ans
[[ "$ans" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 0; }
echo

# restore <file> <marker>: if the file is the stack's (contains marker), put the
# original back — the newest backup that is NOT itself the stack's version.
# (Re-runs that changed a setting also back up the stack's own earlier file.)
restore() {
  local f="$1" marker="$2" oldest="" b
  [[ -f "$f" ]] || return 0
  grep -q "$marker" "$f" 2>/dev/null || { skip "$(basename "$f") is not the stack's — left as is"; return 0; }
  while IFS= read -r b; do
    [[ -n "$b" ]] || continue
    grep -q "$marker" "$b" 2>/dev/null || oldest="$b"
  done < <(find "$(dirname "$f")" -maxdepth 1 -name "$(basename "$f").bak-*" 2>/dev/null | sort)
  if [[ -n "$oldest" ]]; then
    cp "$oldest" "$f" && ok "$(basename "$f") restored from $(basename "$oldest")"
  else
    rm -f "$f" && ok "$(basename "$f") removed (there was none before the install)"
  fi
}

# --- services --------------------------------------------------------------
MAP="$BREW/etc/nginx/php-versions.map"
php_in_use=""
[[ -f "$MAP" ]] && php_in_use="$(sed -nE 's|.*/php([0-9])([0-9]+)-fpm\.sock;.*|\1.\2|p' "$MAP" | awk '!seen[$0]++')"
for v in $php_in_use; do
  brew services stop "php@$v" >/dev/null 2>&1 && ok "stopped php@$v" || skip "php@$v not running"
done
sudo brew services stop nginx   >/dev/null 2>&1 && ok "stopped nginx"   || skip "nginx not running as a root service"
sudo brew services stop dnsmasq >/dev/null 2>&1 && ok "stopped dnsmasq" || skip "dnsmasq not running as a root service"

# Mailpit runs from our own agent, not brew's service.
launchctl bootout "gui/$(id -u)/dev.brewdevstack.mailpit" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/dev.brewdevstack.mailpit.plist" && ok "mailpit agent removed"

# Laravel queue/schedule workers, one agent per site.
found_worker=0
for plist in "$HOME"/Library/LaunchAgents/dev.brewdevstack.*.plist; do
  [[ -e "$plist" ]] || continue
  label="$(basename "$plist" .plist)"
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  rm -f "$plist"
  ok "worker removed: $label"
  found_worker=1
done
[[ "$found_worker" == 0 ]] && skip "no site workers installed"

# --- nginx -----------------------------------------------------------------
rm -f "$BREW/etc/nginx/servers/local-dev.conf" \
      "$BREW/etc/nginx/servers/zz-tunnel.conf" \
      "$BREW/etc/nginx/servers/mailpit.conf" \
      "$MAP" \
      "$BREW/etc/nginx/tunnel-target.conf" \
      "$BREW/etc/nginx/tunnel-subs.conf" \
      "$BREW/etc/nginx/certs/"local-*.pem
ok "nginx vhosts, map, tunnel targets and certificates removed"
restore "$BREW/etc/nginx/nginx.conf" "Generated by brew-dev-stack"

# --- php: the stack's conf.d in every version ------------------------------
for ini in "$BREW"/etc/php/*/conf.d/zz-error-log.ini \
           "$BREW"/etc/php/*/conf.d/zz-xdebug.ini \
           "$BREW"/etc/php/*/conf.d/zz-redis.ini; do
  [[ -e "$ini" ]] && rm -f "$ini"
done
ok "stack php configuration removed from every version"

for d in "$BREW"/etc/php/*/; do
  v="$(basename "$d")"
  restore "$d/php-fpm.d/www.conf" "$BREW/var/run/php${v//./}-fpm.sock"
  restore "$d/php-fpm.conf" "php-fpm-${v}.log"
  for pool in "$d"php-fpm.d/*valet*.conf.disabled; do
    [[ -e "$pool" ]] || continue
    mv "$pool" "${pool%.disabled}" && ok "re-enabled $(basename "${pool%.disabled}") for PHP $v"
  done
done

# Removing the Mailpit redirection would silently return mail() to the real
# MTA — a test site could then email a real person. Point it at /usr/bin/true
# instead: mail is discarded, not delivered. Delete these files to undo that.
for ini in "$BREW"/etc/php/*/conf.d/zz-mailpit.ini; do
  [[ -e "$ini" ]] || continue
  cat > "$ini" <<'MAILEOF'
; Left by brew-dev-stack's uninstaller. Without this, mail() goes to the system
; MTA, which attempts REAL delivery. Discarding is the safer default; delete
; this file if you want the system MTA back.
sendmail_path = "/usr/bin/true"
MAILEOF
done
ok "mail() now discards instead of delivering (see zz-mailpit.ini comment)"

# --- mysql, dnsmasq, phpmyadmin --------------------------------------------
restore "$BREW/etc/my.cnf" "tuned for a local development machine"

rm -f "$BREW/etc/dnsmasq.d/"*-tld.conf
if [[ -f "$BREW/etc/dnsmasq.conf" ]]; then
  tmp="$(mktemp)"
  grep -vxE "conf-dir=$BREW/etc/dnsmasq.d/,\*\.conf( +# added by brew-dev-stack)?" "$BREW/etc/dnsmasq.conf" > "$tmp" || true
  cat "$tmp" > "$BREW/etc/dnsmasq.conf"; rm -f "$tmp"
fi
ok "dnsmasq rule and conf-dir line removed"

rm -f "$BREW/etc/phpmyadmin.config.inc.php"
rm -rf "$BREW/var/tmp/phpmyadmin"
ok "phpmyadmin configuration removed"

# --- tooling ---------------------------------------------------------------
[[ "$(readlink "$BREW/bin/devstack" 2>/dev/null)" == *brew-dev-stack* || "$(readlink "$BREW/bin/devstack" 2>/dev/null)" == "$SCRIPT_DIR/bin/devstack" ]] \
  && rm -f "$BREW/bin/devstack" && ok "devstack removed from PATH"
command -v claude >/dev/null 2>&1 && claude mcp remove -s user devstack >/dev/null 2>&1 \
  && ok "MCP registration removed" || skip "no MCP registration (or claude CLI absent)"

# Only the links the installer made: a phpmyadmin or devstack of your own stays.
if [[ -L "$SITES_DIR/phpmyadmin" && "$(readlink "$SITES_DIR/phpmyadmin")" == "$BREW/share/phpmyadmin" ]]; then
  rm -f "$SITES_DIR/phpmyadmin" && ok "phpmyadmin link removed"
fi
if [[ -L "$SITES_DIR/devstack" && "$(readlink "$SITES_DIR/devstack")" == */web ]]; then
  rm -f "$SITES_DIR/devstack" && ok "dashboard link removed"
fi
# Adminer: the stack's marker, or (older installs) nothing but Adminer's file.
if [[ -f "$SITES_DIR/adminer/.brew-dev-stack" ]] || \
   { [[ "$(find "$SITES_DIR/adminer" -type f 2>/dev/null | wc -l | tr -d ' ')" == 1 ]] && \
     head -c 3000 "$SITES_DIR/adminer/index.php" 2>/dev/null | grep -qi 'adminer'; }; then
  rm -rf "$SITES_DIR/adminer" && ok "adminer removed"
elif [[ -d "$SITES_DIR/adminer" ]]; then
  skip "$SITES_DIR/adminer has files the stack did not put there — left alone"
fi

rm -f "$BREW/var/run/devstack-tunnel"
rm -f "${TMPDIR:-/tmp}"/devstack-tunnel.* 2>/dev/null || true
rm -rf "$HOME/Library/Caches/brew-dev-stack"
find /var/tmp -maxdepth 1 -name 'devstack-web-*' -user "$(id -u)" -delete 2>/dev/null || true
ok "tunnel state and dashboard caches removed"

rm -f "$BREW/var/log/php-error.log" "$BREW"/var/log/php-fpm-*.log "$BREW/var/log/mailpit.log" \
      "$BREW/var/log/nginx/${TLD}-access.log" "$BREW/var/log/nginx/${TLD}-error.log" \
      "$BREW/var/log/nginx/tunnel-access.log" "$BREW/var/log/nginx/tunnel-error.log"
rm -rf "$BREW/var/log/xdebug"
ok "the stack's logs removed"

rm -f "$CONFIG_FILE"
rmdir "$(dirname "$CONFIG_FILE")" 2>/dev/null || true
ok "settings removed ($CONFIG_FILE: your name, email, layout)"

# --- system ----------------------------------------------------------------
if [[ -n "$other_resolver_owner" ]]; then
  skip "/etc/resolver/$TLD kept — $other_resolver_owner uses it too"
elif [[ -f "/etc/resolver/$TLD" ]]; then
  sudo rm -f "/etc/resolver/$TLD" && ok "/etc/resolver/$TLD removed"
fi

echo
echo "Done. Left in place on purpose:"
echo "  · Homebrew packages:  brew uninstall nginx dnsmasq mkcert wp-cli … as you wish"
echo "  · site databases and their MySQL users (dev_*, wp_*) — drop them per site with"
echo "    'devstack rm' before uninstalling, or by hand"
echo "  · pecl builds (xdebug.so, redis.so) in $BREW/lib/php/pecl/<api>/ — they are"
echo "    outside every php@ keg, so 'brew uninstall php@X' does not remove them"
echo "  · lines pecl added to php.ini were removed at install and are not re-added"
echo "  · the 'bind 127.0.0.1' line in redis.conf, if 'install redis' set it (harmless)"
echo "  · which php@ is linked as the cli 'php':  brew link --overwrite php@X  to change it"
echo "  · the local CA remains trusted:  mkcert -uninstall  to revoke it"
echo "  · config backups (*.bak-*) in $BREW/etc"
