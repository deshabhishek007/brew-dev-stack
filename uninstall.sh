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

case "${1:-}" in
  "") ;;
  -h|--help)
    cat <<'EOF'
Usage: ./uninstall.sh

Removes everything brew-dev-stack installed or generated and restores the
configuration files it replaced. It lists what it will do and asks before
changing anything. Your projects, databases and Homebrew packages stay.
EOF
    exit 0 ;;
  *) echo "Unknown option: $1 (see --help)" >&2; exit 1 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Settings (environment > recorded config > default), $BREW and PATH: the same
# resolution every other script uses.
# shellcheck source=bin/lib/env.sh
. "$SCRIPT_DIR/bin/lib/env.sh"

ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
skip() { printf '  \033[2m·\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; LEFT+=("$*"); }
LEFT=()   # what could not be put back, repeated in the summary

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
             edits restored; disabled Valet pools re-enabled. mail() is then
             DISCARDED (not delivered) — see zz-mailpit.ini to change that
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

# restore <file> <stack-regex> <fallback>: if the file is the stack's (matches
# the regex), put the original back. The original is the newest backup that is
# not itself a stack version — re-runs back up the stack's own earlier file,
# and older releases and hand migrations named backups .backup-* / .orig-*.
# With no original: "default" uses Homebrew's <file>.default, "remove" deletes
# a file only the stack ever wrote, and "keep" leaves it and says so. A config
# a service needs to start (php-fpm, nginx, mysql) is never just deleted.
restore() {
  local f="$1" re="$2" fallback="$3" best="" b name
  [[ -f "$f" ]] || return 0
  name="$(basename "$f")"
  grep -qE "$re" "$f" 2>/dev/null || { skip "$name is not the stack's — left as is"; return 0; }
  while IFS= read -r b; do
    b="${b#* }"
    grep -qE "$re" "$b" 2>/dev/null || { best="$b"; break; }
  done < <(find "$(dirname "$f")" -maxdepth 1 -type f \
             \( -name "$name.bak-*" -o -name "$name.backup*" -o -name "$name.orig*" -o -name "$name-backup*" \) \
             -exec stat -f '%m %N' {} + 2>/dev/null | sort -rn)
  if [[ -n "$best" ]]; then
    cp "$best" "$f" && ok "$name restored from $(basename "$best")"
  elif [[ "$fallback" == default && -f "$f.default" ]] && ! grep -qE "$re" "$f.default"; then
    cp "$f.default" "$f" && ok "$name reset to Homebrew's default ($name.default)"
  elif [[ "$fallback" == remove ]]; then
    rm -f "$f" && ok "$name removed (the stack created it)"
  else
    warn "$name: no original found — left as the stack wrote it ($f)"
  fi
}

# --- services --------------------------------------------------------------
# A running tunnel keeps a site public after the stack is gone.
tunnel_pid="$(sed -n 3p "$BREW/var/run/devstack-tunnel" 2>/dev/null || true)"
if [[ "$tunnel_pid" =~ ^[0-9]+$ ]] && [[ "$(ps -p "$tunnel_pid" -o comm= 2>/dev/null)" == *cloudflared* ]]; then
  kill "$tunnel_pid" 2>/dev/null && ok "stopped the running tunnel"
fi
MAP="$BREW/etc/nginx/php-versions.map"
# Every version nginx routes to, and any the stack prepared that no longer
# serves a site (a removed pin): their pools point at the stack's socket.
php_in_use=""
[[ -f "$MAP" ]] && php_in_use="$(sed -nE 's|.*/php([0-9])([0-9]+)-fpm\.sock;.*|\1.\2|p' "$MAP")"
for d in "$BREW"/etc/php/*/; do
  v="$(basename "$d")"
  grep -q "php${v//./}-fpm.sock" "$d/php-fpm.d/www.conf" 2>/dev/null && php_in_use+=$'\n'"$v"
done
php_in_use="$(awk 'NF && !seen[$0]++' <<<"$php_in_use")"
for v in $php_in_use; do
  brew services stop "php@$v" >/dev/null 2>&1 && ok "stopped php@$v" || skip "php@$v not running"
done
sudo brew services stop nginx   >/dev/null 2>&1 && ok "stopped nginx"   || skip "nginx not running as a root service"
sudo brew services stop dnsmasq >/dev/null 2>&1 && ok "stopped dnsmasq" || skip "dnsmasq not running as a root service"

# Mailpit runs from our own agent, not brew's service.
launchctl bootout "gui/$(id -u)/dev.brewdevstack.mailpit" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/dev.brewdevstack.mailpit.plist" && ok "mailpit agent removed"

# Laravel queue/schedule workers and app sites, one agent each.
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
# Backups of those vhosts: Homebrew's stock nginx.conf includes servers/*, so a
# leftover copy would load against deleted certificates and stop nginx.
rm -f "$BREW"/etc/nginx/servers/{local-dev,zz-tunnel,mailpit}.conf.*
# App sites' vhosts (devstack app): they use the certificates removed above.
rm -f "$BREW"/etc/nginx/servers/app-*.conf "$BREW"/var/log/devstack-app-*.log
rm -rf "$BREW/etc/nginx/brew-dev-stack-backups"
ok "nginx vhosts, their backups, map, tunnel targets and certificates removed"
# Releases before 0.2.0 wrote nginx.conf without the marker ("No Valet" was
# in their header instead).
restore "$BREW/etc/nginx/nginx.conf" "Generated by brew-dev-stack|No Valet, no Herd" default

# --- php: the stack's conf.d in every version ------------------------------
for ini in "$BREW"/etc/php/*/conf.d/zz-error-log.ini \
           "$BREW"/etc/php/*/conf.d/zz-xdebug.ini \
           "$BREW"/etc/php/*/conf.d/zz-redis.ini; do
  [[ -e "$ini" ]] && rm -f "$ini"
done
ok "stack php configuration removed from every version"

for d in "$BREW"/etc/php/*/; do
  v="$(basename "$d")"
  restore "$d/php-fpm.d/www.conf" "$BREW/var/run/php${v//./}-fpm.sock" default
  restore "$d/php-fpm.conf" "php-fpm-${v}.log" default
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
restore "$BREW/etc/my.cnf" "tuned for a local development machine" keep

rm -f "$BREW/etc/dnsmasq.d/"*-tld.conf
# Only the line the installer marked: an unmarked conf-dir line was there
# before (Valet adds the same one) and other tools rely on it.
if [[ -f "$BREW/etc/dnsmasq.conf" ]]; then
  tmp="$(mktemp)"
  grep -vxE "conf-dir=$BREW/etc/dnsmasq.d/,\*\.conf +# added by brew-dev-stack" "$BREW/etc/dnsmasq.conf" > "$tmp" || true
  cat "$tmp" > "$BREW/etc/dnsmasq.conf"; rm -f "$tmp"
  grep -qE "^conf-dir=$BREW/etc/dnsmasq.d" "$BREW/etc/dnsmasq.conf" \
    && skip "dnsmasq.conf: a conf-dir line the stack did not add — left in place"
fi
ok "dnsmasq rule and the stack's conf-dir line removed"

restore "$BREW/etc/phpmyadmin.config.inc.php" "brew-dev-stack|LOCAL DEVELOPMENT ONLY" remove
rm -rf "$BREW/var/tmp/phpmyadmin"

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
# Adminer: only a folder carrying the stack's marker — the same rule install
# uses to decide the folder is the stack's to update.
if [[ -f "$SITES_DIR/adminer/.brew-dev-stack" ]]; then
  rm -rf "$SITES_DIR/adminer" && ok "adminer removed"
elif [[ -d "$SITES_DIR/adminer" ]]; then
  skip "$SITES_DIR/adminer is not marked as the stack's — left alone"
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
echo "  · config backups (*.bak-*, *.backup-*, *.orig-*) in $BREW/etc"
echo "  · mail() discards everything (zz-mailpit.ini in each PHP's conf.d) — delete"
echo "    those files to send through the system MTA again"
for r in /etc/resolver/*; do
  [[ -f "$r" && "$(basename "$r")" != "$TLD" ]] && grep -q '127.0.0.1' "$r" 2>/dev/null \
    && echo "  · $r points at 127.0.0.1 — an earlier TLD's, if it was the stack's: sudo rm $r"
done
if [[ ${#LEFT[@]} -gt 0 ]]; then
  echo
  echo "Could not put back (check these by hand):"
  printf '  · %s\n' "${LEFT[@]}"
fi
