#!/usr/bin/env bash
# deploy.sh: test, push and redeploy the coordinator-program to the SAME web address
# (the boxes keep using it). First deployment: clasp create-deployment, then save its
# id in .deployment-id (not in git).
set -euo pipefail
cd "$(dirname "$0")/.."
CLASP="npx -y @google/clasp@3.4.1"
[[ -s .clasp.json ]] || { echo "No .clasp.json: see docs/coordinator-guide.md (developer setup)"; exit 1; }
id=$(cat .deployment-id 2>/dev/null || true)
[[ -n $id ]] || { echo "No .deployment-id: run '$CLASP create-deployment' once and save the id there"; exit 1; }
node --test test/*.test.js
$CLASP push --force
$CLASP update-deployment "$id" --description "${1:-$(git log -1 --format=%h\ %s)}"
echo "Web app: https://script.google.com/macros/s/$id/exec"
