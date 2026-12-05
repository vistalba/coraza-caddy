#!/usr/bin/env bash
# Smoke test for the coraza-caddy image.
# Called by .github/workflows/docker.yml with the locally built image as $1.
# Checks that Caddy starts, the Coraza WAF module with the OWASP CRS is loaded,
# normal requests pass and a typical attack request is blocked.
set -euo pipefail

IMAGE="$1"
NAME="smoke-test-$$"
PORT=8080
WORKDIR="$(mktemp -d)"

cleanup() {
  echo "--- container logs ---"
  docker logs "$NAME" 2>&1 | tail -n 50 || true
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

cat > "$WORKDIR/Caddyfile" <<'CADDY'
{
	order coraza_waf first
	admin off
}

:8080 {
	coraza_waf {
		load_owasp_crs
		directives `
			Include @coraza.conf-recommended
			Include @crs-setup.conf.example
			Include @owasp_crs/*.conf
			SecRuleEngine On
		`
	}
	respond "ok" 200
}
CADDY

echo "Checking that the Coraza module is compiled in..."
docker run --rm --entrypoint caddy "$IMAGE" list-modules | grep -q '^http.handlers.waf$' \
  || { echo "FAIL: Coraza module (http.handlers.waf) not found"; exit 1; }

echo "Starting container..."
docker run -d --name "$NAME" -p "$PORT:8080" \
  -v "$WORKDIR/Caddyfile:/etc/caddy/Caddyfile:ro" "$IMAGE" >/dev/null

status() { curl -s -o /dev/null -w '%{http_code}' "http://localhost:$PORT$1" || echo 000; }

echo "Waiting for Caddy..."
for _ in $(seq 1 30); do
  [ "$(status /)" = "200" ] && break
  sleep 1
done

check() {
  local path="$1" expected="$2" got
  got="$(status "$path")"
  if [ "$got" = "$expected" ]; then
    echo "OK:   $path -> $got"
  else
    echo "FAIL: $path -> $got (expected $expected)"
    exit 1
  fi
}

check "/" 200
check "/?q=hello" 200
check "/?q=%3Cscript%3Ealert(1)%3C%2Fscript%3E" 403   # XSS
check "/?id=1%27%20OR%20%271%27%3D%271" 403          # SQL injection

echo "Smoke test passed."
