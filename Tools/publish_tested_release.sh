#!/bin/bash
# One explicit release dispatch. Consume the accepted, exact inner ZIPs
# from a successful main Verify run; never rebuild or replace them.
set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$GITHUB_EVENT_NAME" == workflow_dispatch && "$GITHUB_REF" == refs/heads/main ]] || exit 2
[[ "$CANDIDATE_RUN" =~ ^[1-9][0-9]*$ ]] || exit 2
gh api "repos/$GITHUB_REPOSITORY/actions/runs/$CANDIDATE_RUN" | jq -e \
  --arg revision "$GITHUB_SHA" --arg repository "$GITHUB_REPOSITORY" \
  '.head_sha == $revision and .head_branch == "main" and
   .repository.full_name == $repository and
   (.path | split("@")[0]) == ".github/workflows/build2-macos.yml" and
   (.event == "push" or .event == "workflow_dispatch") and
   .status == "completed" and .conclusion == "success"' >/dev/null

# A Core release must have passed the whole supported old-Pack compatibility
# corpus, not only a representative UI check or a version-only App build.
# Bind that evidence to the very same accepted run and source revision.
if [[ "$RELEASE_TARGET" == core || "$RELEASE_TARGET" == all ]]; then
  compatibility="$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$CANDIDATE_RUN/jobs?filter=latest&per_page=100" \
    --paginate --jq '.jobs[] | select(.name == "compatibility (all)") | [.head_sha, .status, .conclusion] | @tsv')"
  [[ "$compatibility" == "$GITHUB_SHA"$'\t'completed$'\t'success ]] || {
    echo "Core release requires a successful compatibility (all) job on the exact candidate run. Verify main (core-release)." >&2
    exit 2
  }

  # A Pack may have been independently published after the previous corpus
  # update. Check all public stable releases only at actual Core publication;
  # the exact candidate SHA must already have tested the current newest tag
  # of every Pack, while retaining any supported historical pins.
  released_tags="$(gh api "repos/$GITHUB_REPOSITORY/releases?per_page=100" --paginate \
    --jq '.[] | select(.draft == false and .prerelease == false) | .tag_name')"
  latest="$(jq -Rn '
    [inputs | . as $tag |
      capture("^pack-(?<id>[a-z][a-z0-9_]{0,63})-v(?<version>(?:0|[1-9][0-9]{0,8})(?:\\.(?:0|[1-9][0-9]{0,8})){2})$") |
      {id, tag: $tag, version: (.version | split(".") | map(tonumber))}]
    | group_by(.id) | map(max_by(.version).tag)
  ' <<< "$released_tags")"
  missing="$(jq -r --argjson latest "$latest" '$latest - [.releases[].tag] | .[]' \
    tests/fixtures/pack_compatibility/releases.json)"
  if [[ -n "$missing" ]]; then
    printf 'Core release compatibility corpus is missing newest stable Pack tags:\n%s\nRefresh the verified pins and rerun Verify (core-release).\n' "$missing" >&2
    exit 2
  fi
fi

if [[ "$RELEASE_TARGET" == pack || "$RELEASE_TARGET" == all ]]; then
  # Only Core releases are repository Latest. A Pack's accepted candidate
  # must have been admitted by the currently shipped Core, not an older pin.
  core_pin=tests/fixtures/core_compatibility/release.json
  pinned_core="$(jq -er '.tag' "$core_pin")"
  if ! latest_core="$(gh api "repos/$GITHUB_REPOSITORY/releases/latest" | jq -er '
      select(.draft == false and .prerelease == false) | .tag_name | strings |
      select(test("^v[0-9]+\\.[0-9]+\\.[0-9]+(?:\\+b[1-9][0-9]*)?$"))
    ')" || [[ "$latest_core" != "$pinned_core" ]]; then
    printf 'Pack publication requires its Core pin (%s) to match the currently shipped stable Core release. Refresh the pin and rerun candidate verification.\n' "$pinned_core" >&2
    exit 2
  fi
fi

if [[ "$RELEASE_TARGET" != core ]]; then
  bash Tools/ci_prerequisites/lua52.sh
  # GITHUB_ENV applies only to subsequent workflow steps; this verifier
  # runs in the same shell as setup and needs the actual binary now.
  export MGT_LUA52="${MGT_PREREQUISITES_CACHE_DIR:-$RUNNER_TEMP/ci-prerequisites}/lua-5.2.4/src/lua"
fi

verifier="$(mktemp "$RUNNER_TEMP/mgt-build-tool.XXXXXXXX")"
trap 'rm -f "$verifier"' EXIT
bash Tools/BuildSupport/compile.sh "$verifier"
export MGT_BUILD_ROOT="$PWD"
root="$RUNNER_TEMP/tested-release"
mkdir -p "$root/core" "$root/packs" "$root/extracted"
all_packs=()
for manifest in Modules/*/module.json; do
  all_packs+=("$(jq -er '.id' "$manifest")")
done
case "$RELEASE_TARGET" in
  core) [[ -z "$PACK_ID" ]] || exit 2; products=(core) ;;
  pack) [[ "$PACK_ID" =~ ^[a-z][a-z0-9_]*$ ]] && [[ -f "Modules/$PACK_ID/module.json" ]] || exit 2; products=("$PACK_ID") ;;
  all) [[ -z "$PACK_ID" ]] || exit 2; products=("${all_packs[@]}" core) ;;
  *) exit 2 ;;
esac
# A first Core-only dispatch is recovery from the initial cohort, not
# a later independent App update. Require the recorded cohort digests.
first_core=false
if [[ "$RELEASE_TARGET" == core ]]; then
  previous="$(git tag -l 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname | head -n 1)"
  if [[ -n "$previous" ]] && [[ "$(git show "$previous:app.json" | jq '.modules | length')" -gt 0 ]]; then
    first_core=true
  fi
fi
digest_products=("${products[@]}")
if [[ "$first_core" == true ]]; then digest_products=("${all_packs[@]}" core); fi
requested="$(printf '%s\n' "${digest_products[@]}" | jq -R . | jq -s 'sort')"
jq -e --argjson requested "$requested" \
  'type == "object" and (keys == $requested) and all(.[]; type == "string" and test("^[0-9a-f]{64}$"))' \
  <<< "$TESTED_SHA256" >/dev/null

if [[ "$RELEASE_TARGET" != pack ]]; then
  gh run download "$CANDIDATE_RUN" --repo "$GITHUB_REPOSITORY" \
    --name "MacGamingTrainer-$GITHUB_SHA" --dir "$root/core"
fi
if [[ "$RELEASE_TARGET" != core ]]; then
  # The successful run already binds the exact source SHA. A single batch
  # retains the original artifact name; larger plans identify each bounded
  # batch by its Pack IDs. Query only live artifacts on that accepted run.
  pack_prefix="MGT-pack-candidates-$GITHUB_SHA"
  pack_artifacts="$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$CANDIDATE_RUN/artifacts?per_page=100" \
    --paginate --jq '.artifacts[] | select(.expired == false) | .name')"
fi

pack_artifact() {
  local product="$1" name suffix match="" legacy=0 batches=0 matches=0
  while IFS= read -r name; do
    case "$name" in
      "$pack_prefix")
        legacy=$((legacy + 1))
        ;;
      "$pack_prefix-"*)
        batches=$((batches + 1))
        suffix="${name#"$pack_prefix-"}"
        [[ "$suffix" =~ ^[a-z][a-z0-9_]*(\+[a-z][a-z0-9_]*)*$ ]] || return 2
        if [[ "+$suffix+" == *"+$product+"* ]]; then
          match="$name"
          matches=$((matches + 1))
        fi
        ;;
    esac
  done <<< "$pack_artifacts"
  if [[ "$legacy" -gt 0 ]]; then
    [[ "$legacy" -eq 1 && "$batches" -eq 0 ]] || return 2
    match="$pack_prefix"
  else
    [[ "$matches" -eq 1 ]] || return 2
  fi
  printf '%s\n' "$match"
}

# Preflight the entire chosen cohort before claiming any tag. The
# existing archive verifier checks the fresh extraction; do NOT
# pass --archive here (that would create a different ZIP).
archives=()
digests=()
for product in "${products[@]}"; do
  digest="$(jq -er --arg id "$product" '.[$id]' <<< "$TESTED_SHA256")"
  if [[ "$product" == core ]]; then
    target=(core)
    plan="$("$verifier" plan-independent-release "${target[@]}")"
    version="$(jq -er '.version' <<< "$plan")"
    build="$(jq -er '.build' <<< "$plan")"
    short="$(jq -er '.shortRevision' <<< "$plan")"
    archive="$root/core/MacGamingTrainer-Core-$version-b$build-$short.zip"
    mv "$root/core/MacGamingTrainer.zip" "$archive"
    printf '%s  %s\n' "$digest" "$(basename "$archive")" > "$archive.sha256"
  else
    target=(pack "$product")
    plan="$("$verifier" plan-independent-release "${target[@]}")"
    version="$(jq -er '.version' <<< "$plan")"
    short="$(jq -er '.shortRevision' <<< "$plan")"
    archive="$root/packs/MacGamingTrainer-$product-$version-$short.zip"
    # Download each selected batch once. Never overwrite an inner ZIP
    # from another artifact; copy only this product's exact expected name.
    artifact="$(pack_artifact "$product")"
    downloaded="$root/downloaded-packs/$artifact"
    if [[ ! -d "$downloaded" ]]; then
      mkdir -p "$downloaded"
      gh run download "$CANDIDATE_RUN" --repo "$GITHUB_REPOSITORY" \
        --name "$artifact" --dir "$downloaded"
    fi
    name="$(basename "$archive")"
    # A development run may correctly observe that the shipped Core refuses
    # a candidate requiring a new capability. Only actual admission on that
    # exact Core and exact candidate release bytes authorizes publication.
    if ! jq -se --slurpfile pin "$core_pin" --arg revision "$GITHUB_SHA" \
      --arg product "$product" --arg archive "$name" --arg digest "$digest" '
        length == 1 and ($pin | length == 1) and (.[0] |
          .schemaVersion == 1 and .sourceRevision == $revision and
          .core == ($pin[0] | {tag, revision, sha256}) and
          .candidates[$product] == {archive: $archive, sha256: $digest,
                                    outcome: "admitted", missingCapabilities: []})
      ' "$downloaded/reverse-core-admission.json" >/dev/null; then
      echo "$product: no exact admitted released-Core receipt for this accepted candidate. Publish compatible Core first if needed, refresh its pin and reverify the Pack." >&2
      exit 2
    fi
    cp "$downloaded/$name" "$archive"
    cp "$downloaded/$name.sha256" "$archive.sha256"
  fi
  "$verifier" verify-tested-independent-release "${target[@]}" "$archive" "$digest"
  extracted="$root/extracted/$product"
  mkdir -p "$extracted"
  ditto -x -k "$archive" "$extracted"
  if [[ "$product" == core ]]; then
    "$verifier" verify-module-build core-only --dist-dir "$extracted" \
      --linked-sdk "$MGT_PACKAGING_SDK" --require-python-free --require-lldb-free
  else
    "$verifier" verify-pack "$extracted/$product.pack" --module-dir "Modules/$product" \
      --linked-sdk "$MGT_PACKAGING_SDK" --probe-local-worker
  fi
  archives+=("$archive")
  digests+=("$digest")
done

# Recovering the first Core release requires the previously published
# packs' actual ZIP and SHA files to equal the independently recorded
# accepted cohort, not merely the same tag or asset names.
if [[ "$first_core" == true ]]; then
  for pack in "${all_packs[@]}"; do
    version="$(jq -er '.packVersion' "Modules/$pack/module.json")"
    tag="pack-$pack-v$version"
    name="MacGamingTrainer-$pack-$version-$(git rev-parse --short=8 HEAD).zip"
    gh release view "$tag" --repo "$GITHUB_REPOSITORY" --json isDraft,isPrerelease,assets | \
      jq -e --arg name "$name" '.isDraft == false and .isPrerelease == false and
        ([.assets[].name] | index($name) != null and index($name + ".sha256") != null)' >/dev/null
    # Bash 3.2 does not reliably apply errexit to a failed [[ ... ]].
    prior_ref="$(git ls-remote --refs --exit-code origin "refs/tags/$tag")"
    [[ "$prior_ref" == "$GITHUB_SHA"$'\t'"refs/tags/$tag" ]] || {
      echo "$tag does not point to the accepted revision" >&2
      exit 2
    }
    prior="$root/published/$pack"
    mkdir -p "$prior"
    gh release download "$tag" --repo "$GITHUB_REPOSITORY" --pattern "$name" --pattern "$name.sha256" --dir "$prior"
    digest="$(jq -er --arg id "$pack" '.[$id]' <<< "$TESTED_SHA256")"
    cmp -s "$prior/$name.sha256" <(printf '%s  %s\n' "$digest" "$name")
    (cd "$prior" && shasum -a 256 -c "$name.sha256")
  done
fi

# In all mode, publish the independent games first (non-latest),
# then Core, so the latest App always has its matching downloads.
for i in "${!products[@]}"; do
  product="${products[$i]}"
  if [[ "$product" == core ]]; then target=(core); else target=(pack "$product"); fi
  "$verifier" publish-independent-release "${target[@]}" "${archives[$i]}" "${digests[$i]}"
done
