<?php
/**
 * brew-dev-stack — entry point and reference.
 *
 * Read-only by design: any page the browser loads can reach 127.0.0.1, so a
 * panel that could create or delete sites would be exposed to CSRF and DNS
 * rebinding. Destructive operations stay in the terminal.
 */
declare(strict_types=1);

// A warning or deprecation must never land in the middle of the page: send
// it to the error log instead of the output.
set_error_handler(function (int $no, string $msg, string $file, int $line): bool {
    error_log("devstack dashboard: $msg in $file:$line");
    return true;
});

const CACHE_TTL = 15;

/** Health checks: results are kept this long, then rechecked. */
const HEALTH_TTL = 120;
/** A cached result older than this is not shown at all; the site is "unknown". */
const HEALTH_STALE = 600;
/** In flight at once. Sites share small php-fpm pools, and this page holds a worker. */
const HEALTH_CONCURRENCY = 3;
/** Per request, in seconds. */
const HEALTH_TIMEOUT = 6;
/** Total time this page may spend checking; whatever is left stays unknown. */
const HEALTH_BUDGET = 4.0;

/** Sites that are this stack's own tooling, not your projects. */
const STACK_SITES = ['devstack', 'adminer', 'phpmyadmin', 'mailpit'];

// php-fpm runs with no PATH, so `brew --prefix` cannot be found; look for it:
// an explicit HOMEBREW_PREFIX, then the prefix this PHP was installed under,
// then /opt/homebrew, then /usr/local.
$BREW = (function (): string {
    $env = rtrim((string) getenv('HOMEBREW_PREFIX'), '/');
    if ($env !== '' && is_executable("$env/bin/brew")) return $env;
    $php = (string) realpath(PHP_BINARY);
    foreach (['/opt/homebrew', '/usr/local'] as $p) {
        if (str_starts_with($php, "$p/") && is_executable("$p/bin/brew")) return $p;
    }
    return is_executable('/opt/homebrew/bin/brew') ? '/opt/homebrew'
         : (is_executable('/usr/local/bin/brew') ? '/usr/local' : '/opt/homebrew');
})();

function home_dir(): string
{
    $home = getenv('HOME') ?: ($_SERVER['HOME'] ?? '');
    if ($home === '' && function_exists('posix_getpwuid')) {
        $home = (posix_getpwuid(posix_geteuid()) ?: [])['dir'] ?? '';
    }
    return rtrim((string) $home, '/');
}

/** True when the current user owns $path (always true without posix). */
function owned_by_me(string $path): bool
{
    return !function_exists('posix_geteuid') || @fileowner($path) === posix_geteuid();
}

/** A private cache directory in the user's home, or null if there is none. */
function cache_dir(): ?string
{
    static $dir = false;
    if ($dir !== false) return $dir;
    $home = home_dir();
    $dir = null;
    if ($home === '') return null;
    $d = "$home/Library/Caches/brew-dev-stack";
    if (!is_dir($d)) @mkdir($d, 0700, true);
    if (is_dir($d) && !is_link($d) && owned_by_me($d)) {
        @chmod($d, 0700);
        $dir = $d;
    }
    return $dir;
}

function cache_read(string $name, int $ttl): ?string
{
    $dir = cache_dir();
    if ($dir === null) return null;
    $f = "$dir/$name";
    if (!is_file($f) || is_link($f) || !owned_by_me($f)) return null;
    if ((time() - (int) filemtime($f)) >= $ttl) return null;
    $raw = @file_get_contents($f);
    return $raw === false ? null : $raw;
}

/** Written to a temp file (0600) and renamed into place, so never half-written. */
function cache_write(string $name, string $data): void
{
    $dir = cache_dir();
    if ($dir === null) return;
    $tmp = @tempnam($dir, '.tmp-');
    if ($tmp === false) return;
    if (dirname($tmp) !== $dir) { @unlink($tmp); return; }   // tempnam fell back to /tmp
    @chmod($tmp, 0600);
    if (@file_put_contents($tmp, $data) === false || !@rename($tmp, "$dir/$name")) @unlink($tmp);
}

function devstack(string $args, bool $json = true): string|array
{
    $bin   = dirname(__DIR__) . '/bin/devstack';
    $name  = 'cli-' . md5($args) . ($json ? '.json' : '.txt');
    $raw   = cache_read($name, CACHE_TTL);
    if ($raw === null) {
        $raw = (string) (shell_exec(escapeshellarg($bin) . ' ' . $args . ($json ? ' --json' : '') . ' 2>/dev/null') ?: '');
        cache_write($name, $raw);
    }
    if (!$json) return $raw;
    $d = json_decode($raw, true);
    return is_array($d) ? $d : [];
}

function command_groups(string $help): array
{
    $groups = []; $current = null;
    foreach (explode("\n", $help) as $line) {
        if (preg_match('/^([A-Z][a-z]+)$/', trim($line), $m) && $line === trim($line)) {
            $current = $m[1]; $groups[$current] = [];
        } elseif ($current && preg_match('/^\s{2}(\S.*?)\s{2,}(\S.*)$/', $line, $m)) {
            $groups[$current][] = [trim($m[1]), trim($m[2])];
        }
    }
    return array_filter($groups);
}

/** A value from the config file, read the way the CLI's `. config` would see it. */
function config_value(string $key): string
{
    $base = getenv('XDG_CONFIG_HOME') ?: home_dir() . '/.config';
    $f = "$base/brew-dev-stack/config";
    if (!is_file($f) || !is_readable($f)) return '';
    $val = '';
    // KEY=value, KEY="value" or KEY='value', optionally followed by " # comment".
    $re = '/^\s*(?:export\s+)?' . preg_quote($key, '/') . '=(?:"([^"]*)"|\'([^\']*)\'|([^\s\'"]*))(?:\s+#.*)?\s*$/';
    foreach (file($f, FILE_IGNORE_NEW_LINES) ?: [] as $line) {   // last one wins, as in sh
        if (preg_match($re, $line, $m)) $val = ($m[1] ?? '') . ($m[2] ?? '') . ($m[3] ?? '');
    }
    return $val;
}

/** Environment, then the config file, then the default — the CLI's order. */
function setting(string $key, string $default): string
{
    return (string) (getenv($key) ?: config_value($key) ?: $default);
}

/** $url if it is an absolute http(s) URL, else null — never link anything else. */
function safe_url(?string $url): ?string
{
    if ($url === null || $url === '') return null;
    $scheme = strtolower((string) parse_url($url, PHP_URL_SCHEME));
    return in_array($scheme, ['http', 'https'], true) && parse_url($url, PHP_URL_HOST) ? $url : null;
}

/** The public hostname of a running quick tunnel, if there is one. */
function live_tunnel(string $brew, string $sitesDir): ?array
{
    if (trim(shell_exec("pgrep -f '[c]loudflared tunnel' 2>/dev/null") ?: '') === '') return null;

    $url = null;
    // site, url, pid — one per line (written by `devstack tunnel`)
    $state = @file("$brew/var/run/devstack-tunnel", FILE_IGNORE_NEW_LINES) ?: [];
    // cloudflared serves the quick tunnel hostname on its metrics port.
    $ch = curl_init('http://127.0.0.1:20241/quicktunnel');
    curl_setopt_array($ch, [CURLOPT_RETURNTRANSFER => true, CURLOPT_TIMEOUT => 1]);
    $body = curl_exec($ch);
    if ($body && ($d = json_decode((string) $body, true)) && !empty($d['hostname'])) {
        $url = 'https://' . $d['hostname'];
    }
    if ($url === null) {                       // fall back to what the tunnel wrote
        $url = trim($state[1] ?? '') ?: null;
    }

    // `devstack tunnel` writes the site name on the first line.
    $site = trim($state[0] ?? '') ?: null;
    $target = $site === null ? (@file_get_contents("$brew/etc/nginx/tunnel-target.conf") ?: '') : '';
    if (preg_match('~set \$t_root "([^"]+)"~', $target, $m) && !str_contains($m[1], '/var/empty')) {
        // The root is the project or its public/ or web/ docroot.
        $root = preg_replace('~/(public|web)$~', '', rtrim($m[1], '/'));
        $prefix = rtrim($sitesDir, '/') . '/';
        $site = str_starts_with($root, $prefix)
            ? explode('/', substr($root, strlen($prefix)))[0]
            : basename($root);
    }
    return ['site' => $site, 'url' => $url];
}

/** mkcert's root CA, to verify the sites' certificates; null if it is not there. */
function mkcert_ca(string $brew): ?string
{
    $dir = '';
    if (is_executable("$brew/bin/mkcert")) {
        $dir = trim((string) shell_exec('HOME=' . escapeshellarg(home_dir()) . ' '
            . escapeshellarg("$brew/bin/mkcert") . ' -CAROOT 2>/dev/null'));
    }
    if ($dir === '') $dir = home_dir() . '/Library/Application Support/mkcert';
    return is_readable("$dir/rootCA.pem") ? "$dir/rootCA.pem" : null;
}

/** One GET for a site's https URL, sent to 127.0.0.1 with the real name for SNI. */
function health_handle(string $url, ?string $ca): ?CurlHandle
{
    $p = parse_url($url);
    $host = $p['host'] ?? '';
    $scheme = strtolower($p['scheme'] ?? 'https');
    if ($host === '' || !in_array($scheme, ['http', 'https'], true)) return null;
    $port = (int) ($p['port'] ?? ($scheme === 'https' ? 443 : 80));
    $ch = curl_init("$scheme://$host:$port/");
    curl_setopt_array($ch, [
        CURLOPT_RESOLVE        => ["$host:$port:127.0.0.1"],
        CURLOPT_HTTPGET        => true,
        CURLOPT_TIMEOUT        => HEALTH_TIMEOUT,
        CURLOPT_CONNECTTIMEOUT => 2,
        CURLOPT_FOLLOWLOCATION => false,
        CURLOPT_WRITEFUNCTION  => fn($ch, string $data): int => strlen($data),   // body unused
        CURLOPT_SSL_VERIFYPEER => $ca !== null,
        CURLOPT_SSL_VERIFYHOST => $ca !== null ? 2 : 0,
        CURLOPT_USERAGENT      => 'devstack-dashboard',
    ]);
    if ($ca !== null) curl_setopt($ch, CURLOPT_CAINFO, $ca);
    return $ch;
}

function health_result(CurlHandle $ch, int $errno, string $tld): array
{
    if ($errno === CURLE_OPERATION_TIMEDOUT) return ['state' => 'slow'];
    if (in_array($errno, [35, 51, 58, 60], true)) return ['state' => 'tls', 'error' => curl_strerror($errno)];
    if ($errno !== CURLE_OK) return ['state' => 'down', 'error' => curl_strerror($errno)];
    $code  = (int) curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
    $rhost = strtolower((string) parse_url((string) curl_getinfo($ch, CURLINFO_REDIRECT_URL), PHP_URL_HOST));
    // An imported production database often sends every request to the live site.
    if ($rhost !== '' && $rhost !== $tld && !str_ends_with($rhost, ".$tld")) {
        return ['state' => 'away', 'code' => $code, 'host' => $rhost];
    }
    return ['state' => 'http', 'code' => $code];
}

/**
 * HTTP status for each site, a few at a time.
 *
 * All sites share a handful of php-fpm workers (and this page holds one), so
 * checks run HEALTH_CONCURRENCY at a time within HEALTH_BUDGET seconds. Each
 * result is cached for HEALTH_TTL; the oldest are rechecked first, so a site
 * left unchecked on one load is checked on the next. A site with no recent
 * result is reported as unknown (null), never as down.
 */
function site_health(array $sites, string $tld, string $brew): array
{
    $cached = json_decode((string) cache_read('health.json', PHP_INT_MAX), true);
    $cached = is_array($cached) ? $cached : [];
    $now = time();

    $byName = []; $queue = [];
    foreach ($sites as $s) {
        $byName[$s['name']] = $s;
        $at = (int) ($cached[$s['name']]['at'] ?? 0);
        // A slow site is rechecked rarely: abandoning a check does not stop
        // the PHP request it started, which keeps holding a php-fpm worker.
        $ttl = ($cached[$s['name']]['state'] ?? '') === 'slow' ? HEALTH_STALE : HEALTH_TTL;
        if ($now - $at >= $ttl) $queue[$s['name']] = $at;
    }
    asort($queue);                                  // never checked, then oldest
    $pending = array_map('strval', array_keys($queue));

    if ($pending) {
        $ca = mkcert_ca($brew);
        $mh = curl_multi_init();
        $active = [];
        $start = microtime(true);
        while (($pending || $active) && microtime(true) - $start < HEALTH_BUDGET) {
            while ($pending && count($active) < HEALTH_CONCURRENCY) {
                $name = array_shift($pending);
                $ch = health_handle((string) $byName[$name]['url'], $ca);
                if ($ch === null) continue;
                curl_multi_add_handle($mh, $ch);
                $active[spl_object_id($ch)] = [$name, $ch];
            }
            curl_multi_exec($mh, $running);
            while ($info = curl_multi_info_read($mh)) {
                $id = spl_object_id($info['handle']);
                if (!isset($active[$id])) continue;
                [$name, $ch] = $active[$id];
                $cached[$name] = health_result($ch, (int) $info['result'], $tld) + ['at' => time()];
                curl_multi_remove_handle($mh, $ch);
                unset($active[$id]);
            }
            if ($active) curl_multi_select($mh, 0.2);
        }
        // Out of budget: still waiting means no answer in that time. Record
        // it, so the site moves to the back of the queue — otherwise slow
        // sites sort first ("never checked") on every load, use up the whole
        // budget, and nothing else ever gets checked.
        foreach ($active as [$name, $ch]) {
            $cached[$name] = ['state' => 'slow', 'after' => (int) round(microtime(true) - $start), 'at' => time()];
            curl_multi_remove_handle($mh, $ch);
        }
        curl_multi_close($mh);
        cache_write('health.json', (string) json_encode(array_intersect_key($cached, $byName)));
    }

    $out = [];
    foreach ($byName as $name => $s) {
        $r = $cached[$name] ?? null;
        $out[$name] = is_array($r) && $now - (int) ($r['at'] ?? 0) < HEALTH_STALE ? $r : null;
    }
    return $out;
}

/** [css class, label, tooltip]. Any 2xx or 3xx is fine; a redirect to a login page is normal. */
function health_label(?array $r): array
{
    $code = (int) ($r['code'] ?? 0);
    return match (true) {
        $r === null                     => ['unk',  'unknown', 'Not checked yet — reload in a few seconds'],
        $r['state'] === 'slow'          => ['warn', 'no answer in ' . (int) ($r['after'] ?? HEALTH_TIMEOUT) . 's', 'Slow, or busy — not necessarily down; rechecked every ' . (HEALTH_STALE / 60) . ' minutes'],
        $r['state'] === 'tls'           => ['bad',  'TLS error', (string) ($r['error'] ?? '')],
        $r['state'] === 'down'          => ['down', 'down', (string) ($r['error'] ?? '')],
        $r['state'] === 'away'          => ['warn', 'redirects to ' . ($r['host'] ?? '?'),
                                            'Answers ' . $code . ' and sends visitors off this machine — often a production database with the live URL'],
        $code >= 200 && $code < 400     => ['ok',   (string) $code, ''],
        // Deliberately protected, not broken — do not raise these as faults.
        $code === 401 || $code === 403  => ['prot', (string) $code, ''],
        $code >= 400 && $code < 500     => ['warn', (string) $code, ''],
        default                         => ['bad',  (string) $code, ''],
    };
}

/** Which PHP version serves each site, from the nginx map. */
function php_versions(string $brew): array
{
    $map = @file_get_contents("$brew/etc/nginx/php-versions.map") ?: '';
    $out = ['default' => null];
    foreach (explode("\n", $map) as $line) {
        if (preg_match('~^\s*(\S+)\s+.*/php(\d)(\d+)-fpm\.sock~', $line, $m)) {
            $out[$m[1]] = $m[2] . '.' . $m[3];
        }
    }
    return $out;
}

/** How many messages Mailpit is holding. */
function mail_count(): ?int
{
    $ch = curl_init('http://127.0.0.1:8025/api/v1/messages?limit=1');
    curl_setopt_array($ch, [CURLOPT_RETURNTRANSFER => true, CURLOPT_TIMEOUT => 1]);
    $body = curl_exec($ch);
    if (!$body) return null;
    $d = json_decode((string) $body, true);
    return isset($d['total']) ? (int) $d['total'] : null;
}

/** Laravel workers and app servers (devstack app) this stack is running, by site. */
function workers(): array
{
    $out = [];
    foreach (explode("\n", (string) shell_exec("launchctl list 2>/dev/null")) as $line) {
        if (preg_match('~dev\.brewdevstack\.(\S+)\.(queue|schedule|app)$~', $line, $m)) {
            $out[$m[1]][] = $m[2];
        }
    }
    return $out;
}

/** Which stack services are installed, and whether each is running. */
function services(string $brew): array
{
    // name, formula dir, pgrep pattern (bracketed so the sh -c running it
    // does not match its own argv), ports
    $defs = [
        ['nginx',      'nginx',      '[n]ginx: master',    '80 · 443'],
        ['php-fpm',    'php',        '[p]hp-fpm: master',  'unix sockets'],
        ['dnsmasq',    'dnsmasq',    '[d]nsmasq',          '53'],
        ['MySQL',      'mysql',      '[m]ysqld',           '3306'],
        ['PostgreSQL', 'postgresql', '[p]ostgres -D',      '5432'],
        ['Redis',      'redis',      '[r]edis-server',     '6379'],
        ['Mailpit',    'mailpit',    '[m]ailpit',          '1025 · 8025'],
    ];
    $out = [];
    foreach ($defs as [$name, $formula, $pat, $port]) {
        $installed = is_dir("$brew/opt/$formula") || glob("$brew/opt/$formula@*");
        if (!$installed) continue;
        $running = trim(shell_exec("pgrep -f " . escapeshellarg($pat) . " 2>/dev/null") ?: '') !== '';
        $out[] = ['name' => $name, 'running' => $running, 'port' => $port];
    }
    return $out;
}

/** Messages of PHP errors of $types logged in the last 24h, from the last $bytes of $f. */
function recent_errors(string $f, int $bytes, string $types): array
{
    if (!is_file($f) || !is_readable($f)) return [];
    $fh = fopen($f, 'r');
    if (!$fh) return [];
    fseek($fh, max(0, filesize($f) - $bytes));
    $tail = (string) stream_get_contents($fh);
    fclose($fh);

    $cut = time() - 86400;
    $out = [];
    foreach (explode("\n", $tail) as $line) {
        if (!preg_match('~^\[(\d{2}-[A-Za-z]{3}-\d{4} \d{2}:\d{2}:\d{2})[^\]]*\]\s*(.*)$~', $line, $m)) continue;
        if (!preg_match('~^PHP (' . $types . '):~', $m[2])) continue;
        $ts = strtotime(str_replace('-', ' ', $m[1]));
        if ($ts === false || $ts < $cut) continue;
        $out[] = $m[2];
    }
    return $out;
}

/**
 * PHP errors in the last 24h per site: from the paths in php-error.log, plus
 * each WordPress site's own debug.log (WP_DEBUG_LOG), whose counts are cached.
 */
function site_errors(string $brew, string $sitesDir, array $sites): array
{
    $out = [];
    foreach (recent_errors("$brew/var/log/php-error.log", 65536, 'Warning|Fatal error|Parse error|Recoverable error') as $msg) {
        if (preg_match('~' . preg_quote(rtrim($sitesDir, '/') . '/', '~') . '([^/\s]+)/~', $msg, $sm)) {
            $out[$sm[1]] = ($out[$sm[1]] ?? 0) + 1;
        }
    }

    $wp = json_decode((string) cache_read('wp-errors.json', CACHE_TTL), true);
    if (!is_array($wp)) {
        $wp = [];
        foreach ($sites as $s) {
            $path = rtrim((string) ($s['path'] ?? ''), '/');
            if ($path === '') continue;
            foreach (["$path/wp-content/debug.log", "$path/web/app/debug.log"] as $f) {   // plain, Bedrock
                $n = count(recent_errors($f, 262144, 'Fatal error|Parse error|Warning|Notice|Deprecated'));
                if ($n) $wp[$s['name']] = ($wp[$s['name']] ?? 0) + $n;
            }
        }
        cache_write('wp-errors.json', (string) json_encode($wp));
    }
    foreach ($wp as $name => $n) $out[$name] = ($out[$name] ?? 0) + (int) $n;
    return $out;
}

/** The last lines of a log, newest first. Reads only the tail of the file. */
function log_tail(string $file, int $lines = 120): array
{
    if (!is_file($file) || !is_readable($file)) return [];
    $fh = fopen($file, 'r');
    if (!$fh) return [];
    fseek($fh, max(0, filesize($file) - 131072));
    $tail = (string) stream_get_contents($fh);
    fclose($fh);
    $rows = array_values(array_filter(explode("\n", $tail), fn($l) => trim($l) !== ''));
    return array_reverse(array_slice($rows, -$lines));
}

function ago(int $ts): string
{
    $d = time() - $ts;
    return match (true) {
        $d < 3600   => max(1, intdiv($d, 60)) . 'm ago',
        $d < 86400  => intdiv($d, 3600) . 'h ago',
        $d < 604800 => intdiv($d, 86400) . 'd ago',
        default     => date('j M', $ts),
    };
}

function e(?string $v): string { return htmlspecialchars((string) $v, ENT_QUOTES); }

$HOME     = home_dir();
$tld      = setting('TLD', 'test');
$sitesDir = rtrim(setting('SITES_DIR', "$HOME/sites"), '/');
$cfgFile  = (getenv('XDG_CONFIG_HOME') ?: "$HOME/.config") . '/brew-dev-stack/config';
/** Shown with ~ for the home directory. */
$tilde    = fn(string $p): string => $HOME !== '' && str_starts_with($p, "$HOME/") ? '~' . substr($p, strlen($HOME)) : $p;
$all    = devstack('list');
$checks = devstack('doctor');
$groups = command_groups((string) devstack('help', false));
$tunnel = live_tunnel($BREW, $sitesDir);

// Your projects — not this stack's own tooling, and not directories with
// nothing servable in them.
$sites = array_values(array_filter(
    $all,
    fn($s) => is_array($s) && isset($s['name']) && ($s['type'] ?? '-') !== '-' && ($s['url'] ?? '') !== ''
        && !in_array($s['name'], STACK_SITES, true)
));
usort($sites, fn($a, $b) => ($b['modified'] ?? 0) <=> ($a['modified'] ?? 0));
$problems = array_values(array_filter($checks, fn($c) => ($c['status'] ?? 'pass') !== 'pass'));

$health   = site_health($sites, $tld, $BREW);
$phpvers  = php_versions($BREW);
// What nginx actually serves, then what the config asks for.
$defaultPhp = $phpvers['default'] ?? setting('PHP_VERSION', '8.3');
$services = services($BREW);
$logs = [
    'php'    => ['PHP errors',   "$BREW/var/log/php-error.log"],
    'nginx'  => ['nginx errors', "$BREW/var/log/nginx/$tld-error.log"],
    'access' => ['nginx access', "$BREW/var/log/nginx/$tld-access.log"],
    'fpm'    => ['php-fpm',      "$BREW/var/log/php-fpm-" . $defaultPhp . ".log"],
];
$logKey  = is_string($_GET['log'] ?? null) && isset($logs[$_GET['log']]) ? $_GET['log'] : 'php';
$logRows = log_tail($logs[$logKey][1]);
$siteErrs = site_errors($BREW, $sitesDir, $sites);
$mail     = mail_count();
$wk       = workers();
// A fault is no connection, a TLS failure or a server error. 401/403 are
// protection and 404 is often deliberate for an API root, so neither raises
// an alarm. A slow site or one that redirects off this machine is a warning;
// a site not checked yet is neither.
$broken = $slow = [];
$unknown = 0;
foreach ($sites as $s) {
    $r = $health[$s['name']] ?? null;
    if ($r === null) { $unknown++; continue; }
    if (in_array($r['state'], ['down', 'tls'], true) || ($r['state'] === 'http' && (int) $r['code'] >= 500)) $broken[] = $s;
    elseif (in_array($r['state'], ['slow', 'away'], true)) $slow[] = $s;
}

$name  = trim(explode(' ', config_value('ADMIN_NAME'))[0] ?? '');
$hour  = (int) date('G');
$greet = $hour < 5 ? 'Still up' : ($hour < 12 ? 'Good morning' : ($hour < 17 ? 'Good afternoon' : 'Good evening'));

$names = array_column($all, 'name');
$tools = [
    ['Mailpit',    "https://mailpit.$tld",
        $mail === null ? 'not running' : ($mail === 0 ? 'no messages' : $mail . ' message' . ($mail === 1 ? '' : 's')), true],
    ['Adminer',    "https://adminer.$tld",    'MySQL · Postgres · SQLite',  in_array('adminer', $names, true)],
    ['phpMyAdmin', "https://phpmyadmin.$tld", 'MySQL',                     in_array('phpmyadmin', $names, true)],
];

$layers = [
    ['DNS',      'dnsmasq',            "Answers *.$tld as 127.0.0.1", "$BREW/etc/dnsmasq.d/$tld-tld.conf"],
    ['Web',      'nginx',              'One vhost serves every site', "$BREW/etc/nginx/servers/local-dev.conf"],
    ['PHP',      'php-fpm',            'Per-version unix sockets',    "$BREW/etc/nginx/php-versions.map"],
    ['TLS',      'mkcert',             'One cert, one SAN per site',  "$BREW/etc/nginx/certs/local-$tld.pem"],
    ['Database', 'mysql, postgresql',  'Tuned for a laptop',          "$BREW/etc/my.cnf"],
    ['Mail',     'mailpit',            'sendmail_path is redirected', "$BREW/etc/php/*/conf.d/zz-mailpit.ini"],
    ['Tunnel',   'cloudflared',        'On demand, for webhooks',     "$BREW/etc/nginx/servers/zz-tunnel.conf"],
];

$notes = [
    ['Every directory under ' . $tilde($sitesDir) . ' is served',
     '<code>.' . e($tld) . '</code> resolves to 127.0.0.1 and one nginx vhost maps the hostname to the folder. The docroot is detected, not configured: <code>public/</code> when it holds an <code>index.php</code> or <code>index.html</code>, else <code>web/</code> when it holds an <code>index.php</code>, else the folder itself — so Laravel, Symfony, Bedrock and plain WordPress all work with no per-site config. Add a folder, run <code>devstack reload</code>.'],
    ['Health checks are gentle',
     'Every site shares a few php-fpm workers, so the Sites tab checks them ' . HEALTH_CONCURRENCY . ' at a time over https, oldest result first, for at most ' . (int) HEALTH_BUDGET . ' seconds per page load, and keeps each result for ' . HEALTH_TTL . ' seconds. A site with no answer in ' . HEALTH_TIMEOUT . ' seconds is shown as slow, one not reached yet as unknown — neither as down. A site that redirects outside <code>.' . e($tld) . '</code>, usually after importing a production database, is flagged.'],
    ['Certificates name every site',
     'A <code>*.' . e($tld) . '</code> wildcard' . " is rejected by OpenSSL and Apple's TLS stack — the same rule that blocks <code>*.com</code>. <code>openssl s_client</code> shows such a cert happily, then every browser refuses it. So each site gets its own SAN, which is why adding one needs a reload."],
    ['Nothing listens beyond localhost',
     'nginx, MySQL, Postgres, Redis and Mailpit all bind to 127.0.0.1. Local sites often run with no credentials, and binding to <code>*</code> would expose them to anyone on the same network.'],
    ['Mail never leaves the machine',
     "PHP's <code>sendmail_path</code> points at Mailpit, so every <code>mail()</code> call is captured — WordPress included, with no plugin. Without it, mail goes to the system MTA, which attempts real delivery."],
    ['PHP can differ per site',
     'nginx picks the php-fpm socket from a map keyed on the hostname, so versions run side by side. <code>devstack php 8.2 --site=legacy</code> pins one; the default serves the rest.'],
    ['Tunnels expose one site, briefly',
     'A Cloudflare quick tunnel — random address, no account, gone on ctrl-c. nginx rewrites the local hostname out of every response, so a WordPress site does not serve asset URLs the visitor cannot reach and your database is never touched.'],
    ['This page changes nothing',
     'Any page your browser loads can reach 127.0.0.1, so a panel that could delete a site would be reachable by a malicious page. Creating and removing sites stays in the terminal.'],
];
?>
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>devstack</title>
<style>
:root{--bg:#fbfbfa;--panel:#fff;--fg:#1a1a18;--dim:#82827a;--faint:#a8a89f;--line:#e7e7e2;--accent:#b8563f;--ok:#2f7d4f;--warn:#8a5d00;--fail:#b3261e;--hover:#f5f5f2;--code:#f2f2ee}
@media (prefers-color-scheme:dark){:root{--bg:#171716;--panel:#1f1f1e;--fg:#ededea;--dim:#8d8d84;--faint:#6b6b63;--line:#2e2e2b;--accent:#d97757;--ok:#5cbe83;--warn:#d9a441;--fail:#e5786d;--hover:#262624;--code:#252523}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--fg);font:15px/1.6 ui-sans-serif,-apple-system,system-ui,sans-serif}
.wrap{max-width:760px;margin:0 auto;padding:48px 22px 64px}
.hi{font-size:24px;font-weight:600;letter-spacing:-.02em;margin:0}
.status{display:flex;align-items:center;gap:9px;color:var(--dim);font-size:13.5px;margin-top:8px}
.status .dot{width:8px;height:8px;border-radius:50%;background:var(--ok);flex:none}
.status.bad .dot{background:var(--fail)}.status.warn .dot{background:var(--warn)}
.tabs{display:flex;gap:2px;margin:26px 0 18px;border-bottom:1px solid var(--line)}
.tab{padding:8px 14px;font-size:13.5px;color:var(--dim);cursor:pointer;border:0;background:none;
  font-family:inherit;border-bottom:2px solid transparent;margin-bottom:-1px}
.tab:hover{color:var(--fg)}
.tab[aria-selected=true]{color:var(--fg);border-bottom-color:var(--accent);font-weight:500}
.tab .n{color:var(--faint);font-size:12px;margin-left:5px}
.pane{display:none}.pane.on{display:block}
.alert{padding:12px 15px;border-radius:9px;font-size:13.5px;margin-bottom:14px;border:1px solid var(--line);background:var(--panel)}
.alert b{display:block;font-weight:600;margin-bottom:2px}
.alert.warn{border-color:color-mix(in srgb,var(--warn) 50%,var(--line))}
.alert.warn b{color:var(--warn)}
.alert.fail{border-color:color-mix(in srgb,var(--fail) 45%,var(--line))}
.alert.fail b{color:var(--fail)}
.alert span{color:var(--dim);display:block}
.alert a.turl{display:block;font-family:ui-monospace,Menlo,monospace;font-size:13px;color:var(--accent);
  text-decoration:none;margin:3px 0 5px;word-break:break-all}
.alert a.turl:hover{text-decoration:underline}
.tools{display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:9px}
.tool{padding:13px 15px;border:1px solid var(--line);border-radius:9px;background:var(--panel);text-decoration:none;color:inherit}
.tool:hover{border-color:var(--accent)}
.tool b{display:block;font-weight:600;font-size:14.5px}
.tool span{color:var(--dim);font-size:12.5px}
.tool.off{opacity:.38;pointer-events:none}
.card{border:1px solid var(--line);border-radius:9px;background:var(--panel);overflow:hidden;margin-top:9px}
.row{display:flex;align-items:center;gap:12px;padding:10px 15px;border-bottom:1px solid var(--line);text-decoration:none;color:inherit}
.row:last-child{border-bottom:0}.row:hover{background:var(--hover)}
.row .nm{font-weight:500;flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.row .ty{color:var(--dim);font-size:12.5px;flex:none}
.row .tm{color:var(--faint);font-size:12px;flex:none;width:62px;text-align:right}
input[type=search]{width:100%;padding:10px 14px;border:1px solid var(--line);border-radius:9px;background:var(--panel);color:var(--fg);font:inherit;font-size:14px}
input[type=search]:focus{outline:none;border-color:var(--accent)}
h3.sub{font-size:11.5px;text-transform:uppercase;letter-spacing:.07em;color:var(--faint);margin:22px 0 8px;font-weight:600}
h3.sub:first-child{margin-top:0}
.cmd{display:flex;gap:12px;padding:4px 15px;font-size:13.5px;align-items:baseline}
.cmd code{font-family:ui-monospace,Menlo,monospace;font-size:12.5px;background:var(--code);padding:2px 6px;border-radius:4px;white-space:nowrap;flex:none}
.cmd span{color:var(--dim);font-size:13px}
.grp{padding:12px 0;border-bottom:1px solid var(--line)}
.grp:last-child{border-bottom:0}
.grp h4{font-size:11px;color:var(--faint);margin:0 15px 7px;font-weight:600;letter-spacing:.05em;text-transform:uppercase}
table.arch{width:100%;border-collapse:collapse;font-size:13px}
table.arch td{padding:9px 15px;border-bottom:1px solid var(--line);vertical-align:top}
table.arch tr:last-child td{border-bottom:0}
table.arch td:first-child{font-weight:600;width:76px}
table.arch td:nth-child(2){color:var(--dim);white-space:nowrap;font-family:ui-monospace,Menlo,monospace;font-size:12px}
table.arch td:nth-child(3){color:var(--dim)}
table.arch td:last-child{color:var(--faint);font-family:ui-monospace,Menlo,monospace;font-size:11.5px;text-align:right;white-space:nowrap}
.note{padding:12px 15px;border-bottom:1px solid var(--line);font-size:13.5px;color:var(--dim)}
.note:last-child{border-bottom:0}
.note b{color:var(--fg);font-weight:600;display:block;margin-bottom:2px}
.note code,.alert code{font-family:ui-monospace,Menlo,monospace;font-size:12.5px;background:var(--code);padding:1px 5px;border-radius:4px;white-space:nowrap}
.brand{font-size:12px;letter-spacing:.14em;text-transform:uppercase;color:var(--faint);margin-bottom:14px}
.brand b{color:var(--accent);font-weight:700}
.st{font-family:ui-monospace,Menlo,monospace;font-size:11px;padding:1px 7px;border-radius:20px;flex:none;
  border:1px solid var(--line);color:var(--dim)}
.st.ok{color:var(--ok);border-color:color-mix(in srgb,var(--ok) 35%,var(--line))}
.st.warn{color:var(--warn);border-color:color-mix(in srgb,var(--warn) 40%,var(--line))}
.st.bad,.st.down{color:var(--fail);border-color:color-mix(in srgb,var(--fail) 40%,var(--line))}
.st.prot{color:var(--dim)}
.st.unk{color:var(--faint);border-style:dashed}
.lognav{display:flex;gap:7px;margin-bottom:10px;flex-wrap:wrap}
.logbtn{font-size:12.5px;padding:5px 12px;border:1px solid var(--line);border-radius:20px;
  color:var(--dim);text-decoration:none;background:var(--panel)}
.logbtn:hover{border-color:var(--accent);color:var(--fg)}
.logbtn.on{color:var(--accent);border-color:var(--accent);font-weight:500}
.logview{margin-top:9px;max-height:520px;overflow:auto;padding:8px 0}
.logline{font-family:ui-monospace,Menlo,monospace;font-size:11.5px;line-height:1.55;
  padding:1px 15px;color:var(--dim);white-space:pre-wrap;word-break:break-all}
.logline:hover{background:var(--hover);color:var(--fg)}
.logline.dim{color:var(--faint);padding:10px 15px}
.loghint{color:var(--faint);font-size:12px;margin:8px 2px}
.loghint code{font-family:ui-monospace,Menlo,monospace;background:var(--code);padding:1px 5px;border-radius:4px}
.foot{margin-top:40px;padding-top:16px;border-top:1px solid var(--line);color:var(--faint);font-size:12.5px}
.foot a{color:var(--dim);text-decoration:none}
.foot a:hover{color:var(--accent)}
.pill{font-size:11px;color:var(--dim);border:1px solid var(--line);border-radius:20px;padding:0 7px;flex:none}
.alert .err{font-family:ui-monospace,Menlo,monospace;font-size:11.5px;color:var(--dim);
  margin-top:3px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.alert a{color:var(--accent);text-decoration:none}
.hidden{display:none}
@media(max-width:620px){table.arch td:last-child{display:none}}
</style>
</head>
<body>
<div class="wrap">

  <div class="brand">Homebrew <b>DevStack</b></div>

  <h1 class="hi"><?= $greet ?><?= $name ? ', ' . e($name) : '' ?></h1>
  <?php if (!$problems): ?>
    <div class="status"><span class="dot"></span><?= count($sites) ?> sites on <code>.<?= e($tld) ?></code> · all checks passing</div>
  <?php else:
    $worst = in_array('fail', array_column($problems, 'status'), true) ? 'bad' : 'warn'; ?>
    <div class="status <?= $worst ?>"><span class="dot"></span><?= count($problems) ?> thing<?= count($problems) === 1 ? '' : 's' ?> need<?= count($problems) === 1 ? 's' : '' ?> attention</div>
  <?php endif; ?>

  <div class="tabs" role="tablist">
    <button class="tab" role="tab" data-p="overview" aria-selected="true">Overview</button>
    <button class="tab" role="tab" data-p="sites" aria-selected="false">Sites<span class="n"><?= count($sites) ?></span></button>
    <button class="tab" role="tab" data-p="commands" aria-selected="false">CLI commands</button>
    <button class="tab" role="tab" data-p="logs" aria-selected="false">Logs</button>
    <button class="tab" role="tab" data-p="reference" aria-selected="false">Reference</button>
  </div>

  <section class="pane on" id="overview">
    <?php foreach ($problems as $p): ?>
      <div class="alert <?= e($p['status'] === 'fail' ? 'fail' : 'warn') ?>">
        <b><?= $p['status'] === 'fail' ? 'Needs fixing' : 'Warning' ?></b><span><?= e($p['message']) ?></span>
      </div>
    <?php endforeach; ?>

    <?php foreach ([['fail', $broken, 'not responding properly'], ['warn', $slow, 'slow or sending visitors elsewhere']] as [$acls, $list, $what]):
      if (!$list) continue; ?>
      <div class="alert <?= $acls ?>">
        <b><?= count($list) ?> site<?= count($list) === 1 ? '' : 's' ?> <?= $what ?></b>
        <span><?php foreach ($list as $i => $b): [, $lbl, $tip] = health_label($health[$b['name']] ?? null); $href = safe_url($b['url']); ?>
          <?php if ($href): ?><a href="<?= e($href) ?>" title="<?= e($tip) ?>"><?= e($b['name']) ?></a><?php else: ?><?= e($b['name']) ?><?php endif; ?> <?= e($lbl) ?><?= $i === array_key_last($list) ? '' : ' · ' ?>
        <?php endforeach; ?></span>
      </div>
    <?php endforeach; ?>

    <?php if ($tunnel !== null): ?>
      <div class="alert warn">
        <b>A public tunnel is open<?= $tunnel['site'] ? ' — ' . e($tunnel['site']) : '' ?></b>
        <?php if ($turl = safe_url($tunnel['url'])): ?><a class="turl" href="<?= e($turl) ?>"><?= e($turl) ?></a>
        <?php elseif ($tunnel['url']): ?><code><?= e($tunnel['url']) ?></code><?php endif; ?>
        <span>Reachable by anyone with the address. ctrl-c in the terminal running <code>devstack tunnel</code> closes it.</span>
      </div>
    <?php endif; ?>

    <div class="tools">
      <?php foreach ($tools as [$n, $u, $note, $up]): ?>
        <a class="tool <?= $up && safe_url($u) ? '' : 'off' ?>" href="<?= e(safe_url($u) ?? '#') ?>"><b><?= e($n) ?></b><span><?= $up ? e($note) : 'not installed' ?></span></a>
      <?php endforeach; ?>
    </div>

    <h3 class="sub">Services</h3>
    <div class="card" style="margin-top:0">
      <?php foreach ($services as $svc): ?>
        <div class="row">
          <span class="nm"><?= e($svc['name']) ?></span>
          <span class="ty"><?= e($svc['port']) ?></span>
          <span class="st <?= $svc['running'] ? 'ok' : 'bad' ?>"><?= $svc['running'] ? 'running' : 'stopped' ?></span>
        </div>
      <?php endforeach; ?>
    </div>
  </section>

  <section class="pane" id="sites">
    <input type="search" id="q" placeholder="Search <?= count($sites) ?> sites…" autocomplete="off">
    <div class="card" id="list">
      <?php foreach ($sites as $s):
        [$cls, $lbl, $tip] = health_label($health[$s['name']] ?? null);
        $pv = $phpvers[$s['name']] ?? null;
        $href = safe_url($s['url']);
        $tag = $href ? 'a' : 'div'; ?>
        <<?= $tag ?> class="row"<?= $href ? ' href="' . e($href) . '"' : '' ?>>
          <span class="st <?= $cls ?>"<?= $tip !== '' ? ' title="' . e($tip) . '"' : '' ?>><?= e($lbl) ?></span>
          <span class="nm"><?= e($s['name']) ?></span>
          <?php if (!empty($siteErrs[$s['name']])): ?>
            <span class="st bad"><?= $siteErrs[$s['name']] ?> error<?= $siteErrs[$s['name']] === 1 ? '' : 's' ?></span>
          <?php endif; ?>
          <?php if ($pv): ?><span class="pill">php <?= e($pv) ?></span><?php endif; ?>
          <?php foreach ($wk[$s['name']] ?? [] as $w): ?><span class="pill"><?= e($w) ?></span><?php endforeach; ?>
          <span class="ty"><?= e($s['type']) ?></span>
          <span class="tm"><?= ago((int) ($s['modified'] ?? 0)) ?></span>
        </<?= $tag ?>>
      <?php endforeach; ?>
    </div>
    <?php if ($unknown): ?>
      <p class="loghint"><?= $unknown ?> site<?= $unknown === 1 ? '' : 's' ?> not checked yet — checks run <?= HEALTH_CONCURRENCY ?> at a time
        so they do not crowd out php-fpm; reload to check more.</p>
    <?php endif; ?>
  </section>

  <section class="pane" id="commands">
    <div class="alert" style="margin-bottom:12px">
      <b>This page is read-only</b>
      <span>Creating, changing and removing anything happens in the terminal — a page any
      browser can reach must not be able to delete a site. These are the commands.</span>
    </div>

    <h3 class="sub">Current defaults</h3>
    <div class="card" style="margin-top:0;margin-bottom:16px">
      <div class="cmd" style="padding-top:10px"><code>SITES_DIR</code><span><?= e($tilde($sitesDir)) ?></span></div>
      <div class="cmd"><code>TLD</code><span>.<?= e($tld) ?></span></div>
      <div class="cmd"><code>PHP</code><span><?= e($defaultPhp) ?> (per-site pins override)</span></div>
      <div class="cmd"><code>--type</code><span>wordpress, when not given to <code>new</code></span></div>
      <div class="cmd" style="padding-bottom:10px"><code>config</code><span><?= e($tilde($cfgFile)) ?> — environment variables override</span></div>
    </div>

    <h3 class="sub">Commands</h3>
    <div class="card" style="margin-top:0">
      <?php foreach ($groups as $g => $cmds): ?>
        <div class="grp"><h4><?= e($g) ?></h4>
          <?php foreach ($cmds as [$cmd, $desc]): ?>
            <div class="cmd"><code><?= e($cmd) ?></code><span><?= e($desc) ?></span></div>
          <?php endforeach; ?>
        </div>
      <?php endforeach; ?>
    </div>
  </section>

  <section class="pane" id="logs">
    <div class="lognav">
      <?php foreach ($logs as $k => [$label, $file]): ?>
        <a class="logbtn <?= $k === $logKey ? 'on' : '' ?>" href="?log=<?= e($k) ?>#logs"><?= e($label) ?></a>
      <?php endforeach; ?>
    </div>
    <input type="search" id="lq" placeholder="Filter lines — try a site name…" autocomplete="off">
    <div class="card logview" id="logview">
      <?php if (!$logRows): ?>
        <div class="logline dim">— log is empty —</div>
      <?php else: foreach ($logRows as $l): ?>
        <div class="logline"><?= e($l) ?></div>
      <?php endforeach; endif; ?>
    </div>
    <p class="loghint">Newest first, last <?= count($logRows) ?> lines · read-only ·
      follow live with <code>devstack logs <?= e($logKey) ?></code></p>
  </section>

  <section class="pane" id="reference">
    <h3 class="sub">Architecture</h3>
    <div class="card" style="margin-top:0">
      <table class="arch">
        <?php foreach ($layers as [$l, $pkg, $what, $path]): ?>
          <tr><td><?= e($l) ?></td><td><?= e($pkg) ?></td><td><?= e($what) ?></td><td><?= e($path) ?></td></tr>
        <?php endforeach; ?>
      </table>
    </div>
    <h3 class="sub">Design decisions</h3>
    <div class="card" style="margin-top:0">
      <?php foreach ($notes as [$t, $body]): ?>
        <div class="note"><b><?= e($t) ?></b><?= $body ?></div>
      <?php endforeach; ?>
    </div>
  </section>

  <div class="foot">
    Made with <span title="freshly brewed">☕</span> on macOS ·
    <a href="https://github.com/deshabhishek007/brew-dev-stack">GitHub</a> ·
    feature ideas &amp; feedback → <a href="https://x.com/fitehal">@fitehal</a>
  </div>
</div>

<script>
const tabs = [...document.querySelectorAll('.tab')];
function show(id) {
  tabs.forEach(t => t.setAttribute('aria-selected', String(t.dataset.p === id)));
  document.querySelectorAll('.pane').forEach(p => p.classList.toggle('on', p.id === id));
  history.replaceState(null, '', location.search + '#' + id);
}
tabs.forEach(t => t.addEventListener('click', () => show(t.dataset.p)));
if (location.hash) show(location.hash.slice(1));

const lq = document.getElementById('lq'), lls = [...document.querySelectorAll('#logview .logline')];
lq?.addEventListener('input', () => {
  const t = lq.value.trim().toLowerCase();
  lls.forEach(l => l.classList.toggle('hidden', t && !l.textContent.toLowerCase().includes(t)));
});

const q = document.getElementById('q'), rows = [...document.querySelectorAll('#list .row')];
q.addEventListener('input', () => {
  const t = q.value.trim().toLowerCase();
  rows.forEach(r => r.classList.toggle('hidden', !r.textContent.toLowerCase().includes(t)));
});
</script>
</body>
</html>
