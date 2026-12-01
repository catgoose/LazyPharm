#!/usr/bin/env bash
# Upload the exact GitHub release ZIP, not a separately packaged source tree.
# API: https://support.curseforge.com/support/solutions/articles/9000197321
set -euo pipefail

: "${GH_REPO:?Set GH_REPO to the public addon repository.}"
: "${RELEASE_TAG:?Set RELEASE_TAG to a published version tag.}"
: "${CURSEFORGE_API_TOKEN:?Add the CURSEFORGE_API_TOKEN Actions secret.}"
: "${CURSEFORGE_PROJECT_ID:?Add the CURSEFORGE_PROJECT_ID Actions variable.}"
: "${CURSEFORGE_GAME_VERSION_IDS:?Add the CURSEFORGE_GAME_VERSION_IDS Actions variable.}"

if [[ ! "$CURSEFORGE_PROJECT_ID" =~ ^[1-9][0-9]*$ ||
      ! "$CURSEFORGE_GAME_VERSION_IDS" =~ ^[1-9][0-9]*(,[1-9][0-9]*)*$ ||
      ! "$RELEASE_TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
  echo 'Invalid project ID, comma-separated game version IDs, or version tag.' >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

gh release view "$RELEASE_TAG" --repo "$GH_REPO" \
  --json tagName,isDraft,assets,body > "$work/release.json"
jq -e --arg tag "$RELEASE_TAG" \
  '.tagName == $tag and .isDraft == false' "$work/release.json" >/dev/null
tag_commit="$(gh api "repos/$GH_REPO/commits/$RELEASE_TAG" --jq .sha)"
if [[ -n "${BUILD_COMMIT:-}" && "$tag_commit" != "$BUILD_COMMIT" ]]; then
  echo 'The release tag does not match the tested build commit.' >&2
  exit 1
fi

gh release download "$RELEASE_TAG" --repo "$GH_REPO" \
  --pattern LazyPharm.zip --dir "$work"
expected="$(jq -er '.assets[] | select(.name == "LazyPharm.zip") | .digest | select(startswith("sha256:"))' "$work/release.json")"
actual="sha256:$(sha256sum "$work/LazyPharm.zip" | cut -d ' ' -f 1)"
if [[ "$actual" != "$expected" ]]; then
  echo 'The downloaded addon ZIP does not match the GitHub release digest.' >&2
  exit 1
fi
unzip -tq "$work/LazyPharm.zip" >/dev/null

case "${RELEASE_TAG,,}" in
  *alpha*) release_type=alpha ;;
  *-*) release_type=beta ;;
  *) release_type=release ;;
esac
jq --arg name "LazyPharm $RELEASE_TAG" --arg type "$release_type" \
  --arg ids "$CURSEFORGE_GAME_VERSION_IDS" \
  '{displayName: $name, releaseType: $type, changelog: (.body // ""),
    changelogType: "markdown", gameVersions: ($ids | split(",") | map(tonumber))}' \
  "$work/release.json" > "$work/metadata.json"

# Do not retry the POST automatically: a timeout can occur after acceptance.
curl --fail-with-body --silent --show-error --connect-timeout 15 --max-time 120 \
  --header "X-Api-Token: $CURSEFORGE_API_TOKEN" \
  --form "metadata=<$work/metadata.json" --form "file=@$work/LazyPharm.zip" \
  --output "$work/response.json" \
  "https://wow.curseforge.com/api/projects/$CURSEFORGE_PROJECT_ID/upload-file"
file_id="$(jq -er '.id | select(type == "number" and . > 0 and floor == .)' "$work/response.json")"
echo "CurseForge accepted LazyPharm $RELEASE_TAG as file $file_id."
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  echo "CurseForge accepted **LazyPharm $RELEASE_TAG**, project $CURSEFORGE_PROJECT_ID, file **$file_id**. Publication follows CurseForge processing/review." >> "$GITHUB_STEP_SUMMARY"
fi
