#!/bin/bash
# Self-check for env-guard.sh: each command must be denied or allowed as listed.
G="$(dirname "$0")/env-guard.sh"; fail=0
check() { local want="$1" cmd="$2" out got
  out="$(jq -n --arg c "$cmd" '{tool_input:{command:$c}}' | bash "$G")"
  if printf '%s' "$out" | grep -q '"deny"'; then got=deny; else got=allow; fi
  [ "$got" = "$want" ] && echo "ok   $want: $cmd" || { echo "FAIL want $want got $got: $cmd"; fail=1; }; }
check deny  'cat projects/service/.env'
check deny  'grep MOCK ../.env*'
check deny  'source .env'
check deny  'export $(cat .env | xargs)'
check deny  "node -e 'require(\"dotenv\").config({path:\"projects/service/.env\"})'"
check deny  "export MONGO_LOCAL=\$(node -e 'require(require.resolve(\"dotenv\",{paths:[\"x\"]})).config()')"
check deny  'node --env-file=.env server.js'
check deny  'cat .env.local'
check deny  'cp -n a/.env b/.env && cat b/.env'
check allow 'cp -n /repo/projects/service/.env /wt/projects/service/.env'
check allow 'cat .env.example'
check allow 'ls -la'
check allow 'git status --short'
check allow 'pnpm run frontend:test src/shared/lib/countries.unit.ts'
check allow 'cat notes.envrc.md'
check deny  'cat .envrc'
exit $fail
