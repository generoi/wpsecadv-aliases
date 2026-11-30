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

# Changelog advisories, for plugin mirrors that no advisory source covers.
# Each mirror's update job copies the vendor's changelog into the GitHub release
# notes. A release whose notes mention a security fix becomes an advisory for
# every older version, so a lock below it shows up in the nightly scan.
#
# The mirrors are found, not listed: every repo in the org whose build.yml uses
# github-action-update-plugins. Those wpsecadv already covers, or that are in
# aliases.json, are skipped. changelog-ignore.json holds false positives only.
#
# The mirrors are private: this needs GH_TOKEN with read access to them. Fail
# rather than publish an empty file, which would read as "no known issues".
org=${ORG:-generoi}
security_re='security|tietoturva|xss|cross[- ]site|csrf|sql injection|vulnerab|cve-[0-9]'
watched=$(mktemp)
err=$(mktemp)

# Prints a file's content, nothing on a 404, and exits the build on any other error.
read_file() {
  local body
  if ! body=$(gh api "repos/$1/contents/$2" --jq .content 2> "$err"); then
    grep -q 'HTTP 404' "$err" && return 0
    echo "::error::could not read $2 in $1: $(cat "$err")" >&2
    exit 1
  fi
  base64 -d <<< "$body"
}

repos=$(gh api --paginate "orgs/$org/repos?per_page=100&type=all" \
  --jq '.[] | select(.archived | not) | .full_name' | sort)

for repo in $repos; do
  # Assigned first so a read error stops the build (set -e) instead of
  # vanishing inside a pipeline.
  workflow=$(read_file "$repo" .github/workflows/build.yml)
  grep -q 'github-action-update-plugins' <<< "$workflow" || continue

  composer=$(read_file "$repo" composer.json)
  package=$(jq -r '.name // empty' <<< "$composer")
  [ -z "$package" ] && continue
  slug=${package#*/}
  jq -e --arg p "$package" 'has($p)' "$here/aliases.json" > /dev/null && continue

  code=$(curl -sS -o /dev/null -w '%{http_code}' "$source_url/p2/$package.json")
  case "$code" in
    200) continue ;;
    404) ;;
    *)
      echo "::error::$source_url/p2/$package.json returned HTTP $code" >&2
      exit 1
      ;;
  esac

  ignored=$(jq -c --arg p "$package" '.[$p] // []' "$here/changelog-ignore.json")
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

  jq -n -c --argjson add "$advisories" '{packages: [], "security-advisories": $add}' > "$file"
  printf '%s\n' "$package" >> "$watched"
  printf '%s <- vendor changelog: %s advisories\n' "$package" "$(jq 'length' <<< "$advisories")"
done

# metadata-url must be absolute: Composer resolves a leading "/" against the
# host, which would drop the GitHub Pages project path.
jq -n \
  --arg url "$base_url/p2/%package%.json" \
  --slurpfile aliases "$here/aliases.json" \
  --rawfile watched "$watched" \
  '{
    "metadata-url": $url,
    "available-packages": (($aliases[0] | keys) + ($watched | split("\n") | map(select(length > 0))) | unique),
    "security-advisories": {metadata: true}
  }' > "$out/packages.json"
