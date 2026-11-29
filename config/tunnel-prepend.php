<?php
/**
 * brew-dev-stack — loaded by nginx (auto_prepend_file) only for requests that
 * arrive through `devstack tunnel`; never for the normal *.test vhost.
 *
 * nginx's sub_filter can only rewrite literal strings in a response body. It
 * misses JSON-escaped URLs (wp_localize_script, the REST API root), redirect
 * headers, and — worst — it rewrites form values too, so saving a settings
 * page during a demo stored the temporary trycloudflare.com address in the
 * database, breaking the local site once the tunnel closed.
 *
 * So, for PHP responses:
 *   in   the public hostname is mapped back to the local one in everything
 *        the browser submits ($_GET, $_POST, $_REQUEST, and the raw body that
 *        WordPress's REST server reads via $HTTP_RAW_POST_DATA);
 *   out  the local hostname is mapped to the public one in the body (plain,
 *        JSON-escaped and URL-encoded) and in Location / Link / Refresh.
 *
 * Not covered: frameworks that read php://input directly (Laravel's JSON
 * requests) still receive the public hostname in a JSON body.
 */
(static function (): void {
    $local  = (string) ($_SERVER['DEVSTACK_LOCAL_HOST'] ?? '');
    $public = (string) ($_SERVER['HTTP_HOST'] ?? '');
    if ($local === '' || $local === 'placeholder.invalid' || $public === '' || strcasecmp($local, $public) === 0) {
        return;
    }

    // Strangers read this response: no stack traces, paths or argument values.
    // ini_set lasts one request, so the local vhost keeps showing errors. An
    // app that turns display back on (WP_DEBUG_DISPLAY, APP_DEBUG) wins —
    // `devstack tunnel` warns about those.
    ini_set('display_errors', '0');
    ini_set('display_startup_errors', '0');

    $forms =static function (string $from, string $to): array {
        return [
            ["https://$from", "http://$from", "https:\\/\\/$from", "http:\\/\\/$from",
             'https%3A%2F%2F' . $from, 'http%3A%2F%2F' . $from, "//$from"],
            ["https://$to", "https://$to", "https:\\/\\/$to", "https:\\/\\/$to",
             'https%3A%2F%2F' . $to, 'https%3A%2F%2F' . $to, "//$to"],
        ];
    };

    // In: public → local. Local sites are https (devstack new sets siteurl so).
    [$inFrom, $inTo] = $forms($public, $local);
    $in = static function ($v) use (&$in, $inFrom, $inTo) {
        if (is_array($v)) {
            return array_map($in, $v);
        }
        return is_string($v) ? str_replace($inFrom, $inTo, $v) : $v;
    };
    $_GET     = $in($_GET);
    $_POST    = $in($_POST);
    $_REQUEST = $in($_REQUEST);
    $raw = @file_get_contents('php://input');
    if (is_string($raw) && $raw !== '') {
        $GLOBALS['HTTP_RAW_POST_DATA'] = $in($raw);
    }

    // Out: local → public (the tunnel is https at Cloudflare's edge).
    [$outFrom, $outTo] = $forms($local, $public);
    $out = static fn (string $s): string => str_replace($outFrom, $outTo, $s);

    ob_start(static fn (string $buffer): string => $out($buffer));

    header_register_callback(static function () use ($out): void {
        // Collect per name first: header(..., true) replaces every header of
        // that name, so rewriting several Link headers one by one would keep
        // only the last.
        $rewrite = [];
        foreach (headers_list() as $h) {
            [$name, $value] = array_pad(explode(':', $h, 2), 2, '');
            $key = strtolower(trim($name));
            if (in_array($key, ['location', 'link', 'refresh', 'content-location'], true)) {
                $rewrite[$key][] = trim($name) . ':' . $out($value);
            }
        }
        foreach ($rewrite as $key => $lines) {
            header_remove($key);
            foreach ($lines as $line) {
                header($line, false);
            }
        }
    });
})();
