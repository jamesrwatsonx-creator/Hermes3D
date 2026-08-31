#!/usr/bin/env bash
# hermes3d-office-launcher — one-click launcher for the Hermes3D 3D office.
#
# Checks/starts (never duplicates) the three services the office needs, waits
# for the app to actually respond (not a fixed sleep), then opens the Windows
# browser to http://localhost:3000/office.
#
#   1. Hermes main gateway (systemd, port 8642) — never started/restarted here.
#      This launcher only reports its state; something else owns its lifecycle.
#   2. `hermes serve` (JSON-RPC gateway the office talks to, port 9120) —
#      started here if not already listening, using the session token from
#      ~/.hermes/.env (HERMES3D_OFFICE_TOKEN), never printed or logged.
#   3. Hermes3D's Next.js dev server (port 3000) — `npm run dev`, started here
#      if not already listening. Never runs a production build.
#
# Canonical implementation lives here in the repo; ~/.local/bin/hermes3d and
# ~/.local/bin/hermes-office are thin per-machine wrappers that exec this
# script, so updating the launcher is a normal `git pull`.

set -uo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." >/dev/null 2>&1 && pwd)"
HERMES_ENV_FILE="$HOME/.hermes/.env"
LOG_DIR="$HOME/.hermes/logs"
SERVE_LOG="$LOG_DIR/hermes3d-serve.log"
UI_LOG="$LOG_DIR/hermes3d-ui.log"
LOCK_FILE="$HOME/.hermes/hermes3d-launcher.lock"

GATEWAY_PORT=8642
SERVE_PORT=9120
UI_PORT=3000
OFFICE_HEALTH_URL="http://127.0.0.1:${UI_PORT}/office"
BROWSER_URL="http://localhost:${UI_PORT}/office"

# Cold `next dev` compiles can take well over a minute under load (observed
# up to ~100s on this machine) — wait generously rather than guess a sleep.
SERVE_WAIT_SECONDS=30
UI_HEALTH_WAIT_SECONDS=240

mkdir -p "$LOG_DIR"

log()  { printf '[hermes3d] %s\n' "$*" >&2; }
fail() { printf '\n❌ %s failed: %s\n' "$1" "$2" >&2; exit 1; }

# Serializes concurrent launches (e.g. a double double-click) so two
# invocations can never race into starting duplicate processes.
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  fail "launcher" "another hermes3d launch is already in progress — wait a moment and try again."
fi

port_listening() {
  ss -tln 2>/dev/null | grep -q ":$1[[:space:]]"
}

# ── 1-3: main Hermes gateway — report only, never manage its lifecycle ──────
if port_listening "$GATEWAY_PORT"; then
  log "Hermes main gateway already running (port $GATEWAY_PORT)."
elif systemctl --user is-active --quiet hermes-gateway.service 2>/dev/null; then
  log "hermes-gateway.service reports active; giving it a moment to bind its port..."
  sleep 2
  if ! port_listening "$GATEWAY_PORT"; then
    fail "Hermes gateway" "systemd reports hermes-gateway.service active, but nothing is listening on $GATEWAY_PORT. Check: journalctl --user -u hermes-gateway.service"
  fi
else
  fail "Hermes gateway" "hermes-gateway.service is not active and nothing is listening on $GATEWAY_PORT. This launcher does not start the main gateway. Check: systemctl --user status hermes-gateway.service"
fi

# ── 4-6: hermes serve ────────────────────────────────────────────────────────
if port_listening "$SERVE_PORT"; then
  log "hermes serve already running (port $SERVE_PORT); reusing it."
else
  log "hermes serve is not running; starting it..."

  if [ ! -r "$HERMES_ENV_FILE" ]; then
    fail "Hermes serve" "$HERMES_ENV_FILE is not readable."
  fi
  TOKEN="$(grep -E '^HERMES3D_OFFICE_TOKEN=' "$HERMES_ENV_FILE" | tail -1 | cut -d= -f2-)"
  if [ -z "$TOKEN" ]; then
    fail "Hermes serve" "HERMES3D_OFFICE_TOKEN is not set in $HERMES_ENV_FILE."
  fi

  HERMES_BIN="$(command -v hermes || true)"
  if [ -z "$HERMES_BIN" ] && [ -x "$HOME/.hermes/hermes-agent/venv/bin/hermes" ]; then
    HERMES_BIN="$HOME/.hermes/hermes-agent/venv/bin/hermes"
  fi
  if [ -z "$HERMES_BIN" ]; then
    unset TOKEN
    fail "Hermes serve" "could not find the 'hermes' executable on PATH or at ~/.hermes/hermes-agent/venv/bin/hermes."
  fi

  # The env-var-prefix form keeps the token out of the process's argv
  # (/proc/<pid>/cmdline) — it only ever lives in this shell's local variable
  # and the child's environment, never in a log line or a command-line arg.
  #
  # `9>&-` closes this script's flock fd in the child before it daemonizes:
  # without it, the long-lived `hermes serve` process inherits the open file
  # descriptor and keeps the lock held for as long as it keeps running,
  # permanently blocking every future launch with a false "already in
  # progress" (caught by testing a second real invocation).
  #
  # `setsid` (not just nohup+disown) is required here: launched via the
  # Windows one-click path, this whole script runs under a one-shot
  # `wsl.exe -e` invocation, and WSL tears down that entire session's
  # processes once it exits — nohup+disown alone let the process survive an
  # interactive shell closing, but not that session teardown (caught by
  # testing the real Windows .cmd double-click, not just an interactive
  # terminal run). setsid detaches it into its own session so it survives
  # either.
  (
    cd "$HOME" || exit 1
    HERMES_DASHBOARD_SESSION_TOKEN="$TOKEN" setsid nohup "$HERMES_BIN" serve --host 127.0.0.1 --port "$SERVE_PORT" --skip-build >>"$SERVE_LOG" 2>&1 9>&- </dev/null &
    disown
  )
  unset TOKEN

  started=""
  for _ in $(seq 1 "$SERVE_WAIT_SECONDS"); do
    if port_listening "$SERVE_PORT"; then
      started=1
      break
    fi
    sleep 1
  done
  if [ -z "$started" ]; then
    fail "Hermes serve" "did not start listening on $SERVE_PORT within ${SERVE_WAIT_SECONDS}s. See $SERVE_LOG"
  fi
  log "hermes serve started (port $SERVE_PORT)."
fi

# ── 7-10: Hermes3D UI (dev server, never a production build) ────────────────
if port_listening "$UI_PORT"; then
  log "Hermes3D UI already running (port $UI_PORT); reusing it."
else
  log "Hermes3D UI is not running; starting 'npm run dev'..."
  (
    cd "$REPO_DIR" || exit 1
    setsid nohup npm run dev >>"$UI_LOG" 2>&1 9>&- </dev/null &
    disown
  )
fi

# ── 11: wait for the real app to answer, not a fixed sleep ──────────────────
log "waiting for $OFFICE_HEALTH_URL to respond (this can take a while on a cold start)..."
ready=""
for i in $(seq 1 "$UI_HEALTH_WAIT_SECONDS"); do
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "$OFFICE_HEALTH_URL" 2>/dev/null || true)"
  if [ "$code" = "200" ]; then
    ready=1
    break
  fi
  if [ $((i % 15)) -eq 0 ]; then
    log "still waiting... (${i}s elapsed)"
  fi
  sleep 1
done
if [ -z "$ready" ]; then
  fail "Hermes3D UI" "did not become healthy at $OFFICE_HEALTH_URL within ${UI_HEALTH_WAIT_SECONDS}s. See $UI_LOG"
fi
log "Hermes3D office is responding."

# ── 12: open the Windows browser ─────────────────────────────────────────────
if ! powershell.exe -NoProfile -Command "Start-Process '$BROWSER_URL'" >/dev/null 2>&1; then
  fail "browser launch" "could not invoke powershell.exe to open the Windows browser. Open $BROWSER_URL manually."
fi
log "opened $BROWSER_URL in your Windows browser."
