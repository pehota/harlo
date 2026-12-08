# b-1207-netapp-axios-cve network-app: upgrade axios past CVE-2026-144616
## Done means
| Done means | Proves | Check |
|---|---|---|
| No axios version below 1.22.0 is resolved in pnpm-lock.yaml | CVE closed in the app | ! grep -nE '^  axios@(0\.\|1\.([0-9]\|1[0-9]\|2[01])\.)' pnpm-lock.yaml |
| axios 1.22.x or later is resolved in pnpm-lock.yaml | upgrade landed | grep -nE '^  axios@1\.(2[2-9]\|[3-9][0-9])\.' pnpm-lock.yaml |
| projects/frontend-network and projects/backend-network package.json declare axios ^1.22.0, and the root pnpm.overrides has an axios entry in the repo's existing "pkg@<ver": "^ver" form | the floor is pinned, transitive deps included | verifier: read the 3 package.json files; report the axios lines |
| Backend and frontend compile | nothing else broken | pnpm compile |
| Backend and frontend tests pass | nothing else broken | pnpm test |
| No new lint errors vs origin/main (eslint without --fix; backend clean, frontend errors <= origin/main's 25) | nothing else broken | (cd projects/backend-network && pnpm exec eslint . --ext .js,.ts) && n=$(cd projects/frontend-network && pnpm exec eslint . --ext .js,.jsx,.ts,.tsx -f json \| node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s).reduce((a,f)=>a+f.errorCount,0)))') && echo "frontend errors: $n (origin/main baseline 25)" && [ "$n" -le 25 ] |
| Only package.json files, pnpm-lock.yaml and scripts/packages/st-open-api/yarn.lock changed | scope | verifier: git diff --stat origin/main..HEAD |

