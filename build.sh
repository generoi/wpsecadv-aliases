#!/usr/bin/env bash
# Build a static Composer repository that re-serves wpsecadv advisories under
# our own package names, as listed in aliases.json.
#
# Usage: build.sh <out-dir> <base-url>
set -euo pipefail

out=$1
base_url=${2%/}
source_url=${WPSECADV_URL:-https://repo-wpsecadv.typist.tech}
here=$(cd "$(dirname "$0")" && pwd)

rm -rf "$out"
mkdir -p "$out/p2"

while IFS=$'\t' read -r package source; do
  mkdir -p "$out/p2/$(dirname "$package")"
  tmp=$(mktemp)
  code=$(curl -sS -o "$tmp" -w '%{http_code}' "$source_url/p2/$source.json")
  case "$code" in
    200)
      # Fail rather than publish something Composer can't read.
      jq -e '."security-advisories" | type == "array"' "$tmp" > /dev/null
      jq -c '{packages: [], "security-advisories": ."security-advisories"}' "$tmp" > "$out/p2/$package.json"
      ;;
    404)
      # wpsecadv has no advisories for the source slug (yet).
      echo '{"packages":[],"security-advisories":[]}' > "$out/p2/$package.json"
      ;;
    *)
      echo "::error::$source_url/p2/$source.json returned HTTP $code" >&2
      exit 1
      ;;
  esac
  rm -f "$tmp"
  printf '%s <- %s: %s advisories\n' "$package" "$source" \
    "$(jq '."security-advisories" | length' "$out/p2/$package.json")"
done < <(jq -r 'to_entries[] | [.key, .value] | @tsv' "$here/aliases.json")

# Changelog advisories, for mirrors no advisory source covers (changelog.json).
# Each mirror's update job copies the vendor's changelog into the GitHub release
# notes. A release whose notes mention a security fix becomes an advisory for
# every older version, so a lock below it shows up in the nightly scan.
# Versions listed against a package in changelog.json are false positives to skip.
#
# The mirrors are private: this needs GH_TOKEN with read access to them. Fail
# rather than publish an empty file, which would read as "no known issues".
security_re='security|tietoturva|xss|cross[- ]site|csrf|sql injection|vulnerab|cve-[0-9]'

while IFS=$'\t' read -r package ignored; do
  repo=$package
  slug=${package#*/}
  file="$out/p2/$package.json"
  mkdir -p "$(dirname "$file")"

  releases=$(gh api --paginate "repos/$repo/releases?per_page=100" \
    --jq '.[] | {tag: .tag_name, published: .published_at, url: .html_url, body: (.body // "")}') || {
    echo "::error::could not read the releases of $repo" >&2
    exit 1
  }

  advisories=$(printf '%s\n' "$releases" | jq -s -c \
    --arg pkg "$package" --arg slug "$slug" --arg re "$security_re" --argjson ignored "$ignored" '
    [ .[]
      | select(.tag as $t | $ignored | index($t) | not)
      | . as $r
      | [ .body | split("\n")[] | gsub("^[\\s*\\\\-]+|[\\s\\\\]+$"; "") | select(test($re; "i")) ] as $lines
      | select($lines | length > 0)
      | {
          advisoryId: "GENERO-CHANGELOG/\($slug)/\($r.tag)",
          packageName: $pkg,
          title: "\($pkg) < \($r.tag): security fix in the vendor changelog: \($lines[0] | .[0:200])",
          reportedAt: ($r.published | sub("T"; " ") | sub("Z$"; "")),
          sources: [{name: "Vendor changelog", remoteId: "\($slug)@\($r.tag)"}],
          link: $r.url,
          cve: null,
          affectedVersions: "<\($r.tag)",
          severity: null
        }
    ]')

  if [ -f "$file" ]; then
    jq -c --argjson add "$advisories" '."security-advisories" += $add' "$file" > "$file.tmp"
    mv "$file.tmp" "$file"
  else
    jq -n -c --argjson add "$advisories" '{packages: [], "security-advisories": $add}' > "$file"
  fi
  printf '%s <- vendor changelog: %s advisories\n' "$package" "$(jq 'length' <<< "$advisories")"
done < <(jq -r 'to_entries[] | [.key, (.value | tojson)] | @tsv' "$here/changelog.json")

# metadata-url must be absolute: Composer resolves a leading "/" against the
# host, which would drop the GitHub Pages project path.
jq -n \
  --arg url "$base_url/p2/%package%.json" \
  --slurpfile aliases "$here/aliases.json" \
  --slurpfile changelog "$here/changelog.json" \
  '{
    "metadata-url": $url,
    "available-packages": (($aliases[0] | keys) + ($changelog[0] | keys) | unique),
    "security-advisories": {metadata: true}
  }' > "$out/packages.json"
