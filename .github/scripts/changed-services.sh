#!/usr/bin/env bash
# Usage: changed-services.sh <base_sha> <head_sha>
#
# Prints a JSON array of changed backend services to stdout, e.g. ["user-service"].
# If base/head are missing/unknown (first push, force push, workflow_dispatch)
# or shared files (common/, Gradle files, workflows, docker-compose.yml) were
# touched, all services are considered changed.
set -euo pipefail

BASE_SHA="${1:-}"
HEAD_SHA="${2:-}"

ALL_SERVICES=(
  api-gateway
  security-service
  user-service
  business-service
  notification-service
  billing-service
  generative-orchestration-service
  content-service
  audit-log-service
  social-integration-service
)

to_json() {
  local first=true svc
  printf '['
  for svc in "$@"; do
    if [ "$first" = true ]; then
      first=false
    else
      printf ','
    fi
    printf '"%s"' "$svc"
  done
  printf ']'
}

if [ -z "$BASE_SHA" ] \
   || [ "$BASE_SHA" = "0000000000000000000000000000000000000000" ] \
   || ! git cat-file -e "${BASE_SHA}^{commit}" 2>/dev/null \
   || ! git cat-file -e "${HEAD_SHA}^{commit}" 2>/dev/null; then
  to_json "${ALL_SERVICES[@]}"
  echo
  exit 0
fi

changed_files="$(git diff --name-only "$BASE_SHA" "$HEAD_SHA")"

if echo "$changed_files" | grep -Eq '^(common/|settings\.gradle$|gradle/|gradlew$|docker-compose\.yml$|\.github/workflows/(ci|deploy)\.yml$|\.github/scripts/)'; then
  to_json "${ALL_SERVICES[@]}"
  echo
  exit 0
fi

changed=()
for svc in "${ALL_SERVICES[@]}"; do
  # Учитываем и файлы внутри сервиса, и смену указателя сабмодуля (путь без слэша).
  if echo "$changed_files" | grep -Eq "^${svc}(/|$)"; then
    changed+=("$svc")
  fi
done

to_json "${changed[@]}"
echo
