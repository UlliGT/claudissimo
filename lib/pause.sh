#!/usr/bin/env bash
# Pause a background session (stop it and keep it stopped) and resume it.
# A plain `claude stop` doesn't last: the revive script respawns every dead
# session within minutes. So pausing also leaves a marker the revive script,
# `check` and `status` respect.

pause_print_sessions() {
  local agents_json="$1" id name pid cwd state
  printf '  %-10s %-9s %-24s %s\n' "ID" "STATE" "NAME" "PROJECT"
  while IFS=$'\t' read -r id name pid cwd; do
    state="stopped"
    is_claude_pid_alive "$pid" && state="running"
    is_paused "$id" && state="paused"
    printf '  %-10s %-9s %-24s %s\n' "$id" "$state" "$name" "${cwd#"$PROJECTS_ROOT"/}"
  done < <(jq -r '.[] | [.id, (.name // "-"), (.pid // 0), .cwd] | @tsv' <<< "$agents_json")
}

# Reads an id into PICKED_ID; returns 1 if cancelled or unknown.
pause_pick() {
  local prompt="$1" agents_json="$2"
  PICKED_ID=""
  read -r -p "$prompt (empty to cancel/back): " PICKED_ID
  if [ -z "$PICKED_ID" ]; then
    log_skip "cancelled"
    return 1
  fi
  if ! jq -e --arg id "$PICKED_ID" 'any(.[]; .id == $id)' <<< "$agents_json" >/dev/null; then
    log_err "no session with id $PICKED_ID"
    return 1
  fi
}

action_pause_session() {
  log_info "=== Pause session ==="
  local agents_json
  agents_json="$(claude agents --json --all 2>/dev/null || echo '[]')"
  pause_print_sessions "$agents_json"
  pause_pick "Session id to pause" "$agents_json" || return 0
  if is_paused "$PICKED_ID"; then
    log_skip "$PICKED_ID is already paused"
    return 0
  fi
  if [ "$(jq -r --arg id "$PICKED_ID" '.[] | select(.id == $id) | .status // ""' <<< "$agents_json")" = "busy" ]; then
    log_warn "this session is working right now; pausing aborts the answer being written."
  fi
  local reply
  read -r -p "Pause $PICKED_ID? The conversation is kept. [y/N] " reply
  if [[ ! "$reply" =~ ^[Yy]$ ]]; then
    log_skip "cancelled"
    return 0
  fi
  # marker first, so the revive timer can't bring it back in between
  mkdir -p "$PAUSE_DIR"
  touch "$PAUSE_DIR/$PICKED_ID"
  if claude stop "$PICKED_ID"; then
    log_ok "paused $PICKED_ID — it stays stopped, also across reboots, until you resume it"
  else
    rm -f "${PAUSE_DIR:?}/$PICKED_ID"
    log_err "could not stop $PICKED_ID"
    return 1
  fi
}

action_resume_session() {
  log_info "=== Resume paused session ==="
  local agents_json paused_json id ids=()
  agents_json="$(claude agents --json --all 2>/dev/null || echo '[]')"
  while IFS= read -r id; do
    is_paused "$id" && ids+=("$id")
  done < <(jq -r '.[].id' <<< "$agents_json")
  if [ "${#ids[@]}" -eq 0 ]; then
    log_info "(no paused sessions)"
    return 0
  fi
  paused_json="$(jq --arg ids "${ids[*]}" '($ids | split(" ")) as $p | map(select(.id as $i | $p | index($i)))' <<< "$agents_json")"
  pause_print_sessions "$paused_json"
  pause_pick "Session id to resume" "$paused_json" || return 0
  rm -f "${PAUSE_DIR:?}/$PICKED_ID"
  claude respawn "$PICKED_ID" </dev/null && log_ok "resumed $PICKED_ID"
}
