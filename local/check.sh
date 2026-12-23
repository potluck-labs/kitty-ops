#!/usr/bin/env bash
# Static checks for the local Compose stack. Needs Docker with Compose v2 and
# Node. Starts nothing and pulls nothing. Run from anywhere:
#   bash local/check.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/.." && pwd)"
compose_file="$here/compose.yaml"
example="$here/.env.example"
failures=0

pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; [ -n "${2:-}" ] && echo "$2" | sed 's/^/       /'; failures=$((failures + 1)); }

# An env file with every name from the example set to a dummy, so `config`
# can interpolate. A name the Compose file needs but the example lacks stays
# unset and makes `config` fail. Never reads the developer's own local/.env.
placeholder_env="$(mktemp)"
trap 'rm -f "$placeholder_env"' EXIT
if [ -f "$example" ]; then
  sed -n 's/^\([A-Z][A-Z0-9_]*\)=.*$/\1=placeholder/p' "$example" >"$placeholder_env"
fi
env_arg="$placeholder_env"
command -v cygpath >/dev/null && env_arg="$(cygpath -w "$placeholder_env")"

compose() { docker compose --file "$compose_file" --env-file "$env_arg" "$@"; }

# 1. The Compose file is valid and every variable it needs is in the example.
if out="$(compose config --quiet 2>&1)"; then
  pass "compose.yaml is valid with the names in .env.example"
else
  fail "compose.yaml is valid with the names in .env.example" "$out"
fi

# Runs a Node check against the resolved config as JSON. The script reads
# the config from `cfg` and prints one line per problem.
config_problems() {
  local json
  json="$(compose config --format json 2>/dev/null)" || { echo "compose config failed"; return; }
  printf '%s' "$json" | node -e '
    const cfg = JSON.parse(require("fs").readFileSync(0, "utf8"));
    const services = cfg.services ?? {};
    const problems = [];
    '"$1"'
    for (const p of problems) console.log(p);
  '
}

# 2. No service publishes a port (ADR 0006), and none shares the host's network.
out="$(config_problems '
  for (const [name, s] of Object.entries(services)) {
    if ((s.ports ?? []).length > 0) problems.push(`${name} publishes ports`);
    if (s.network_mode === "host") problems.push(`${name} uses the host network`);
  }
')"
if [ -z "$out" ]; then pass "no service publishes a port"; else fail "no service publishes a port" "$out"; fi

# 3. Git ignores the local env file and not the example.
if git -C "$repo" check-ignore --quiet --no-index local/.env \
  && ! git -C "$repo" check-ignore --quiet --no-index local/.env.example; then
  pass "git ignores local/.env and keeps local/.env.example"
else
  fail "git ignores local/.env and keeps local/.env.example"
fi

# 4. The example holds names only: every line is a comment, blank, or NAME=.
out="$(grep -nvE '^(#.*|[[:space:]]*|[A-Z][A-Z0-9_]*=)$' "$example" 2>&1)"
if [ -f "$example" ] && [ -z "$out" ]; then
  pass "local/.env.example has names and no values"
else
  fail "local/.env.example has names and no values" "${out:-missing}"
fi

# 5. Migrations finish before the backend starts, and the bot waits for a
#    healthy backend.
out="$(config_problems '
  const want = [
    ["migrate", "postgres", "service_healthy"],
    ["backend", "migrate", "service_completed_successfully"],
    ["bot", "backend", "service_healthy"],
  ];
  for (const [svc, dep, cond] of want) {
    const got = services[svc]?.depends_on?.[dep]?.condition;
    if (got !== cond) problems.push(`${svc} should wait for ${dep} with ${cond}, got ${got}`);
  }
')"
if [ -z "$out" ]; then pass "migrate runs before the backend starts"; else fail "migrate runs before the backend starts" "$out"; fi

# 6. Every service is on the same single network, where the bot finds the
#    backend at the hostname `backend`.
out="$(config_problems '
  const nets = new Set();
  for (const [name, s] of Object.entries(services)) {
    const own = Object.keys(s.networks ?? {});
    if (own.length !== 1) problems.push(`${name} is on ${own.length} networks`);
    own.forEach((n) => nets.add(n));
  }
  if (nets.size > 1) problems.push(`services use different networks: ${[...nets].join(", ")}`);
  if (!services.backend) problems.push("no service is named backend");
  if (services.bot?.environment?.BACKEND_URL !== "http://backend:3000")
    problems.push("the bot does not call http://backend:3000");
')"
if [ -z "$out" ]; then pass "one network, backend at backend"; else fail "one network, backend at backend" "$out"; fi

echo
if [ "$failures" -gt 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "all checks passed"
