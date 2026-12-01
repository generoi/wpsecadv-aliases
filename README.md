# wpsecadv-aliases

A static Composer repository that re-serves [wpsecadv](https://github.com/typisttech/wpsecadv)
security advisories under package names wpsecadv can't match.

wpsecadv matches a package by its project name against Wordfence slugs.
Some premium plugins have no slug of their own in Wordfence: Polylang Pro
issues are filed under `polylang`, so `generoi/polylang-pro` gets no
advisories. This repository copies the advisories of the slug that covers
them to our package name.

Published at https://generoi.github.io/wpsecadv-aliases/, rebuilt twice a
day (after wpsecadv syncs) and on every push.

## When it applies

Check whenever a site requires a premium plugin through our own mirror
(`generoi/<plugin>-pro`, `generoi/<plugin>-premium`, a renamed plugin
directory) instead of a `wp-plugin/*` package:

1. Ask wpsecadv for it:
   `curl -s -o /dev/null -w '%{http_code}' https://repo-wpsecadv.typist.tech/p2/generoi/<package>.json`.
   A 200 means Wordfence tracks the slug itself and nothing is needed here.
2. On a 404, find the free plugin it's built on and check whether it ships
   that code at the same version numbers (see "Adding an alias"). If it does,
   alias it. If the versions differ, an alias would match the wrong ranges:
   leave it out.
3. Make sure the mirror is locked to a **tagged version**. A site that
   requires `dev-master` locks no version, and no advisory range can ever
   match it, aliased or not. Tag the mirror at its plugin version and change
   the constraint to `^<major>.<minor>`.

## Use

The shared `vulnerability-scan.yml` in `generoi/github-actions` already adds
this repository for every nightly scan. To run the same audit by hand, add it
next to wpsecadv:

```sh
composer config -g repositories.wpsecadv-aliases composer https://generoi.github.io/wpsecadv-aliases --no-interaction
```

`packages.json` lists only the aliased and changelog-watched mirrors in
`available-packages`, so Composer asks this repository about nothing else.

## Changelog advisories

Some premium plugins have no advisory source at all: no Wordfence slug of
their own and no free plugin to alias. The build finds them by itself: every
non-archived repo in the org whose `build.yml` uses
`github-action-update-plugins` is a mirror, its `composer.json` gives the
package name, and mirrors that wpsecadv already answers or that are in
`aliases.json` are skipped. A new mirror is picked up on the next build.

For each remaining mirror the build reads its GitHub releases (the update job
copies the vendor's changelog into the release notes). A release whose notes
mention a security fix ("security", "XSS", "CSRF", "vulnerab", Finnish
"tietoturva", …) becomes an advisory:

- `advisoryId`: `GENERO-CHANGELOG/<mirror>/<version>`
- `affectedVersions`: `<<version>`
- `title`: the package, the version and the first matching changelog line
- `link`: the mirror's GitHub release
- `severity` and `cve`: `null`, since the changelog says neither

This only catches fixes the vendor labels. A blank or vague changelog gives
nothing, so it narrows the gap rather than closing it.

A release that matches but isn't a security fix goes in
`changelog-ignore.json`, e.g. `{"generoi/example-pro": ["2.1.0"]}`. That file
holds exceptions only; there is no list of mirrors to maintain.

The mirrors are private, so the build needs `GH_TOKEN` with read access to
them: in CI a `genero-watchdog-bot` token, locally your own `gh` login.

## Adding an alias

Add `"<our package>": "<wpsecadv package>"` to `aliases.json`.

Only alias when the premium plugin ships the free plugin's code at the same
version numbers, so the free plugin's affected ranges apply as is. Issues in
premium-only code are not covered by any alias.

Current aliases and why each is safe:

- `generoi/polylang-pro` → `wp-plugin/polylang`: `polylang.php` loads the
  bundled `wpsyntex/polylang`, and both report the same version.
- `generoi/enhanced-media-library-pro` → `wp-plugin/enhanced-media-library`:
  PRO is the free plugin's tree at the same `EML_VERSION` plus a `pro/`
  directory; everything outside `pro/` is byte-identical (checked at 2.8.8).
- `generoi/custom-facebook-feed-pro` → `wp-plugin/custom-facebook-feed`: the
  weakest of these. Pro has its own codebase at the free plugin's version
  numbers (`CFFVER`), with extra releases of its own. Smash Balloon ports
  security fixes to both at the same version (CVE-2026-125033: vulnerable in
  both at 4.15.1, fixed in both at 4.16.0), so free ranges have held so far,
  but a Pro release missing from wordpress.org can fall outside them.
- `generoi/custom-twitter-feeds-pro` → `wp-plugin/custom-twitter-feeds`: same
  Smash Balloon pattern and the same caveat as Custom Facebook Feed. The
  unauthenticated stored XSS reported for free `<=2.11.1` is fixed at 2.12.0 in
  both (Pro's 2.12.0 notes: "Plugin security hardening"); Pro has extra
  releases such as 2.12.1.

Not aliased: `generoi/wpdev-booking`. Up to 10.x it was Booking Calendar
Business, the free plugin's code at the same version. Since 12.0 the paid
edition is an add-on with its own version numbers, installed next to the free
`wp-plugin/booking`, which wpsecadv already checks.

An alias makes the nightly scan see advisories it couldn't before, so expect
the affected sites' next scan to go red.

## Build locally

```sh
./build.sh _site http://127.0.0.1:8000
```
