#!/bin/sh
# All control-plane commands are fakes; jq and filesystem operations are real.
set -eu
repo_dir=$(CDPATH= cd "$(dirname "$0")/.." && pwd -P)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/herdr-lead-test.XXXXXX")
# The agent temp folder (README.md "Temp files") goes under a short fake base,
# never /var/tmp: the folder must stay within 24 bytes.
agent_tmp_base=$(mktemp -d /tmp/h.XXX)
trap 'find "$scratch" "$agent_tmp_base" -depth -delete' 0
agent_tmp_dir=$agent_tmp_base/agent-$(id -u)
agent_tmp_setup=$(HERDR_TEST_AGENT_TMP_BASE=$agent_tmp_base && . "$repo_dir/bin/herdr-lanes.sh" && agent_tmp_command)
trap 'exit 1' 1 2 3 15
# Match the launcher's physical cwd even when TMPDIR traverses a symlink.
scratch=$(CDPATH= cd -- "$scratch" && pwd -P)
mkdir "$scratch/stubs"
cat >"$scratch/stubs/herdr" <<'EOF'
#!/bin/sh
line=herdr
for arg in "$@"; do line="$line|$arg"; done
printf '%s\n' "$line" >>"$CALLS"
[ "${FAIL:-}" != "$1 $2" ] || exit 1
case "$1 $2" in
    'agent list')
        agents='{"result":{"agents":[]}}'
        [ ! -f "$CASE/waited-idle" ] || [ -z "${AGENTS_AFTER_WAIT:-}" ] || AGENTS=$AGENTS_AFTER_WAIT
        [ -f "$CASE/stopped" ] && AGENTS=
        printf '%s\n' "${AGENTS:-$agents}" ;;
    'pane send-keys')
        [ ! -f "$CASE/consent-visible" ] || printf '%s\n' "$*" >>"$CASE/key-on-consent"
        case " $* " in
            *' ctrl+c '*)
                if [ "${STOP_IGNORED:-}" != 1 ]; then
                    if [ -n "${EXIT_MODAL:-}" ]; then : >"$CASE/exit-modal"; else : >"$CASE/stopped"; fi
                fi ;;
            *' Enter '*) [ ! -f "$CASE/exit-modal" ] || [ "${EXIT_MODAL:-}" = persistent ] || : >"$CASE/stopped" ;;
        esac ;;
    'pane get') printf '%s\n' '{"result":{"pane":{"workspace_id":"wA","tab_id":"wA:t1"}}}' ;;
    'pane process-info')
        fg=400
        [ "${BUSY:-}" != "$4" ] || fg=500
        printf '{"result":{"process_info":{"foreground_process_group_id":%s,"shell_pid":400}}}\n' "$fg"
        ;;
    'pane run')
        # Execute setup in an isolated shell to prove worker IDs really clear,
        # cwd quoting works, and the Codator functions forward their argv.
        case $4 in
            *'unset TASKR_TASK TASKR_LAUNCH'*)
                TASKR_TASK=99 TASKR_LAUNCH=100 CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1 sh -c "$4 && test -z \"\${TASKR_TASK-}\" && test -z \"\${TASKR_LAUNCH-}\" && test \"\${CLAUDE_CODE_EXPERIMENTAL_CODE_MODE-unset}\" = \"\${EXPECT_CODE_MODE:-0}\" && test \"\$FLEET_ROLE/\$CLAUDE_CODE_SANDBOXED\" = worker/1 && test \"\$TMPDIR\" = \"\$EXPECT_TMPDIR\" && test \"\$PWD\" = \"\$WORK\" && claude --version && codex --version" || exit 1
                ;;
        esac
        ;;
    'pane wait-output') [ "${ENV_BAD:-}" != 1 ] || exit 1 ;;
    'agent start')
        # Preserve argument boundaries for exact launcher contract checks.
        printf '%s\n' "$@" >"$CASE/start-argv"
        : >"$CASE/started"
        [ "${DIALOG:-}" != 1 ] || { printf '%s\n' '{"error":{"code":"agent_not_ready"}}' >&2; exit 1; }
        ;;
    'agent prompt')
        case $4 in *'taskr handover --as 42'*)
            [ "${NO_HANDOVER:-}" = 1 ] || : >"$CASE/handover"
            exit 0 ;;
        esac
        printf '%s' "$4" >"$CASE/prompt-sent"
        case ${PROMPT_RESULT:-} in
            stall) printf '%s\n' 'agent_prompt_stalled' >&2; exit 1 ;;
            stall-other-exit) printf '%s\n' 'agent_prompt_stalled'; exit 2 ;;
            fail) printf '%s\n' 'agent_not_ready' >&2; exit 1 ;;
        esac
        ;;
    'agent get')
        n=0
        [ ! -f "$CASE/agent-gets" ] || n=$(cat "$CASE/agent-gets")
        n=$((n + 1))
        printf '%s\n' "$n" >"$CASE/agent-gets"
        status=$(printf '%s\n' "${GET_STATUSES:-idle}" | cut -d ' ' -f "$n")
        printf '{"result":{"agent":{"agent_status":"%s"},"type":"agent"}}\n' "$status"
        ;;
    'agent wait')
        [ "$5" != idle ] || : >"$CASE/waited-idle"
        if [ "$5" = working ]; then
            n=0
            [ ! -f "$CASE/working-waits" ] || n=$(cat "$CASE/working-waits")
            n=$((n + 1))
            printf '%s\n' "$n" >"$CASE/working-waits"
            result=$(printf '%s\n' "${WAIT_RESULTS:-0}" | cut -d ' ' -f "$n")
            exit "$result"
        fi
        ;;
    'pane read')
        if [ -f "$CASE/exit-modal" ]; then
            if [ "$EXIT_MODAL" = wrapped ]; then
                printf '%s\n' '{"result":{"lines":["Exit and stop","tasks","Move to","background and exit","Stay"]}}'
            else
                printf '%s\n' '{"result":{"lines":["Exit and stop tasks","Move to background and exit","Stay"]}}'
            fi
        elif [ -f "$CASE/prompt-sent" ]; then
            case ${PROMPT_VISIBLE:-} in
                1) printf '%s\n' 'lead-push-gen-7' ;;
                disappears)
                    if [ ! -f "$CASE/working-waits" ]; then printf '%s\n' 'lead-push-gen-7'; fi
                    ;;
                old-generation) printf '%s\n' 'lead-push-gen-70' ;;
            esac
        elif [ -n "${CONSENT:-}" ]; then
            # The Code Mode consent dialog; a person answers it after two reads (by-hand: also the channel dialog).
            # fail-read: consent, a failed read, consent, then the channel dialog. fail-forever: consent, then every
            # read fails. flicker: consent, one read without it, then consent again.
            n=0
            [ ! -f "$CASE/pane-reads" ] || n=$(cat "$CASE/pane-reads")
            n=$((n + 1))
            printf '%s\n' "$n" >"$CASE/pane-reads"
            case $CONSENT:$n in
                fail-read:2) exit 1 ;;
                fail-forever:1) ;;
                fail-forever:*) exit 1 ;;
            esac
            consent='╭──────────────────────────╮
│ Code Mode (experimental) │
│ ❯ No, start without it   │
│   Yes, turn on Code Mode │
╰──────────────────────────╯'
            channel='Loading development channels
❯ 1. I am using this for local development
  2. Exit
Enter to confirm · Esc to cancel'
            screen=$channel
            case $CONSENT:$n in
                stuck:* | answered:[12] | by-hand:[12] | fail-read:[13] | fail-forever:1 | flicker:1) screen=$consent ;;
                flicker:2) screen='$' ;;
                flicker:*) screen=$consent ;;
                both:[12]) screen="$channel
$consent" ;;
                both-rev:[12]) screen="$consent
$channel" ;;
                by-hand:*) screen='$' ;;
            esac
            case $screen in *'Yes, turn on Code Mode'*) : >"$CASE/consent-visible" ;; *) rm -f "$CASE/consent-visible" ;; esac
            printf '%s\n' "$screen"
        else
            pane_screen=${DIALOG_SCREEN:-Loading development channels
❯ 1. I am using this for local development
  2. Exit
Enter to confirm · Esc to cancel}
            if [ "${DIALOG_TALL:-}" = 1 ]; then
                printf '%s\n' "$pane_screen" | tail -n "${7:-40}"
            else
                printf '%s\n' "$pane_screen"
            fi
        fi
        ;;
esac
EOF
cat >"$scratch/stubs/taskr" <<'EOF'
#!/bin/sh
[ "${1:-}" != --json ] || shift
line=taskr
for arg in "$@"; do line="$line|$arg"; done
printf '%s|env=%s/%s\n' "$line" "${TASKR_TASK:-}" "${TASKR_LAUNCH:-}" >>"$CALLS"
[ "${FAIL:-}" != "taskr $1" ] || exit 1
case "$1 $2" in
    'asks --owner')
        [ "${3:-}" = --all ] || exit 1
        printf '%s\n' "${OWNER_ASKS:-}" ;;
    'campaign 42')
        campaign='{"root":{"id":42,"name":"example","role":"orchestrator","status":"open"}}'
        printf '%s\n' "${CAMPAIGN:-$campaign}" ;;
    'status --tree')
        # The task first, then its descendants (ROOT_LAST: the other order); taskr omits a null parent_id.
        campaign='{"root":{"id":42,"name":"example","role":"orchestrator","status":"open"}}'
        row=$(printf '%s\n' "${CAMPAIGN:-$campaign}" | jq -c '.root | del(.host)')
        lane='{"id":43,"name":"lane","role":"orchestrator","status":"open","parent_id":42,"pane_id":"wA:p9"}'
        if [ -n "${ROOT_LAST:-}" ]; then printf '%s\n' "$lane" "$row"; else printf '%s\n' "$row" "$lane"; fi ;;
    'consumer show')
        if [ -f "$CASE/started" ] || [ "${LEASE:-}" = live ]; then
            printf '{"live":true,"holder":"%s","session_gen":%s}\n' "${HOLDER:-mcp-channel-123}" "${LEASE_GEN:-7}"
        elif [ "${LEASE:-}" = bad ]; then
            printf '{}\n'
        elif [ "${LEASE:-}" = none ]; then
            printf '{"live":false,"session_gen":null}\n'
        else
            # An expired lease keeps the generation it was taken at.
            printf '{"live":false,"session_gen":2}\n'
        fi
        ;;
    'adopt 42')
        printf 'handover text\n'
        printf 'taskr adopt: task 42 now at pane wA:p1 (was wA:p2); event 7\n' >&2
        config=$HOME/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json
        case ${CONFIG_EXISTS:-} in
            1) printf 'keep\n' >"$config" ;;
            directory) mkdir "$config" ;;
            symlink) ln -s "$CASE/missing" "$config" ;;
        esac
        ;;
    'set 42')
        [ "$3" = mcp_writes=123 ] || exit 1
        printf 'rf1 [1]\n' ;;
    'log 42')
        # --since keeps only later events, as taskr does.
        since=0
        [ "${3:-}" != --since ] || since=$4
        for event in 2:adopt 3:handover "${LATEST:-7}:adopt"; do
            [ "${event%%:*}" -le "$since" ] || printf '{"record":"event","id":%s,"kind":"%s"}\n' "${event%%:*}" "${event#*:}"
        done
        [ ! -f "$CASE/handover" ] || printf '{"record":"event","id":9,"kind":"handover"}\n'
        ;;
    'glance ')
        # Glance lists each active root, its host omitted when it is the ledger host; QUIET: a quiet root, by id only.
        campaign='{"root":{"id":42,"name":"example","role":"orchestrator","status":"open"}}'
        printf '%s\n' "${CAMPAIGN:-$campaign}" | jq -c --arg caller "${CALLER_HOST:-}" --arg quiet "${QUIET:-}" \
            '{caller_host:$caller, campaigns:(if $quiet == "" then [.root | {id,name} + (if (.host // "") == "" then {} else {host} end)] else [] end)}' ;;
    'new lead-push-check-7') printf '{"task_id":43}\n' ;;
    'launch 43') printf '{"launch_id":8}\n' ;;
    'ready lead push check 7')
        [ "${TASKR_TASK:-}/${TASKR_LAUNCH:-}" = 43/8 ] || exit 1
        printf '{"event_id":9}\n'
        : >"$CASE/check-ready"
        ;;
    'delivery ls')
        if [ -n "${DELIVERIES:-}" ]; then printf '%s\n' "$DELIVERIES"; else
            printf '{"attempts":[{"event_id":9,"session_gen":%s,"received_at":%s}]}\n' "${DELIVERY_GEN:-7}" "${RECEIVED:-\"now\"}"
        fi ;;
    'inbox --as')
        if [ -n "${ACKS:-}" ]; then
            n=0
            [ ! -f "$CASE/inbox-reads" ] || n=$(cat "$CASE/inbox-reads")
            n=$((n + 1))
            printf '%s\n' "$n" >"$CASE/inbox-reads"
            ACK=$(printf '%s\n' "$ACKS" | cut -d ' ' -f "$n")
            [ -n "$ACK" ] || ACK=${ACKS##* }
            printf '{"acked_event_id":%s,"events":[{"id":2},{"id":3}]}\n' "$ACK"
        else
            printf '{"acked_event_id":%s}\n' "${ACK:-9}"
        fi ;;
    'close 43') [ "${CLOSE_FAIL:-}" != "$4" ] || exit 1; printf '{"task_id":43}\n' ;;
    'note '*) printf '%s|%s\n' "$2" "$4" >>"$CASE/notes" ;;
    'campaign 50') cat "$CASE/campaign" ;;
    'log '[56][0-9]) cat "$CASE/log-$2" ;;
    *) exit 1 ;;
esac
EOF
cat >"$scratch/stubs/date" <<'EOF'
#!/bin/sh
n=0
[ ! -f "$CASE/clock" ] || n=$(cat "$CASE/clock")
n=$((n + 30))
printf '%s\n' "$n" >"$CASE/clock"
printf '%s\n' "$n"
EOF
# Require portable sed argv even when this fixture runs with GNU sed.
cat >"$scratch/stubs/sed" <<'EOF'
#!/bin/sh
for arg; do
    [ "$arg" != -- ] || { printf 'fixture sed: -- is outside the portable profile\n' >&2; exit 2; }
done
exec /usr/bin/sed "$@"
EOF
# SIGNAL_IN_CHECK=1: the helper gets SIGTERM while it waits in step 8 (the stub's parent is the helper's shell).
printf '%s\n' '#!/bin/sh' 'printf "sleep|%s\n" "$1" >>"$CALLS"' \
    '[ "${SIGNAL_IN_CHECK:-}" != 1 ] || [ ! -f "$CASE/check-ready" ] || kill -TERM "$PPID"' >"$scratch/stubs/sleep"
printf '%s\n' '#!/bin/sh' 'echo "real Claude must not run" >&2' 'exit 99' >"$scratch/stubs/claude"
cat >"$scratch/stubs/ps" <<'EOF'
#!/bin/sh
[ "$*" = '-eww -o pid=,args=' ] || exit 99
config=$HOME/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json
case ${PROCESS:-} in
    dropped) printf '123 claude --resume sess-lead --mcp-config %s\n' "$config" ;;
    flag) printf '123 claude --mcp-config %s --dangerously-load-development-channels server:taskr\n' "$config" ;;
    channels) printf '123 claude --mcp-config %s --channels server:taskr\n' "$config" ;;
    other-generation) printf '123 claude --mcp-config %s/taskr-mcp-6.json\n' "${config%/*}" ;;
esac
EOF
cat >"$scratch/stubs/awk" <<'EOF'
#!/bin/sh
if [ -n "${HERDR_CHECK_MCP_CONFIG:-}" ]; then
    for arg; do
        case $arg in *"$HERDR_CHECK_MCP_CONFIG"*) echo 'config path leaked into helper argv' >&2; exit 99 ;; esac
    done
    : >"$CASE/awk-env-checked"
fi
exec /usr/bin/awk "$@"
EOF
chmod 0755 "$scratch/stubs/"*

count=0
fail() { printf 'FAIL: %s: %s\n' "$name" "$1" >&2; exit 1; }
new_case() {
    name=$1
    count=$((count + 1))
    case_dir=$scratch/$count
    home=$case_dir/home
    work=$case_dir/"work ' quoted"
    mkdir -p "$home/.local/bin" "$work"
    cat >"$home/.local/bin/codator" <<'EOF'
#!/bin/sh
if [ "$1" = status ]; then
    printf '%s\n' "$*" >>"$CALLS.status"
    [ "$*" = 'status --json --model claude-opus-5-5 claude' ] || exit 99
    if [ -f "$HOME/status.json" ]; then
        cat "$HOME/status.json"
    else
        printf '%s\n' '{"schema_version":2,"accounts":[]}'
    fi
    exit
fi
printf 'codator|%s|%s\n' "$1" "$2" >>"$CALLS"
EOF
    chmod 0755 "$home/.local/bin/codator"
    : >"$case_dir/calls"
    FAIL= LEASE= LATEST= LEASE_GEN= AGENTS= BUSY= ENV_BAD= DIALOG= ACK= RECEIVED= DELIVERY_GEN= CONFIG_EXISTS= HOLDER= CAMPAIGN=
    DIALOG_SCREEN= STOP_IGNORED= NO_HANDOVER= ACKS= AGENTS_AFTER_WAIT= CALLER_HOST=
    PROMPT_RESULT= PROMPT_VISIBLE= WAIT_RESULTS= GET_STATUSES= ENTER_DELAYS= PROCESS= EXIT_MODAL= DIALOG_TALL=
    LEAD_CODE_MODE= EXPECT_CODE_MODE= COMPACT_WINDOW= CONSENT= DELIVERIES= SIGNAL_IN_CHECK= CLOSE_FAIL= ROOT_LAST= QUIET=
    mcp_deny_file= expected_extra_denies= expected_settings=
    owner_asks=
    printf 'case: %s\n' "$name"
}
run() {
    rc=0
    env -i HOME="$home" PATH="$scratch/stubs:/usr/bin:/bin" WORK="$work" CASE="$case_dir" CALLS="$case_dir/calls" \
        FAIL="$FAIL" LEASE="$LEASE" LATEST="$LATEST" LEASE_GEN="$LEASE_GEN" AGENTS="$AGENTS" BUSY="$BUSY" \
        ENV_BAD="$ENV_BAD" DIALOG="$DIALOG" DIALOG_SCREEN="$DIALOG_SCREEN" ACK="$ACK" RECEIVED="$RECEIVED" DELIVERY_GEN="$DELIVERY_GEN" \
        CONFIG_EXISTS="$CONFIG_EXISTS" HOLDER="$HOLDER" CAMPAIGN="$CAMPAIGN" TASKR_TASK=99 TASKR_LAUNCH=100 FLEET_ROLE=hub \
        PROMPT_RESULT="$PROMPT_RESULT" PROMPT_VISIBLE="$PROMPT_VISIBLE" WAIT_RESULTS="$WAIT_RESULTS" \
        GET_STATUSES="$GET_STATUSES" HERDR_LEAD_ENTER_DELAYS="$ENTER_DELAYS" STOP_IGNORED="$STOP_IGNORED" NO_HANDOVER="$NO_HANDOVER" ACKS="$ACKS" \
        AGENTS_AFTER_WAIT="$AGENTS_AFTER_WAIT" CALLER_HOST="$CALLER_HOST" PROCESS="$PROCESS" EXIT_MODAL="$EXIT_MODAL" DIALOG_TALL="$DIALOG_TALL" \
        HERDR_LEAD_CODE_MODE="$LEAD_CODE_MODE" EXPECT_CODE_MODE="$EXPECT_CODE_MODE" HERDR_LEAD_COMPACT_WINDOW="$COMPACT_WINDOW" CONSENT="$CONSENT" \
        HERDR_MCP_WRITE_DENY="$mcp_deny_file" OWNER_ASKS="$owner_asks" \
        DELIVERIES="$DELIVERIES" SIGNAL_IN_CHECK="$SIGNAL_IN_CHECK" CLOSE_FAIL="$CLOSE_FAIL" ROOT_LAST="$ROOT_LAST" QUIET="$QUIET" HERDR_TEST_AGENT_TMP_BASE="$agent_tmp_base" TMPDIR=/caller/tmp EXPECT_TMPDIR="$agent_tmp_dir" \
        sh "$repo_dir/bin/herdr-lead" "$@" >"$case_dir/out" 2>"$case_dir/err" || rc=$?
}
expect_rc() { [ "$rc" = "$1" ] || fail "exit $rc, expected $1: $(cat "$case_dir/err")"; }
has() { grep -F -- "$2" "$case_dir/$1" >/dev/null || fail "$1 missing $2: $(cat "$case_dir/$1")"; }
lacks() { if grep -F -- "$2" "$case_dir/$1" >/dev/null; then fail "$1 unexpectedly contains $2"; fi; }
start() { run start 42 wA:p1 --worktree "$work" "$@"; }
default_lead_settings() {
    printf '%s\n' '{"agentPushNotifEnabled":false,"autoMemoryEnabled":false,"autoCompactEnabled":true,"autoCompactWindow":250000,"disableClaudeAiConnectors":true,"enabledPlugins":{"posthog@claude-plugins-official":false,"cc-plugin-you-should-know@builtin":false,"slack@claude-plugins-official":false,"stripe@claude-plugins-official":false}}'
}
expect_start_argv() {
    denied=$1 mcp_mode=$2
    shift 2
    if [ -z "$mcp_mode" ]; then
        denied="$denied mcp__planetscale__planetscale_execute_write_query
mcp__planetscale__planetscale_update_billing_email
mcp__planetscale__planetscale_update_payment_method
mcp__planetscale__planetscale_start_insights_agent_run
mcp__planetscale__planetscale_update_insights_agent_schedule
mcp__planetscale__planetscale_cancel_insights_agent_run
mcp__planetscale__planetscale_submit_insights_agent_run_feedback
mcp__planetscale__planetscale_submit_feedback
mcp__planetscale__planetscale_ask_question
mcp__cloudflare-api__execute
$expected_extra_denies"
    fi
    {
        printf '%s\n' agent start orch-example --kind claude --pane wA:p1 --timeout 90000 --
        [ $# -eq 0 ] || printf '%s\n' "$@"
        printf '%s\n' --model claude-opus-5-5 --effort high --dangerously-skip-permissions \
            --settings "${expected_settings:-$(default_lead_settings)}" \
            --add-dir "$work"
        (set -f; for denied_tool in $denied; do printf '%s\n' --disallowedTools "$denied_tool"; done)
        [ "$mcp_mode" != --strict-mcp-config ] || printf '%s\n' "$mcp_mode"
        printf '%s\n' --mcp-config "$home/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json" \
            --dangerously-load-development-channels server:taskr
    } >"$case_dir/expected-start-argv"
    diff -u "$case_dir/expected-start-argv" "$case_dir/start-argv" || fail 'agent start argv differs'
}
expect_plugin_start_argv() {
    expected_settings=$(default_lead_settings | jq -c '
        .enabledPlugins["slack@slack"] = false
        | . + {enableAllProjectMcpServers:false,enabledMcpjsonServers:[],disabledMcpjsonServers:[]}' | jq -c "$1")
    shift
    expect_start_argv "$@"
}

for command in start move; do
    new_case "$command refuses a lane with neither orch nor hub prefix before any calls or state"
    mkdir -p "$home/.config/herdr-fleet"
    printf '%s\n' '{"rev-only":{"kind":"claude","model":"example-rev","effort":"high","prefixes":["rev"]}}' >"$home/.config/herdr-fleet/lanes.json"
    run "$command" 42 wA:p1 --worktree "$work" --lane rev-only
    expect_rc 2
    has err 'lead lane must allow orch or hub prefix'
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
    [ ! -e "$home/.local/state" ] || fail 'created state'

    new_case "$command refuses a Codex hub lane before any calls or state"
    mkdir -p "$home/.config/herdr-fleet"
    printf '%s\n' '{"codex-hub":{"kind":"codex","model":"example-codex","effort":"high","prefixes":["hub"]}}' >"$home/.config/herdr-fleet/lanes.json"
    run "$command" 42 wA:p1 --worktree "$work" --lane codex-hub
    expect_rc 2
    has err 'Claude leads only'
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
    [ ! -e "$home/.local/state" ] || fail 'created state'
done

# A hub-only Claude lane starts a lead through the same path as an orch lane.
for prefix in orch hub; do
    new_case "$prefix lane starts a lead"
    mkdir -p "$home/.config/herdr-fleet"
    printf '{"custom":{"kind":"claude","model":"example-%s","effort":"medium","prefixes":["%s"]}}\n' "$prefix" "$prefix" >"$home/.config/herdr-fleet/lanes.json"
    start --lane custom
    expect_rc 0
    has calls "--model|example-$prefix|--effort|medium"
    # The host marker carries the launcher's PID.
    sed -e "s|$case_dir|CASE|g" -e "s|example-$prefix|MODEL|g" -e 's|herdr-lead-host-[0-9]*-|herdr-lead-host-PID-|g' \
        "$case_dir/calls" >"$scratch/calls-$prefix"
    cp "$home/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json" "$scratch/$prefix.json"
done
cmp -s "$scratch/calls-orch" "$scratch/calls-hub" || fail 'hub lane calls differ from orch lane calls'
cmp -s "$scratch/orch.json" "$scratch/hub.json" || fail 'hub lane MCP config differs from orch lane config'

new_case 'unsupported lane has no calls or state'
start --jobs --lane sol-high
expect_rc 2
has err 'Claude leads only'
[ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
[ ! -e "$home/.local/state" ] || fail 'created state'

for command in check stop; do
    new_case "$command refuses --jobs before any effects"
    if [ "$command" = check ]; then run check 42 --jobs; else run stop 42 wA:p1 --jobs; fi
    expect_rc 2
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
    [ ! -e "$home/.local/state" ] || fail 'created state'
done

new_case 'jobs does not accept owner-input permission'
start --jobs --allow-ask 17
expect_rc 2
[ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
[ ! -e "$home/.local/state" ] || fail 'created state'

new_case 'missing worktree'
run start 42 wA:p1
expect_rc 2
[ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'

new_case 'invalid resume has no calls'
start --resume null --account example
expect_rc 2
[ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'

new_case 'missing prompt file refused in step 1 before mutation'
start --prompt-file "$case_dir/missing"
expect_rc 2
has out 'herdr-lead: step 1:'
[ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
[ ! -e "$home/.local/state" ] || fail 'created state'

new_case 'prompt-file directory refused before mutation'
start --prompt-file "$case_dir"
expect_rc 2
[ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'

new_case 'multiline prompt-file path refused before mutation'
prompt_path="$case_dir/prompt
file"
printf 'Brief.\n' >"$prompt_path"
start --prompt-file "$prompt_path"
expect_rc 2
[ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'

new_case 'closed root refused'
CAMPAIGN='{"root":{"id":42,"name":"example","role":"orchestrator","status":"closed"}}'
start
expect_rc 1
lacks calls 'herdr|pane|run'
lacks calls 'taskr|adopt'

new_case 'sub-orchestrator refused as a root'
CAMPAIGN='{"root":{"id":42,"name":"example","role":"orchestrator","status":"open","parent_id":5}}'
start
expect_rc 1
has err 'ROOT is not an open root orchestrator'
lacks calls 'taskr|adopt'

new_case 'failed root read refused'
FAIL='taskr status'
start
expect_rc 1
has err 'read root campaign'
lacks calls 'taskr|adopt'

new_case 'start reads the root row and only generation-bounded logs'
ROOT_LAST=1
start
expect_rc 0
has calls 'taskr|status|--tree|42|env=/'
has calls 'taskr|log|42|--since|6|--limit|0|env=/'
lacks calls 'taskr|campaign|'
if grep '^taskr|log|' "$case_dir/calls" | grep -v '^taskr|log|42|--since|6|--limit|0|env=/$' >/dev/null; then
    fail 'start read a log without the generation bound'
fi

new_case 'stop reads the host of a quiet root from campaign'
CAMPAIGN='{"root":{"id":42,"name":"example","role":"orchestrator","status":"open","pane_id":"wA:p1","host":"other.example.com"}}'
QUIET=1
run stop 42 wA:p1
expect_rc 1
has err 'root 42 was adopted on other.example.com, not this host'
has calls 'taskr|campaign|42|env=/'
QUIET=
run stop 42 wA:p1
expect_rc 1
has err 'root 42 was adopted on other.example.com, not this host'
[ "$(grep -c '^taskr|campaign|' "$case_dir/calls")" = 1 ] || fail 'stop read campaign for an active root'

new_case 'check without a lease generation reads the whole log'
LEASE=none
run check 42
expect_rc 1
has out stale
has calls 'taskr|log|42|--limit|0|env=/'

new_case 'busy target refused'
BUSY=wA:p1
start
expect_rc 1
lacks calls 'taskr|adopt'

new_case 'busy predecessor refused'
BUSY=wA:p2
start --predecessor-pane wA:p2
expect_rc 1
lacks calls 'taskr|adopt'

new_case 'live predecessor lease times out before clearing environment or adopt'
LEASE=live
start --predecessor-pane wA:p2
expect_rc 1
has err 'still live after 75 s'
lacks calls 'unset TASKR_TASK'
lacks calls 'taskr|adopt'

new_case 'name collision refused'
AGENTS='{"result":{"agents":[{"name":"orch-example","pane_id":"wA:p9"}]}}'
start
expect_rc 1
lacks calls 'taskr|adopt'

new_case 'recorded plain lead pane is checked without predecessor flag'
CAMPAIGN='{"root":{"id":42,"name":"example","role":"orchestrator","status":"open","pane_id":"wA:p2"}}'
AGENTS='{"result":{"agents":[{"name":"manual-lead","pane_id":"wA:p2"}]}}'
start
expect_rc 1
has err 'agent name or target/predecessor pane is occupied'
lacks calls 'herdr|pane|run'
lacks calls 'taskr|adopt'
[ ! -e "$home/.local/state" ] || fail 'created state before rejecting predecessor'

new_case 'unverified environment refused'
ENV_BAD=1
start
expect_rc 1
lacks calls 'taskr|adopt'

new_case 'conflicting adopt generation stops without agent start'
LATEST=8
start
expect_rc 1
has err 'generation conflict after adopt'
has err 'ROOT=42 GEN=7 pane=wA:p1 mcp_config=- agent=orch-example lease=free check_task=-'
lacks calls 'herdr|agent|start'
[ "$(cat "$home/.local/state/herdr-orch/lead-push/42/handover-7.md")" = 'handover text' ] || fail 'handover lost'

new_case 'existing generation config never overwritten'
CONFIG_EXISTS=1
start
expect_rc 1
has err 'generation config exists'
[ "$(cat "$home/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json")" = keep ] || fail 'config overwritten'
lacks calls 'herdr|agent|start'

for existing in directory symlink; do
    new_case "existing config $existing refused"
    CONFIG_EXISTS=$existing
    start
    expect_rc 1
    has err 'generation config exists'
    lacks calls 'herdr|agent|start'
done

new_case 'failure after adopt prints complete recovery state'
FAIL='agent prompt'
start
expect_rc 1
has err 'ROOT=42 GEN=7 pane=wA:p1 mcp_config='
has err 'agent=orch-example lease=unknown check_task=-'
[ "$(grep -c 'taskr|adopt' "$case_dir/calls")" = 1 ] || fail 'adopted twice'
[ "$(grep -c 'herdr|agent|start' "$case_dir/calls")" = 1 ] || fail 'started twice'

new_case 'post-adopt failure keeps lock; a rerun reclaims it from the exited owner'
FAIL='taskr log'
start
expect_rc 1
lock_dir=$home/.local/state/herdr-orch/lead-push/42/start.lock
[ -d "$lock_dir" ] || fail 'post-adopt lock was removed'
read -r owner_pid owner_host <"$lock_dir/owner" || fail 'lock has no owner'
[ "$owner_host" = "$(uname -n)" ] || fail 'lock owner host'
# The fake ledger repeats generation 7; a real rerun adopts a new one.
rm -f "$home/.local/state/herdr-orch/lead-push/42/handover-7.md" "$home/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json"
FAIL=
start
expect_rc 0
has err "reclaimed start.lock from exited pid $owner_pid"
[ ! -d "$lock_dir" ] || fail 'successful rerun kept lock'
[ "$(grep -c 'taskr|adopt' "$case_dir/calls")" = 2 ] || fail 'rerun did not adopt'

new_case 'generation conflict lock is never reclaimed'
LATEST=8
start
expect_rc 1
LATEST=
start
expect_rc 1
has err 'another start needs reconciliation (start.lock owner: '
has err ' hold)'
[ "$(grep -c 'taskr|adopt' "$case_dir/calls")" = 1 ] || fail 'rerun adopted after a generation conflict'

new_case 'lock without owner or with a live owner is refused'
lock_dir=$home/.local/state/herdr-orch/lead-push/42/start.lock
mkdir -p "$lock_dir"
start
expect_rc 1
has err 'another start needs reconciliation (start.lock owner: not recorded)'
printf '%s %s\n' "$$" "$(uname -n)" >"$lock_dir/owner"
start
expect_rc 1
has err "another start needs reconciliation (start.lock owner: $$ "
lacks calls 'taskr|adopt'
[ -d "$lock_dir" ] || fail 'refused start removed the lock'

new_case 'single-line prompt names the absolute file and waits for working'
printf 'Additional brief.\n\nSecond line.\n' >"$case_dir/prompt"
test_cwd=$PWD
cd "$case_dir"
start --prompt-file ./prompt
cd "$test_cwd"
expect_rc 0
[ "$(wc -l <"$case_dir/prompt-sent")" -eq 0 ] || fail 'prompt contains a newline'
case $(cat "$case_dir/prompt-sent") in
    *" Then read $case_dir/prompt and follow it. lead-push-gen-7") ;;
    *) fail 'prompt does not end with absolute prompt-file instruction and generation token' ;;
esac
has calls '|--wait|--until|working|--timeout|30000'
lacks calls 'Additional brief.'

for result in stall stall-other-exit; do
    new_case "visible prompt recovers from $result with one Enter"
    PROMPT_RESULT=$result PROMPT_VISIBLE=1
    start
    expect_rc 0
    has calls 'herdr|pane|read|wA:p1|--source|visible|--lines|40'
    [ "$(grep -c 'herdr|pane|send-keys|wA:p1|Enter' "$case_dir/calls")" = 1 ] || fail 'did not send exactly one Enter'
    has calls 'herdr|agent|wait|orch-example|--until|working|--timeout|10000'
    [ "$(grep -c 'herdr|agent|prompt|' "$case_dir/calls")" = 1 ] || fail 'resent prompt text'
    [ "$(grep -c 'taskr|adopt' "$case_dir/calls")" = 1 ] || fail 'adopted twice'
    [ "$(grep -c 'herdr|agent|start' "$case_dir/calls")" = 1 ] || fail 'started twice'
done

new_case 'hidden stalled prompt fails without Enter or check task'
PROMPT_RESULT=stall
start
expect_rc 1
has err 'step 7 failed: lead prompt not submitted (inspect before retry)'
has err 'ROOT=42 GEN=7 pane=wA:p1 mcp_config='
has err 'agent=orch-example lease=unknown check_task=-'
lacks calls 'herdr|pane|send-keys'
lacks calls 'taskr|new'
[ "$(grep -c 'herdr|agent|prompt|' "$case_dir/calls")" = 1 ] || fail 'resent prompt text'

new_case 'old-generation prompt echo fails without Enter'
PROMPT_RESULT=stall PROMPT_VISIBLE=old-generation
start --resume saved-session --account example
expect_rc 1
has err 'step 7 failed: lead prompt not submitted (inspect before retry)'
has err 'ROOT=42 GEN=7 pane=wA:p1 mcp_config='
has err 'agent=orch-example lease=unknown check_task=-'
lacks calls 'herdr|pane|send-keys'
lacks calls 'taskr|new'

new_case 'all four Enters dropped fail with recovery state'
PROMPT_RESULT=stall PROMPT_VISIBLE=1 WAIT_RESULTS='1 1 1 1'
start
expect_rc 1
has err 'step 7 failed: lead prompt not submitted (inspect before retry)'
has err 'ROOT=42 GEN=7 pane=wA:p1 mcp_config='
has err 'agent=orch-example lease=unknown check_task=-'
lacks calls 'taskr|new'
[ "$(grep '^sleep|' "$case_dir/calls")" = "$(printf 'sleep|5\nsleep|10\nsleep|10\nsleep|10')" ] || fail 'wrong four-attempt delays'
[ "$(grep -c 'herdr|pane|send-keys|wA:p1|Enter' "$case_dir/calls")" = 4 ] || fail 'did not send exactly four Enters'
[ "$(grep -c 'herdr|agent|prompt|' "$case_dir/calls")" = 1 ] || fail 'resent prompt text'

new_case 'first Enter dropped, second works through step 8'
PROMPT_RESULT=stall PROMPT_VISIBLE=1 WAIT_RESULTS='1 0'
start --resume saved-session --account example
expect_rc 0
[ "$(grep -c 'herdr|pane|send-keys|wA:p1|Enter' "$case_dir/calls")" = 2 ] || fail 'did not send exactly two Enters'
[ "$(grep -c 'herdr|pane|read|wA:p1|--source|visible|--lines|40' "$case_dir/calls")" = 2 ] || fail 'did not recheck visibility'
[ "$(grep -c 'herdr|agent|prompt|' "$case_dir/calls")" = 1 ] || fail 'resent prompt text'
[ "$(grep -c 'taskr|adopt' "$case_dir/calls")" = 1 ] || fail 'adopted twice'
[ "$(grep -c 'herdr|agent|start' "$case_dir/calls")" = 1 ] || fail 'started twice'
[ "$(grep '^sleep|' "$case_dir/calls")" = "$(printf 'sleep|5\nsleep|10')" ] || fail 'wrong retry delays'
has out 'herdr-lead: step 8:'
has out 'herdr-lead: 42 live at 7 (event 9 received and acked)'
has calls 'taskr|close|43|--outcome|accepted'

new_case 'already working before second Enter succeeds with one Enter'
PROMPT_RESULT=stall PROMPT_VISIBLE=1 WAIT_RESULTS='1 0' GET_STATUSES='idle working'
start
expect_rc 0
[ "$(grep -c 'herdr|pane|send-keys|wA:p1|Enter' "$case_dir/calls")" = 1 ] || fail 'did not send exactly one Enter'
[ "$(grep -c 'herdr|agent|get|orch-example' "$case_dir/calls")" = 2 ] || fail 'did not check state twice'
[ "$(grep -c 'herdr|pane|read|wA:p1|--source|visible|--lines|40' "$case_dir/calls")" = 1 ] || fail 'read screen after agent was working'
[ "$(cat "$case_dir/working-waits")" = 1 ] || fail 'waited again after agent was working'
has out 'herdr-lead: 42 live at 7 (event 9 received and acked)'
has calls 'taskr|close|43|--outcome|accepted'

new_case 'generation token disappears before second Enter'
PROMPT_RESULT=stall PROMPT_VISIBLE=disappears WAIT_RESULTS=1
start
expect_rc 1
has err 'step 7 failed: lead prompt not submitted (inspect before retry)'
has err 'ROOT=42 GEN=7 pane=wA:p1 mcp_config='
[ "$(grep -c 'herdr|pane|send-keys|wA:p1|Enter' "$case_dir/calls")" = 1 ] || fail 'sent Enter after token disappeared'
lacks calls 'taskr|new'

new_case 'test delay override shortens retries but cannot exceed four Enters'
PROMPT_RESULT=stall PROMPT_VISIBLE=1 WAIT_RESULTS='1 1 1 1 0' ENTER_DELAYS='0 0 0 0 0'
start
expect_rc 1
[ "$(grep -c 'herdr|pane|send-keys|wA:p1|Enter' "$case_dir/calls")" = 4 ] || fail 'exceeded four Enter attempts'
[ "$(grep -c '^sleep|0$' "$case_dir/calls")" = 4 ] || fail 'ignored delay override'
lacks calls 'taskr|new'

new_case 'test delay override can reduce attempt count'
PROMPT_RESULT=stall PROMPT_VISIBLE=1 WAIT_RESULTS='1 0' ENTER_DELAYS=0
start
expect_rc 1
[ "$(grep -c 'herdr|pane|send-keys|wA:p1|Enter' "$case_dir/calls")" = 1 ] || fail 'ignored shorter attempt override'
lacks calls 'taskr|new'

new_case 'other prompt failures do not try Enter recovery'
PROMPT_RESULT=fail
start
expect_rc 1
has err 'step 7 failed: prompt lead (inspect before retry)'
lacks calls 'herdr|pane|read'
lacks calls 'herdr|pane|send-keys'
lacks calls 'taskr|new'

new_case 'successful start, cleared identity, dialog, exact check flow'
DIALOG=1
printf 'Additional brief.\n' >"$case_dir/prompt"
start --prompt-file "$case_dir/prompt"
expect_rc 0
[ ! -d "$home/.local/state/herdr-orch/lead-push/42/start.lock" ] || fail 'successful start kept lock'
lacks err 'agent_not_ready'
has out 'herdr-lead: answered the development-channel dialog'
start_log=$(ls "$home/.local/state/herdr-orch/lead-push/42/"lead-start-*.log) || fail 'no start log'
for n in 1 2 3 4 5 6 7 8; do grep -F "step $n:" "$start_log" >/dev/null || fail "start log misses step $n"; done
grep -F '42 live at 7' "$start_log" >/dev/null || fail 'start log misses the live line'
grep -F 'agent_not_ready' "$start_log" >/dev/null || fail 'start log misses the blocked start'
for n in 1 2 3 4 5 6 7 8; do has out "herdr-lead: step $n:"; done
has out 'herdr-lead: 42 live at 7 (event 9 received and acked)'
has calls 'codator|claude|--version'
has calls 'codator|codex|--version'
has calls 'herdr-lead-env=//worker/1/'
has calls 'CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=0 && '
# The pane stub fails unless the setup replaced the caller TMPDIR (README.md "Temp files").
has calls " && $agent_tmp_setup && cd -- "
has calls 'taskr|adopt|42|--workspace|wA|--tab|wA:t1|--pane|wA:p1|env=/'
has calls 'herdr|pane|send-keys|wA:p1|Enter'
has calls 'herdr|agent|wait|orch-example|--until|idle|--timeout|90000'
expect_start_argv 'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' --strict-mcp-config
has calls "--mcp-config|$home/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json|--dangerously-load-development-channels|server:taskr"
has calls 'do not run taskr adopt'
lacks calls 'Additional brief.'
has calls 'taskr|new|lead-push-check-7|--parent|42|--role|gate|env=/'
has calls 'taskr|launch|43|--provider|shell|--model|none|--effort|none|env=/'
has calls "taskr|ready|lead push check 7|--report|$home/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json|env=43/8"
has calls 'taskr|close|43|--outcome|accepted|env=/'
[ "$(wc -l <"$case_dir/prompt-sent")" -eq 0 ] || fail 'prompt contains a newline'
case $(cat "$case_dir/prompt-sent") in *' lead-push-gen-7') ;; *) fail 'missing end token' ;; esac
grep -F 'if the handover Note lists session timers to re-arm, create each again' "$case_dir/prompt-sent" >/dev/null || fail 'prompt does not ask to re-arm session timers'
grep -F 'ack each pushed line right after you handle it, in the listed order' "$case_dir/prompt-sent" >/dev/null || fail 'prompt does not ask to ack each digest line after handling it'
grep -F 'Ack that check only from its push, never from taskr_inbox.' "$case_dir/prompt-sent" >/dev/null || fail 'prompt does not ask to ack the check only from its push'
config=$home/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json
# A lead takes digest pushes with a 2-minute hold, as the hub does.
jq -e '.mcpServers.taskr == {command:"taskr",args:["mcp","--channel","--as","42","--session","7"],env:{TASKR_CHANNEL_DIGEST:"1",TASKR_CHANNEL_DIGEST_HOLD_S:"120"}}' "$config" >/dev/null || fail 'bad config'
printf '%s\n' '{"mcpServers":{"taskr":{"command":"taskr","args":["mcp","--channel","--as","42","--session","7"],"env":{"TASKR_CHANNEL_DIGEST":"1","TASKR_CHANNEL_DIGEST_HOLD_S":"120"}}}}' |
    cmp - "$config" || fail 'default config bytes changed'
[ "$(ls -l "$config" | cut -c 1-10)" = -rw------- ] || fail 'config mode is not 0600'
[ -z "$(find "$case_dir" -name .mcp.json -print)" ] || fail 'wrote .mcp.json'
[ "$(grep -c 'taskr|adopt' "$case_dir/calls")" = 1 ] || fail 'adopted twice'
[ "$(grep -c 'herdr|agent|start' "$case_dir/calls")" = 1 ] || fail 'started twice'

new_case 'a refused agent temp folder stops before any control-plane call'
rm -rf "$agent_tmp_dir"
ln -s / "$agent_tmp_dir"
start
rm -f "$agent_tmp_dir"
expect_rc 2
has err "herdr-agent-tmp: $agent_tmp_dir must be a directory owned by you, not a symlink"
has err 'herdr-lead: agent temp folder refused'
[ ! -s "$case_dir/calls" ] || fail "control-plane calls after a refusal: $(cat "$case_dir/calls")"

new_case '--mcp keeps the channel and applies the default MCP write denies'
start --mcp
expect_rc 0
expect_start_argv 'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''

new_case '--mcp adds operator write globs as literal arguments'
mcp_deny_file="$case_dir/write deny"
expected_extra_denies='mcp__example__* mcp__*__update_flag'
printf '# local write tools\n%s\n%s' 'mcp__example__*' 'mcp__*__update_flag' >"$mcp_deny_file"
start --mcp
expect_rc 0
expect_start_argv 'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''

for denied_tool in mcp__planetscale__planetscale_update_billing_email mcp__example__save_record; do
    new_case "--allow-tool refuses denied MCP tool $denied_tool before any calls"
    mcp_deny_file="$case_dir/write deny"
    printf '%s\n' 'mcp__example__*' >"$mcp_deny_file"
    start --mcp --allow-tool "$denied_tool"
    expect_rc 2
    has err "--allow-tool $denied_tool is denied by the MCP write list"
    has err '--mcp-writes ASK_ID'
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
done

new_case 'dangling default MCP deny file is refused before adoption'
mkdir -p "$home/.config/herdr-fleet"
ln -s "$case_dir/missing" "$home/.config/herdr-fleet/mcp-write-deny"
start --mcp
expect_rc 2
has err 'cannot read MCP write deny file'
[ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'

new_case '--mcp-writes removes the MCP denies and records the ask'
mcp_deny_file="$case_dir/write deny"
owner_asks='{"id":123,"kind":"ask","data":{"owner":true},"answered_by":124}'
printf '%s\n' 'mcp__example__save_record' >"$mcp_deny_file"
start --mcp --mcp-writes 123 --allow-tool Agent
expect_rc 0
expect_start_argv 'Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' mcp-writes
has out '42 live at 7 (event 9 received and acked) mcp_writes=123'
has calls 'taskr|set|42|mcp_writes=123|env=/'
grep -F 'mcp_writes=123' "$home"/.local/state/herdr-orch/lead-push/42/lead-start-*.log >/dev/null || fail 'missing ask in start log'

for command in start move; do
    new_case "strict $command refuses --mcp-writes before any calls or state"
    run "$command" 42 wA:p1 --worktree "$work" --mcp-writes 123
    expect_rc 2
    has err '--mcp-writes requires a non-strict Claude launch'
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
    [ ! -e "$home/.local/state" ] || fail 'created state'

    new_case "$command refuses a withdrawn owner ask before start or move effects"
    owner_asks='{"id":123,"kind":"ask","data":{"owner":true},"answered_by":124,"withdrawn":true}'
    run "$command" 42 wA:p1 --worktree "$work" --mcp --mcp-writes 123
    expect_rc 2
    has err '--mcp-writes 123: owner ask was withdrawn'
    [ "$(cat "$case_dir/calls")" = 'taskr|asks|--owner|--all|env=/' ] || fail 'made a call beyond the owner ask lookup'
    [ ! -e "$home/.local/state" ] || fail 'created state'

    new_case "$command refuses a malformed MCP write deny file before any calls or state"
    mcp_deny_file="$case_dir/write deny"
    printf '%s\n' 'Edit' >"$mcp_deny_file"
    run "$command" 42 wA:p1 --worktree "$work" --mcp
    expect_rc 2
    has err 'invalid or unreadable MCP write deny file'
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
    [ ! -e "$home/.local/state" ] || fail 'created state'
done

new_case '--plugin turns a listed key true in place and drops strict loading'
start --plugin posthog@claude-plugins-official
expect_rc 0
expect_plugin_start_argv '.enabledPlugins["posthog@claude-plugins-official"] = true' \
    'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''

project_plugin_files() {
    mkdir -p "$work/.claude"
    printf '%s\n' '{"enabledPlugins":{"planetscale@planetscale":true,"posthog@claude-plugins-official":true}}' >"$work/.claude/settings.json"
    printf '%s\n' '{"enabledPlugins":{"example-local@market":true,"posthog@claude-plugins-official":false}}' >"$work/.claude/settings.local.json"
    printf '%s\n' '{"mcpServers":{"example-docs":{"command":"example-docs"},"example-data":{"command":"example-data"}}}' >"$work/.mcp.json"
}

moved_campaign='{"root":{"id":42,"name":"example","role":"orchestrator","status":"open","pane_id":"wA:p1"}}'
old_lead='{"result":{"agents":[{"name":"orch-example","pane_id":"wA:p1","agent_session":{"value":"s1"}}]}}'
move() { run move 42 wA:p1 --worktree "$work" "$@"; }

for command in start move; do
    for servers in one two parent; do
        new_case "$command --mcp-server enables $servers requested names and disables the rest"
        project_plugin_files
        set -- --plugin posthog@claude-plugins-official --mcp-server example-docs
        enabled='["example-docs"]'
        disabled='["example-data"]'
        case $servers in
            two)
                set -- "$@" --mcp-server example-data --mcp-server example-docs
                enabled='["example-data","example-docs"]'
                disabled='[]' ;;
            parent)
                printf '%s\n' '{"mcpServers":{"example-parent":{},"example-other":{}}}' >"$case_dir/.mcp.json"
                set -- --mcp-server example-parent --plugin posthog@claude-plugins-official
                enabled='["example-parent"]'
                disabled='["example-data","example-docs","example-other"]' ;;
        esac
        if [ "$command" = move ]; then
            CAMPAIGN=$moved_campaign AGENTS=$old_lead
            set -- "$@" --no-handover
        fi
        run "$command" 42 wA:p1 --worktree "$work" "$@"
        expect_rc 0
        expect_plugin_start_argv "
            .enabledPlugins[\"planetscale@planetscale\"] = false
            | .enabledPlugins[\"example-local@market\"] = false
            | .enabledPlugins[\"posthog@claude-plugins-official\"] = true
            | .enabledMcpjsonServers = $enabled
            | .disabledMcpjsonServers = $disabled" \
            'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''
    done

    new_case "$command refuses an unknown --mcp-server before any calls or state"
    project_plugin_files
    run "$command" 42 wA:p1 --worktree "$work" --plugin posthog@claude-plugins-official \
        --mcp-server example-docs --mcp-server example-missing
    expect_rc 2
    has err 'unknown --mcp-server NAME: example-missing'
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
    [ ! -e "$home/.local/state" ] || fail 'created state'

    new_case "$command refuses --mcp-server without --plugin before any calls or state"
    run "$command" 42 wA:p1 --worktree "$work" --mcp-server example-docs
    expect_rc 2
    has err '--mcp-server requires --plugin'
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
    [ ! -e "$home/.local/state" ] || fail 'created state'

    new_case "$command refuses --mcp-server with --mcp before any calls or state"
    run "$command" 42 wA:p1 --worktree "$work" --mcp --mcp-server example-docs --plugin posthog@claude-plugins-official
    expect_rc 2
    has err '--mcp-server cannot be used with --mcp'
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
    [ ! -e "$home/.local/state" ] || fail 'created state'

    for bad_server in '' '-server' '--print' 'a b' 'a/b' 'a,b' 'a;b' 'a"b' 'a*b' 'a}b' "$(printf 'caf\303\251')" 'a
b' "$(printf '%0201d' 0)"; do
        new_case "$command refuses invalid --mcp-server NAME before any calls or state"
        run "$command" 42 wA:p1 --worktree "$work" --plugin posthog@claude-plugins-official --mcp-server "$bad_server"
        expect_rc 2
        has err '--mcp-server NAME'
        [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
        [ ! -e "$home/.local/state" ] || fail 'created state'
    done
    new_case "$command refuses --mcp-server without NAME before any calls or state"
    run "$command" 42 wA:p1 --worktree "$work" --plugin posthog@claude-plugins-official --mcp-server
    expect_rc 2
    has err '--mcp-server needs NAME'
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
    [ ! -e "$home/.local/state" ] || fail 'created state'
done

new_case '--mcp-server accepts the name charset and 200-character limit'
long_server=$(printf '%0200d' 0)
jq -cn --arg name "$long_server" '{mcpServers:{"Example_1.2@market:part":{},($name):{}}}' >"$work/.mcp.json"
start --plugin posthog@claude-plugins-official --mcp-server 'Example_1.2@market:part' --mcp-server "$long_server"
expect_rc 0
expect_plugin_start_argv ".enabledPlugins[\"posthog@claude-plugins-official\"] = true | .enabledMcpjsonServers = [\"$long_server\",\"Example_1.2@market:part\"]" \
    'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''

new_case '--plugin disables unrequested project and fixed plugins and project MCP servers in the start worktree'
project_plugin_files
start --plugin posthog@claude-plugins-official
expect_rc 0
expect_plugin_start_argv '
    .enabledPlugins["planetscale@planetscale"] = false
    | .enabledPlugins["example-local@market"] = false
    | .enabledPlugins["posthog@claude-plugins-official"] = true
    | .disabledMcpjsonServers = ["example-data","example-docs"]' \
    'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''

new_case 'default argv stays byte-identical with project plugins and MCP servers present'
project_plugin_files
start
expect_rc 0
expect_start_argv 'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' --strict-mcp-config

new_case '--plugin can explicitly enable the fixed user-scope Slack plugin'
start --plugin slack@slack
expect_rc 0
expect_plugin_start_argv '.enabledPlugins["slack@slack"] = true' \
    'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''

init_project_repo() {
    git -c init.defaultBranch=main init --quiet "$work"
    git -C "$work" -c user.name='Example Author' -c user.email=author@example.com \
        commit --quiet --allow-empty -m 'test fixture'
}

new_case '--plugin reads main-checkout local settings as well as the Git worktree copy'
init_project_repo
main_checkout=$work
work=$case_dir/"linked work ' quoted"
git -C "$main_checkout" worktree add --quiet -b example-linked "$work"
mkdir -p "$main_checkout/.claude" "$work/.claude"
printf '%s\n' '{"enabledPlugins":{"example-main@market":true}}' >"$main_checkout/.claude/settings.local.json"
printf '%s\n' '{"enabledPlugins":{"example-folder@market":true}}' >"$work/.claude/settings.local.json"
start --plugin posthog@claude-plugins-official
expect_rc 0
expect_plugin_start_argv '
    .enabledPlugins["example-folder@market"] = false
    | .enabledPlugins["example-main@market"] = false
    | .enabledPlugins["posthog@claude-plugins-official"] = true' \
    'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''

new_case '--plugin rejects malformed main-checkout local settings before adoption'
init_project_repo
main_checkout=$work
work=$case_dir/linked
git -C "$main_checkout" worktree add --quiet -b example-linked "$work"
mkdir -p "$main_checkout/.claude"
printf '%s\n' '{"enabledPlugins":[]}' >"$main_checkout/.claude/settings.local.json"
start --plugin posthog@claude-plugins-official
expect_rc 2
has err "malformed plugin settings: $main_checkout/.claude/settings.local.json"
[ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
[ ! -e "$home/.local/state" ] || fail 'created state'

new_case '--plugin reads root local settings and collects MCP names above the Git root and through HOME'
work=$home/code/"work ' quoted"
mkdir -p "$work"
init_project_repo
project_root=$work
mkdir -p "$project_root/.claude" "$project_root/sub/leaf"
printf '%s\n' '{"enabledPlugins":{"example-root@market":true}}' >"$project_root/.claude/settings.local.json"
printf '%s\n' '{"mcpServers":{"example-root":{}}}' >"$project_root/.mcp.json"
printf '%s\n' '{"mcpServers":{"example-middle":{},"example-root":{}}}' >"$project_root/sub/.mcp.json"
printf '%s\n' '{"mcpServers":{"example-start":{}}}' >"$project_root/sub/leaf/.mcp.json"
printf '%s\n' '{"mcpServers":{"example-outside":{}}}' >"$case_dir/.mcp.json"
printf '%s\n' '{"mcpServers":{"example-home":{}}}' >"$home/.mcp.json"
work=$project_root/sub/leaf
start --plugin posthog@claude-plugins-official
expect_rc 0
expect_plugin_start_argv '
    .enabledPlugins["example-root@market"] = false
    | .enabledPlugins["posthog@claude-plugins-official"] = true
    | .disabledMcpjsonServers = ["example-home","example-middle","example-outside","example-root","example-start"]' \
    'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''

new_case '--plugin outside Git collects parent MCP names and keeps the start-folder local settings'
mkdir -p "$work/.claude"
printf '%s\n' '{"enabledPlugins":{"example-folder@market":true}}' >"$work/.claude/settings.local.json"
printf '%s\n' '{"mcpServers":{"example-parent":{}}}' >"$case_dir/.mcp.json"
start --plugin posthog@claude-plugins-official
expect_rc 0
expect_plugin_start_argv '
    .enabledPlugins["example-folder@market"] = false
    | .enabledPlugins["posthog@claude-plugins-official"] = true
    | .disabledMcpjsonServers = ["example-parent"]' \
    'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''

for command in start move; do
    for config in .claude/settings.json .claude/settings.local.json .mcp.json; do
        case $config in
            .mcp.json) malformed_field='{"mcpServers":[]}' ;;
            *) malformed_field='{"enabledPlugins":[]}' ;;
        esac
        for malformed in '{' '{} {}' '[]' "$malformed_field"; do
            new_case "$command refuses malformed $config before adoption or start"
            mkdir -p "$work/.claude"
            printf '%s\n' "$malformed" >"$work/$config"
            run "$command" 42 wA:p1 --worktree "$work" --plugin posthog@claude-plugins-official
            expect_rc 2
            case $config in
                .mcp.json) has err "malformed project MCP config: $work/$config" ;;
                *) has err "malformed plugin settings: $work/$config" ;;
            esac
            [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
            [ ! -e "$home/.local/state" ] || fail 'created state'
        done
    done
done

new_case '--plugin adds an unlisted key once, including a repeat'
start --plugin new-plugin@market --plugin new-plugin@market
expect_rc 0
expect_plugin_start_argv '.enabledPlugins["new-plugin@market"] = true' \
    'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''

new_case '--plugin composes multiple names and repeats with MCP, tools, jobs, account and resume'
start --plugin posthog@claude-plugins-official --mcp --allow-tool Agent --jobs \
    --plugin slack@claude-plugins-official --plugin posthog@claude-plugins-official \
    --account example --resume 'sid with spaces'
expect_rc 0
expect_plugin_start_argv '.enabledPlugins["posthog@claude-plugins-official"] = true | .enabledPlugins["slack@claude-plugins-official"] = true' \
    'Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' '' --account example --resume 'sid with spaces'
config=$home/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json
jq -e '.mcpServers | keys == ["taskr","taskr-jobs"]' "$config" >/dev/null || fail 'plugin lost taskr servers'

new_case '--plugin accepts the name charset and 200-character limit'
long_plugin=$(printf '%0200d' 0)
start --plugin 'Example_1.2@market:part' --plugin "$long_plugin"
expect_rc 0
expect_plugin_start_argv ".enabledPlugins[\"Example_1.2@market:part\"] = true | .enabledPlugins[\"$long_plugin\"] = true" \
    'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''

for command in start move; do
    for bad_plugin in '' '-plugin' '--print' 'a b' 'a/b' 'a,b' 'a;b' 'a"b' 'a*b' 'a}b' "$(printf 'caf\303\251')" 'a
b' "$(printf '%0201d' 0)"; do
        new_case "$command refuses invalid --plugin NAME before any calls or state"
        run "$command" 42 wA:p1 --worktree "$work" --plugin "$bad_plugin"
        expect_rc 2
        has err '--plugin NAME'
        [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
        [ ! -e "$home/.local/state" ] || fail 'created state'
    done
    new_case "$command refuses --plugin without NAME before any calls or state"
    run "$command" 42 wA:p1 --worktree "$work" --plugin
    expect_rc 2
    has err '--plugin needs NAME'
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
    [ ! -e "$home/.local/state" ] || fail 'created state'
done

# Each opt-out removes exactly one deny pair; repeated flags compose.
for allowed in Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup; do
    new_case "--allow-tool $allowed keeps only that denied tool"
    start --allow-tool "$allowed"
    expect_rc 0
    case $allowed in
        Agent) denied='Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ;;
        Workflow) denied='Agent ListAgents SendFeedback ReportFindings ScheduleWakeup' ;;
        ListAgents) denied='Agent Workflow SendFeedback ReportFindings ScheduleWakeup' ;;
        SendFeedback) denied='Agent Workflow ListAgents ReportFindings ScheduleWakeup' ;;
        ReportFindings) denied='Agent Workflow ListAgents SendFeedback ScheduleWakeup' ;;
        ScheduleWakeup) denied='Agent Workflow ListAgents SendFeedback ReportFindings' ;;
    esac
    expect_start_argv "$denied" --strict-mcp-config
done

new_case '--mcp and repeated --allow-tool compose with jobs, account and resume'
start --mcp --allow-tool Agent --allow-tool Workflow --allow-tool Agent --jobs --account example --resume 'sid with spaces'
expect_rc 0
expect_start_argv 'ListAgents SendFeedback ReportFindings ScheduleWakeup' '' --account example --resume 'sid with spaces'
config=$home/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json
jq -e '.mcpServers | keys == ["taskr","taskr-jobs"]' "$config" >/dev/null || fail 'MCP opt-out lost taskr servers'

for command in start move; do
    for bad_tool in '' '-Agent' 'Agent name' 'Agent/Workflow' 'Agent,Workflow' 'Agent;Workflow' 'Agent"' 'Agent
Workflow' "$(printf '%0201d' 0)"; do
        new_case "$command refuses invalid --allow-tool NAME before any calls or state"
        run "$command" 42 wA:p1 --worktree "$work" --allow-tool "$bad_tool"
        expect_rc 2
        has err '--allow-tool NAME'
        [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
        [ ! -e "$home/.local/state" ] || fail 'created state'
    done
    new_case "$command refuses --allow-tool without NAME before any calls or state"
    run "$command" 42 wA:p1 --worktree "$work" --allow-tool
    expect_rc 2
    has err '--allow-tool needs NAME'
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
    [ ! -e "$home/.local/state" ] || fail 'created state'
done

new_case '--allow-tool uses literal names and accepts the herdr-launch name charset and length'
start --allow-tool 'Agent*' --allow-tool 'Bash(git:*)' --allow-tool "$(printf '%0200d' 0)"
expect_rc 0
expect_start_argv 'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' --strict-mcp-config

# Every start above ran its pane setup with an inherited Code Mode 1 and proved it became an explicit 0.
new_case 'HERDR_LEAD_CODE_MODE=1 exports Code Mode in the lead pane'
LEAD_CODE_MODE=1 EXPECT_CODE_MODE=1
start --resume 'sid with spaces' --account example
expect_rc 0
has calls 'CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1 && '

for window in 100000 180000 1000000; do
    new_case "HERDR_LEAD_COMPACT_WINDOW=$window sets the lead's autoCompactWindow"
    COMPACT_WINDOW=$window
    start
    expect_rc 0
    has calls "--settings|{\"agentPushNotifEnabled\":false,\"autoMemoryEnabled\":false,\"autoCompactEnabled\":true,\"autoCompactWindow\":$window,\"disableClaudeAiConnectors\":true,\"enabledPlugins\":"
    lacks calls '"autoCompactWindow":250000'
done

for command in start move; do
    for window in 99999 1000001 10000000 abc 0250000 250000.5 -250000 ' 250000' 2.5e5; do
        new_case "$command refuses HERDR_LEAD_COMPACT_WINDOW '$window' before any calls or state"
        COMPACT_WINDOW=$window
        run "$command" 42 wA:p1 --worktree "$work"
        expect_rc 2
        [ "$(cat "$case_dir/err")" = "herdr-lead: HERDR_LEAD_COMPACT_WINDOW must be an integer from 100000 to 1000000 (got '$window')" ] ||
            fail "refusal line: $(cat "$case_dir/err")"
        [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
        [ ! -e "$home/.local/state" ] || fail 'created state'
    done
done

new_case 'jobs start adds a generation-bound server without changing channel or resume argv'
start --jobs --resume 'sid with spaces' --account example
expect_rc 0
config=$home/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json
jq -e '. == {mcpServers:{taskr:{command:"taskr",args:["mcp","--channel","--as","42","--session","7"],env:{TASKR_CHANNEL_DIGEST:"1",TASKR_CHANNEL_DIGEST_HOLD_S:"120"}},"taskr-jobs":{command:"taskr",args:["mcp","--jobs","--as","42","--session","7","--binding","herdr-lead-root-42-gen-7"]}}}' "$config" >/dev/null || fail 'bad jobs config'
[ "$(ls -l "$config" | cut -c 1-10)" = -rw------- ] || fail 'config mode is not 0600'
has calls '--account|example|--resume|sid with spaces|--model|'
expect_start_argv 'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' --strict-mcp-config --account example --resume 'sid with spaces'
has calls "--mcp-config|$config|--dangerously-load-development-channels|server:taskr"
lacks calls 'server:taskr-jobs'
[ "$(cat "$home/.local/state/herdr-orch/lead-push/42/handover-7.md")" = 'handover text' ] || fail 'handover lost'

new_case 'jobs never overwrites a captured generation config'
CONFIG_EXISTS=1
start --jobs
expect_rc 1
[ "$(cat "$home/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json")" = keep ] || fail 'config overwritten'
lacks calls 'herdr|agent|start'

for border in plain boxed json; do
    new_case "narrow development-channel dialog: $border"
    DIALOG=1
    DIALOG_SCREEN='Loading development
channels
❯ 1. I am using this for local development
  2. Exit
Enter to confirm · Esc to cancel'
    if [ "$border" = boxed ]; then
        DIALOG_SCREEN='╭────────────────────╮
│ Loading development│
│ channels           │
│ ❯ 1. I am using this for local │
│ development        │
│   2. Exit          │
│ Enter to confirm · Esc to cancel │
╰────────────────────╯'
    fi
    if [ "$border" = json ]; then
        DIALOG_SCREEN='{"result":{"lines":["│ Loading development│","│ channels           │","❯ 1. I am using this for local development","  2. Exit","Enter to confirm · Esc to cancel"]}}'
    fi
    start
    expect_rc 0
    has calls 'herdr|pane|send-keys|wA:p1|Enter'
done

new_case 'development-channel title stays visible above 40 wrapped lines'
DIALOG=1 DIALOG_TALL=1
DIALOG_SCREEN=$(printf 'Loading development channels\n'; n=0; while [ "$n" -lt 60 ]; do printf 'wrapped dialog content\n'; n=$((n + 1)); done; printf '1. I am using this for local development\nEnter to confirm\n')
start
expect_rc 0
has calls 'herdr|pane|read|wA:p1|--source|visible|--lines|1000'
has calls 'herdr|pane|send-keys|wA:p1|Enter'

new_case 'failed start without development-channel dialog'
DIALOG=1 DIALOG_SCREEN='Unrelated failure'
start
expect_rc 1
has err 'agent start failed without development-channel dialog'
lacks calls 'herdr|pane|send-keys'
lacks calls 'herdr|agent|prompt'

for screen in 'Previous command output: Loading development
channels failed; shell is ready' \
    '{"result":{"lines":["Unrelated failure"],"metadata":"Loading development channels ❯ 1. I am using this for local development Enter to confirm"}}' \
    'Loading development channels' \
    '❯ 1. I am using this for local development' \
    'Loading development channels
❯ 1. I am using this for local development' \
    'Enter to confirm
Loading development channels
❯ 1. I am using this for local development' \
    'Loading development channels
❯ 2. Exit
Enter to confirm · Esc to cancel'; do
    new_case 'failed start refuses incomplete dialog, log or non-visible JSON text'
    DIALOG=1 DIALOG_SCREEN=$screen
    start
    expect_rc 1
    has err 'agent start failed without development-channel dialog'
    lacks calls 'herdr|pane|send-keys'
    lacks calls 'herdr|agent|prompt'
done

# Code Mode consent dialog (README "Code Mode", First start): Enter and Esc both choose No, so no key while it shows.
consent_note="lead start 7: Code Mode consent dialog is waiting in wA:p1: select 'Yes, turn on Code Mode' by hand (README Code Mode, First start)|42"
for mode in answered both both-rev; do
    new_case "Code Mode consent dialog ($mode) gets no key, one note, then one Enter on the channel dialog"
    LEAD_CODE_MODE=1 EXPECT_CODE_MODE=1 DIALOG=1 CONSENT=$mode
    start
    expect_rc 0
    [ ! -f "$case_dir/key-on-consent" ] || fail "sent a key to the consent dialog: $(cat "$case_dir/key-on-consent")"
    [ "$(cat "$case_dir/notes")" = "$consent_note" ] || fail "notes: $(cat "$case_dir/notes" 2>/dev/null)"
    [ "$(grep -c 'herdr|pane|send-keys|wA:p1|Enter' "$case_dir/calls")" = 1 ] || fail 'did not send exactly one Enter'
    has out "herdr-lead: $(printf '%s' "$consent_note" | sed 's/|42$//')"
    has out 'herdr-lead: answered the development-channel dialog'
    has out 'herdr-lead: 42 live at 7'
done

new_case 'Code Mode consent dialog still waiting after 600 s fails with the hand step and sends no key'
LEAD_CODE_MODE=1 EXPECT_CODE_MODE=1 DIALOG=1 CONSENT=stuck
start
expect_rc 1
has err "step 6 failed: Code Mode consent dialog still waiting in wA:p1 after 600 s: select 'Yes, turn on Code Mode' by hand (README Code Mode, First start)"
lacks calls 'herdr|pane|send-keys'
lacks calls 'herdr|agent|prompt'
[ "$(cat "$case_dir/notes")" = "$consent_note" ] || fail "notes: $(cat "$case_dir/notes" 2>/dev/null)"

new_case 'Code Mode consent dialog after a failed pane read still gets no key; one Enter on the channel dialog'
LEAD_CODE_MODE=1 EXPECT_CODE_MODE=1 DIALOG=1 CONSENT=fail-read
start
expect_rc 0
[ ! -f "$case_dir/key-on-consent" ] || fail "sent a key to the consent dialog: $(cat "$case_dir/key-on-consent")"
[ "$(cat "$case_dir/notes")" = "$consent_note" ] || fail "notes: $(cat "$case_dir/notes" 2>/dev/null)"
[ "$(grep -c 'herdr|pane|send-keys|wA:p1|Enter' "$case_dir/calls")" = 1 ] || fail 'did not send exactly one Enter'
has out 'herdr-lead: answered the development-channel dialog'

new_case 'Code Mode consent dialog then failed reads up to the deadline fails with the consent reason'
LEAD_CODE_MODE=1 EXPECT_CODE_MODE=1 DIALOG=1 CONSENT=fail-forever
start
expect_rc 1
has err "step 6 failed: Code Mode consent dialog still waiting in wA:p1 after 600 s: select 'Yes, turn on Code Mode' by hand (README Code Mode, First start)"
lacks calls 'herdr|pane|send-keys'
lacks calls 'herdr|agent|wait|orch-example|--until|idle'
lacks calls 'herdr|agent|prompt'
[ "$(cat "$case_dir/notes")" = "$consent_note" ] || fail "notes: $(cat "$case_dir/notes" 2>/dev/null)"

new_case 'Code Mode consent dialog seen again after a read without it keeps its 600 s'
LEAD_CODE_MODE=1 EXPECT_CODE_MODE=1 DIALOG=1 CONSENT=flicker
start
expect_rc 1
has err "step 6 failed: Code Mode consent dialog still waiting in wA:p1 after 600 s: select 'Yes, turn on Code Mode' by hand (README Code Mode, First start)"
lacks calls 'herdr|pane|send-keys'
# The date stub adds 30 s per call: 600 s from the first sighting takes more than 10 reads, a 90 s window 4.
[ "$(cat "$case_dir/pane-reads")" -gt 10 ] || fail "failed after $(cat "$case_dir/pane-reads") reads, before 600 s"
[ "$(cat "$case_dir/notes")" = "$consent_note" ] || fail "notes: $(cat "$case_dir/notes" 2>/dev/null)"

new_case 'Code Mode consent and channel dialogs both answered by hand: no key, the idle wait decides'
LEAD_CODE_MODE=1 EXPECT_CODE_MODE=1 DIALOG=1 CONSENT=by-hand
start
expect_rc 0
lacks calls 'herdr|pane|send-keys'
has calls 'herdr|agent|wait|orch-example|--until|idle|--timeout|90000'
[ "$(cat "$case_dir/notes")" = "$consent_note" ] || fail "notes: $(cat "$case_dir/notes" 2>/dev/null)"

new_case 'Code Mode channel dialog alone gets one Enter and no consent note'
LEAD_CODE_MODE=1 EXPECT_CODE_MODE=1 DIALOG=1
start
expect_rc 0
[ "$(grep -c 'herdr|pane|send-keys|wA:p1|Enter' "$case_dir/calls")" = 1 ] || fail 'did not send exactly one Enter'
[ ! -f "$case_dir/notes" ] || fail "unexpected note: $(cat "$case_dir/notes")"
lacks calls 'sleep|3'

new_case 'without Code Mode the consent text is not looked for'
DIALOG=1 CONSENT=stuck
start
expect_rc 1
has err 'agent start failed without development-channel dialog'
lacks calls 'herdr|pane|send-keys'
[ ! -f "$case_dir/notes" ] || fail "unexpected note: $(cat "$case_dir/notes")"

new_case 'private lane replaces public lead defaults'
mkdir -p "$home/.config/herdr-fleet"
printf '%s\n' '{"custom":{"kind":"claude","model":"synthetic-claude","effort":"medium","prefixes":["orch"]}}' >"$home/.config/herdr-fleet/lanes.json"
start --lane custom
expect_rc 0
has calls '--model|synthetic-claude|--effort|medium'

new_case 'private replacement does not fall back for missing lane'
mkdir -p "$home/.config/herdr-fleet"
printf '%s\n' '{}' >"$home/.config/herdr-fleet/lanes.json"
start
expect_rc 2
[ ! -s "$case_dir/calls" ] || fail 'invalid table made control-plane calls'

for first_model in 'bad model' good-model; do
    new_case 'two-document lane table fails before control-plane calls'
    mkdir -p "$home/.config/herdr-fleet"
    printf '%s\n' "{\"custom\":{\"kind\":\"claude\",\"model\":\"$first_model\",\"effort\":\"medium\",\"prefixes\":[\"orch\"]}}" \
        '{"custom":{"kind":"claude","model":"good-model","effort":"medium","prefixes":["orch"]}}' >"$home/.config/herdr-fleet/lanes.json"
    start --lane custom
    expect_rc 2
    [ ! -s "$case_dir/calls" ] || fail 'JSON stream made control-plane calls'
done

# The shared forecast reader gets schema 2 from the fake installed Codator.
lead_usage() {
    python3 - "$home" "$1" "$2" "${3:-available}" <<'STATUS'
import datetime, json, pathlib, sys

home, week, hours, state = sys.argv[1:]
hours = float(hours)
reset = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(hours=hours)
used = float(week) if hours > 0 else None
window = dict(label="Weekly (all models)", used_percent=used, resets_at=reset.isoformat())
row = dict(account="example", provider="claude", state="available" if state == "available" else "unknown",
           launchable=state == "available", windows=[window] if state == "available" else [],
           last_good_windows=[dict(window, stale_display=True)] if state == "stale" else [])
(pathlib.Path(home) / "status.json").write_text(json.dumps(dict(schema_version=2, accounts=[row])))
STATUS
}
for command in start move; do
    new_case "$command refuses an account that would empty before reset without control-plane calls"
    lead_usage 90 48
    run "$command" 42 wA:p1 --worktree "$work" --account example
    expect_rc 2
    has out 'account=example week_left=10.0 burn='
    has out ' hours_to_empty='
    has out ' hours_to_reset='
    has err 'account would empty before reset; choose another --account or use --account-override REASON'
    [ "$(grep -c 'account=example ' "$case_dir/out")" = 1 ] || fail 'forecast line count'
    [ ! -s "$case_dir/calls" ] || fail 'refusal called taskr, herdr or a Codator launch command'
    [ "$(cat "$case_dir/calls.status")" = 'status --json --model claude-opus-5-5 claude' ] || fail 'wrong status query'
    [ ! -e "$home/.local/state" ] || fail 'created lead state before refusal'

    new_case "$command includes the added lead in the refusal forecast"
    lead_usage 50 82
    run "$command" 42 wA:p1 --worktree "$work" --account example
    expect_rc 2
    has out 'account=example week_left=50.0 burn='
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'

    for reason in '' '   '; do
        new_case "$command refuses empty override reason before control-plane calls"
        run "$command" 42 wA:p1 --worktree "$work" --account example --account-override "$reason"
        expect_rc 2
        [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
    done
    new_case "$command refuses override without --account"
    run "$command" 42 wA:p1 --worktree "$work" --account-override 'finish a short handover'
    expect_rc 2
    has err '--account-override requires --account NAME'
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'

    new_case "$command refuses missing override reason"
    run "$command" 42 wA:p1 --worktree "$work" --account example --account-override
    expect_rc 2
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
done

new_case 'multiline account override reason is refused before any calls'
start --account example --account-override "$(printf 'two\nlines')"
expect_rc 2
[ "$(cat "$case_dir/err")" = 'herdr-lead: --account-override REASON must be a single line' ] || fail 'wrong multiline override refusal'
[ ! -s "$case_dir/calls" ] || fail 'multiline override made a control-plane call'

new_case 'safe account prints forecast and starts, using raw quota despite reserve'
lead_usage 10 48
mkdir -p "$home/.config/herdr-fleet"
printf '%s\n' '{"protect":["example"],"reserve":95}' >"$home/.config/herdr-fleet/accounts.json"
start --account example
expect_rc 0
has out 'account=example week_left=90.0 burn='
has out ' hours_to_empty='
has out ' hours_to_reset='
has calls '--|--account|example|--model|'

new_case 'account override prints its reason and starts the risky account'
lead_usage 90 48
start --account example --account-override 'finish a short handover'
expect_rc 0
has out 'account=example week_left=10.0 burn='
has out ' override=finish a short handover'
has calls '--|--account|example|--model|'
lacks calls '--account-override'
grep -F 'override=finish a short handover' "$home/.local/state/herdr-orch/lead-push/42/"lead-start-*.log >/dev/null || fail 'override missing from step log'

new_case 'existing consent taskr note includes the account override reason'
lead_usage 90 48
LEAD_CODE_MODE=1 EXPECT_CODE_MODE=1 DIALOG=1 CONSENT=answered
start --account example --account-override 'finish a short handover'
expect_rc 0
has notes '; account override: finish a short handover|42'

for forecast_state in missing stale unusable malformed passed-reset; do
    new_case "account guard proceeds with unknown forecast: $forecast_state"
    case $forecast_state in
        missing) ;;
        stale) lead_usage 90 48 stale ;;
        unusable) lead_usage 90 48 unknown ;;
        malformed) printf '{broken' >"$home/status.json" ;;
        passed-reset) lead_usage 90 -1 ;;
    esac
    start --account example
    expect_rc 0
    has out 'account=example week_left=unknown burn=unknown hours_to_empty=unknown hours_to_reset=unknown'
    has calls '--|--account|example|--model|'
done

new_case 'account guard is visibly skipped without --account'
start
expect_rc 0
has out 'account guard skipped (no --account)'

new_case 'resume puts account first and keeps the session'
start --resume saved-session --account example
expect_rc 0
has calls '--|--account|example|--resume|saved-session|--model|claude-opus-5-5'

new_case 'fresh start pins an account without a resume'
start --account example
expect_rc 0
has calls '--|--account|example|--model|claude-opus-5-5'
lacks calls '--resume'

for bad in -lead 'two words' 'a.b' x123456789012345678901234567890123456789012345678; do
    new_case "account name '$bad' refused before any calls"
    start --account "$bad"
    expect_rc 2
    has err '--account needs one valid name'
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
    [ ! -e "$home/.local/state" ] || fail 'created state'
done

new_case 'account without Codator refused before any calls'
rm -f "$home/.local/bin/codator"
start --account example
expect_rc 2
has err '--account requires Codator'
[ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'

new_case 'resume without an account refused before any calls'
start --resume saved-session
expect_rc 2
has err '--resume needs a nonempty SID (not null) and --account NAME'
[ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'

new_case 'live check waits while the successor drains an inbox backlog'
ACKS='1 2 3 4 5 6 7 8 8 9'
start
expect_rc 0
has out 'herdr-lead: check event 9 waits behind 2 unacked events'
has out 'herdr-lead: 42 live at 7 (event 9 received and acked)'

new_case 'live check still fails when acks stop advancing'
ACKS='1 2 3'
start
expect_rc 1
has err 'check event was not received and acked within 360 s (acked through 3; backlog 2)'
# The fake clock adds 30 s per date call; 14 inbox reads mean a 360 s ack extension (240 s gives 10).
[ "$(cat "$case_dir/inbox-reads")" = 14 ] || fail 'ack extension is not 360 s'
has err 'within 360 s (acked through 3; backlog 2) (check event 9: not acked; event 9 received)'
has calls 'taskr|close|43|--outcome|abandoned'
has err 'herdr-lead: closed check task 43 as abandoned'
lacks calls 'taskr|close|43|--outcome|accepted'

# The session acked the check from its inbox before the digest hold pushed it; a later push proves the channel.
later_push='{"attempts":[{"event_id":8,"session_gen":7,"received_at":"now"},{"event_id":9,"session_gen":7,"received_at":null},{"event_id":12,"session_gen":7,"received_at":"now"}]}'
new_case 'live check passes on an inbox ack and a later received push'
DELIVERIES=$later_push
start
expect_rc 0
has out 'herdr-lead: 42 live at 7 (event 9 acked; later event 12 received)'
has calls 'taskr|close|43|--outcome|accepted'
lacks calls 'abandoned'

new_case 'live check refuses a later received push while the check is unacked'
DELIVERIES=$later_push ACK=8
start
expect_rc 1
has err 'check event was not received and acked within 360 s (acked through 8; backlog 0) (check event 9: not acked; event 12 received)'
has calls 'taskr|close|43|--outcome|abandoned'
has err 'herdr-lead: closed check task 43 as abandoned'

new_case 'a signal during step 8 closes the check task as abandoned once'
ACK=8 SIGNAL_IN_CHECK=1
start
expect_rc 1
has err 'step 8 failed: interrupted (check event 9: not acked; event 9 received)'
[ "$(grep -c 'taskr|close|43' "$case_dir/calls")" = 1 ] || fail 'did not close the check task exactly once'
has calls 'taskr|close|43|--outcome|abandoned'
has err 'herdr-lead: closed check task 43 as abandoned'

new_case 'a failed accepted close is followed by one abandoned close'
CLOSE_FAIL=accepted
start
expect_rc 1
has err 'step 8 failed: close check task (inspect before retry)'
[ "$(grep 'taskr|close|43' "$case_dir/calls" | cut -d '|' -f 5 | tr '\n' ' ')" = 'accepted abandoned ' ] || fail 'closes were not accepted then abandoned'
has err 'herdr-lead: closed check task 43 as abandoned'

new_case 'a failed abandon close is reported, not hidden'
ACK=8 FAIL='taskr close'
start
expect_rc 1
has err 'herdr-lead: could not close check task 43: run taskr close 43 --outcome abandoned'

for mode in unreceived unacked wrong-generation earlier-receipt later-old-generation wrong-holder; do
    new_case "live check refuses $mode"
    state='acked without a receipt at generation 7'
    case $mode in
        unreceived) RECEIVED=null ;;
        unacked) ACK=8 state='not acked; event 9 received' ;;
        wrong-generation) DELIVERY_GEN=6 ;;
        later-old-generation) DELIVERIES='{"attempts":[{"event_id":9,"session_gen":7,"received_at":null},{"event_id":12,"session_gen":6,"received_at":"now"}]}' ;;
        earlier-receipt) DELIVERIES='{"attempts":[{"event_id":8,"session_gen":7,"received_at":"now"},{"event_id":9,"session_gen":7,"received_at":null}]}' ;;
        wrong-holder) HOLDER=other ;;
    esac
    start
    expect_rc 1
    lacks calls 'taskr|close|43|--outcome|accepted'
    if [ "$mode" = wrong-holder ]; then
        # No check task exists yet: nothing to close.
        lacks calls 'taskr|close'
    else
        has err "(check event 9: $state)"
        has calls 'taskr|close|43|--outcome|abandoned'
        has err 'herdr-lead: closed check task 43 as abandoned'
    fi
    has err 'ROOT=42 GEN=7 pane=wA:p1 mcp_config='
    # The fake clock adds 30 s per date call; 10 delivery reads mean a 360 s deadline (240 s gives 6).
    # wrong-holder fails before it reads deliveries.
    [ "$mode" = wrong-holder ] || [ "$(grep -c 'delivery|ls' "$case_dir/calls")" = 10 ] || fail 'check deadline is not 360 s'
done

new_case 'move --lane starts the successor on a hub-only lane'
CAMPAIGN=$moved_campaign AGENTS=$old_lead
mkdir -p "$home/.config/herdr-fleet"
printf '%s\n' '{"custom":{"kind":"claude","model":"example-hub","effort":"medium","prefixes":["hub"]}}' >"$home/.config/herdr-fleet/lanes.json"
move --lane custom --no-handover
expect_rc 0
has calls '--model|example-hub|--effort|medium'
lacks calls '--model|claude-opus-5-5'

new_case 'move pins an account without a resume'
CAMPAIGN=$moved_campaign AGENTS=$old_lead
move --account example --no-handover
expect_rc 0
has calls '--|--account|example|--model|claude-opus-5-5'
lacks calls '--resume'

new_case 'move override prints the reason before handover and permits the move'
CAMPAIGN=$moved_campaign AGENTS=$old_lead
lead_usage 90 48
move --account example --account-override 'finish a short handover'
expect_rc 0
has out 'account=example week_left=10.0 burn='
has out ' override=finish a short handover'
has calls 'taskr handover --as 42'
has calls 'herdr|pane|send-keys|wA:p1|esc|ctrl+c|ctrl+c'
has calls '--|--account|example|--model|'
lacks calls '--account-override'

new_case 'move without account prints guard skipped'
CAMPAIGN=$moved_campaign AGENTS=$old_lead
move --no-handover
expect_rc 0
has out 'account guard skipped (no --account)'

new_case 'move with a missing snapshot prints unknown and proceeds'
CAMPAIGN=$moved_campaign AGENTS=$old_lead
move --account example --no-handover
expect_rc 0
has out 'account=example week_left=unknown burn=unknown hours_to_empty=unknown hours_to_reset=unknown'

new_case 'jobs move carries opt-in through the stop and new generation render'
CAMPAIGN=$moved_campaign AGENTS=$old_lead
move --jobs --no-handover
expect_rc 0
has calls 'herdr|pane|send-keys|wA:p1|esc|ctrl+c|ctrl+c'
config=$home/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json
jq -e '.mcpServers | keys == ["taskr","taskr-jobs"] and .["taskr-jobs"].args == ["mcp","--jobs","--as","42","--session","7","--binding","herdr-lead-root-42-gen-7"]' "$config" >/dev/null || fail 'move lost jobs identity'
jq -e '.mcpServers.taskr.env == {TASKR_CHANNEL_DIGEST:"1",TASKR_CHANNEL_DIGEST_HOLD_S:"120"} and (.mcpServers["taskr-jobs"] | has("env") | not)' "$config" >/dev/null || fail 'jobs move lost digest env or added env to taskr-jobs'
expect_start_argv 'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' --strict-mcp-config

new_case 'move carries MCP and tool opt-outs into the new generation'
CAMPAIGN=$moved_campaign AGENTS=$old_lead
move --mcp --allow-tool ScheduleWakeup --allow-tool ListAgents --no-handover
expect_rc 0
expect_start_argv 'Agent Workflow SendFeedback ReportFindings' ''

new_case 'move carries repeated plugins into the new generation'
CAMPAIGN=$moved_campaign AGENTS=$old_lead
move --plugin posthog@claude-plugins-official --plugin new-plugin@market \
    --plugin new-plugin@market --no-handover
expect_rc 0
expect_plugin_start_argv '.enabledPlugins["posthog@claude-plugins-official"] = true | .enabledPlugins["new-plugin@market"] = true' \
    'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''
has calls 'herdr|pane|send-keys|wA:p1|esc|ctrl+c|ctrl+c'

new_case 'move carries selected project MCP servers through the predecessor stop'
CAMPAIGN=$moved_campaign AGENTS=$old_lead
project_plugin_files
move --plugin posthog@claude-plugins-official --mcp-server example-docs --no-handover
expect_rc 0
expect_plugin_start_argv '
    .enabledPlugins["planetscale@planetscale"] = false
    | .enabledPlugins["example-local@market"] = false
    | .enabledPlugins["posthog@claude-plugins-official"] = true
    | .enabledMcpjsonServers = ["example-docs"]
    | .disabledMcpjsonServers = ["example-data"]' \
    'Agent Workflow ListAgents SendFeedback ReportFindings ScheduleWakeup' ''
has calls 'herdr|pane|send-keys|wA:p1|esc|ctrl+c|ctrl+c'

new_case 'move asks for a handover, stops the predecessor, then starts'
CAMPAIGN=$moved_campaign AGENTS=$old_lead
move
expect_rc 0
# Both handover reads start at the generation (7), which the expired lease's generation (2) bounds (W5421).
[ "$(grep -c '^taskr|log|42|--since|7|--limit|0|env=/$' "$case_dir/calls")" = 2 ] || fail 'move did not bound both handover reads at the generation'
has calls 'taskr|log|42|--since|1|--limit|0|env=/'
lacks calls 'taskr|log|42|--limit|0|'
lacks calls 'taskr|campaign|'
has calls 'herdr|agent|prompt|orch-example|'
has calls 'taskr handover --as 42'
has calls 'Session timers to re-arm: each CronCreate job or background loop you armed'
has calls 'herdr|agent|wait|wA:p1|--until|idle|--timeout|120000'
has calls 'herdr|pane|send-keys|wA:p1|esc|ctrl+c|ctrl+c'
has out 'herdr-lead: move: handover event 9 recorded'
has out 'herdr-lead: 42 live at 7 (event 9 received and acked)'
[ "$(grep -c 'taskr|adopt' "$case_dir/calls")" = 1 ] || fail 'adopted twice'
[ -n "$(grep -n 'taskr handover' "$case_dir/calls" | head -1)" ] || fail 'no handover prompt'
[ "$(grep -n 'send-keys|wA:p1|esc' "$case_dir/calls" | cut -d: -f1)" -lt "$(grep -n 'taskr|adopt' "$case_dir/calls" | cut -d: -f1)" ] || fail 'adopted before stopping'
grep -F 'move: handover event 9 recorded' "$home/.local/state/herdr-orch/lead-push/42/"lead-start-*.log >/dev/null || fail 'start log misses move lines'
jq -e '.mcpServers == {taskr:{command:"taskr",args:["mcp","--channel","--as","42","--session","7"],env:{TASKR_CHANNEL_DIGEST:"1",TASKR_CHANNEL_DIGEST_HOLD_S:"120"}}}' "$home/.local/state/herdr-orch/lead-push/42/taskr-mcp-7.json" >/dev/null || fail 'move config lacks digest env'

new_case 'move without a recorded handover stops nothing'
CAMPAIGN=$moved_campaign AGENTS=$old_lead NO_HANDOVER=1
move
expect_rc 1
has err 'orch-example recorded no handover; nothing was stopped'
lacks calls 'herdr|pane|send-keys'
lacks calls 'taskr|adopt'

new_case 'move --no-handover skips the prompt'
CAMPAIGN=$moved_campaign AGENTS=$old_lead
move --no-handover
expect_rc 0
lacks calls 'taskr handover --as 42'
has calls 'herdr|pane|send-keys|wA:p1|esc|ctrl+c|ctrl+c'

new_case 'move fails when the predecessor keeps running'
CAMPAIGN=$moved_campaign AGENTS=$old_lead STOP_IGNORED=1
move --no-handover
expect_rc 1
has err 'orch-example still runs in wA:p1 after 120 s'
[ "$(grep -c 'herdr|pane|send-keys|wA:p1|ctrl+c|ctrl+c' "$case_dir/calls")" = 1 ] || fail 'did not resend ctrl+c once'
lacks calls 'taskr|adopt'

new_case 'move validates a busy destination before the handover or stop'
CAMPAIGN=$moved_campaign AGENTS=$old_lead BUSY=wA:p3
run move 42 wA:p3 --worktree "$work"
expect_rc 1
has err 'target pane is not at its shell prompt'
lacks calls 'taskr handover --as 42'
lacks calls 'herdr|pane|send-keys'
run move 42 wA:p3 --worktree "$work" --no-handover
expect_rc 1
has err 'target pane is not at its shell prompt'
lacks calls 'herdr|pane|send-keys'
lacks calls 'taskr|adopt'

new_case 'move to another pane checks its host before the stop'
CAMPAIGN=$moved_campaign AGENTS=$old_lead ENV_BAD=1
run move 42 wA:p3 --worktree "$work" --no-handover
expect_rc 1
has err 'target is not on this host'
lacks calls 'herdr|pane|send-keys'

new_case 'move refuses an unrelated agent in the recorded pane'
CAMPAIGN=$moved_campaign AGENTS='{"result":{"agents":[{"name":"worker-unrelated","pane_id":"wA:p1"}]}}'
move
expect_rc 1
has err 'wA:p1 runs worker-unrelated (session unknown), not the lead of root 42; nothing was sent to it'
lacks calls 'herdr|agent|prompt'
move --no-handover
expect_rc 1
has err 'not the lead of root 42'
lacks calls 'herdr|pane|send-keys'
lacks calls 'taskr|adopt'

new_case 'move refuses predecessor-pane and a root without a pane'
move --predecessor-pane wA:p2
expect_rc 2
move
expect_rc 1
has err 'root has no recorded lead pane to move from'
lacks calls 'taskr|adopt'

new_case 'stop waits for a live lease to expire'
CAMPAIGN=$moved_campaign AGENTS=$old_lead LEASE=live
run stop 42 wA:p1
expect_rc 1
has err 'predecessor lease is still live after 120 s'
LEASE=
run stop 42 wA:p1
expect_rc 0
has out 'herdr-lead: wA:p1 is at its shell prompt and the lease of 42 is free'

new_case 'stop confirms the exit-and-stop-tasks modal'
CAMPAIGN=$moved_campaign AGENTS=$old_lead EXIT_MODAL=1
run stop 42 wA:p1
expect_rc 0
has calls 'herdr|pane|send-keys|wA:p1|esc|ctrl+c|ctrl+c'
has calls 'herdr|pane|read|wA:p1|--source|visible|--lines|1000'
has calls 'herdr|pane|send-keys|wA:p1|Enter'
has out 'answered the exit-and-stop-tasks dialog'
[ "$(grep -c 'herdr|pane|send-keys|wA:p1|Enter' "$case_dir/calls")" = 1 ] || fail 'exit modal answered more than once'

new_case 'stop answers a persistent exit modal once and still retries stop keys'
CAMPAIGN=$moved_campaign AGENTS=$old_lead EXIT_MODAL=persistent
run stop 42 wA:p1
expect_rc 1
has err 'orch-example still runs in wA:p1 after 120 s'
[ "$(grep -c 'herdr|pane|send-keys|wA:p1|Enter' "$case_dir/calls")" = 1 ] || fail 'persistent exit modal answered more than once'
[ "$(grep -c 'herdr|pane|send-keys|wA:p1|ctrl+c|ctrl+c' "$case_dir/calls")" = 1 ] || fail 'modal skipped stop retry'

new_case 'stop recognises wrapped exit options'
CAMPAIGN=$moved_campaign AGENTS=$old_lead EXIT_MODAL=wrapped
run stop 42 wA:p1
expect_rc 0
has calls 'herdr|pane|send-keys|wA:p1|Enter'

new_case 'stop ignores a quoted exit option and still retries stop keys'
CAMPAIGN=$moved_campaign AGENTS=$old_lead STOP_IGNORED=1 DIALOG_SCREEN='Previous output: Exit code 1; run in background; Stay informed'
run stop 42 wA:p1
expect_rc 1
lacks calls 'herdr|pane|send-keys|wA:p1|Enter'
[ "$(grep -c 'herdr|pane|send-keys|wA:p1|ctrl+c|ctrl+c' "$case_dir/calls")" = 1 ] || fail 'quoted option skipped stop retry'

new_case 'stop refuses a pane that is not the recorded root pane'
CAMPAIGN=$moved_campaign AGENTS=$old_lead
run stop 42 wA:p9
expect_rc 1
lacks calls 'herdr|pane|send-keys'

new_case 'stop refuses an unrelated agent in the recorded pane'
CAMPAIGN=$moved_campaign AGENTS='{"result":{"agents":[{"name":"worker-unrelated","pane_id":"wA:p1"}]}}'
run stop 42 wA:p1
expect_rc 1
has err 'wA:p1 runs worker-unrelated (session unknown), not the lead of root 42'
lacks calls 'herdr|pane|send-keys'

new_case 'stop rechecks the lead session right before its keys'
CAMPAIGN=$moved_campaign AGENTS=$old_lead
AGENTS_AFTER_WAIT='{"result":{"agents":[{"name":"orch-example","pane_id":"wA:p1","agent_session":{"value":"s2"}}]}}'
run stop 42 wA:p1
expect_rc 1
has calls 'herdr|agent|wait|wA:p1|--until|idle'
has err 'wA:p1 runs orch-example (session s2), not the lead of root 42'
lacks calls 'herdr|pane|send-keys'

new_case 'stop --session names the hub to stop, whatever its name'
CAMPAIGN=$moved_campaign AGENTS='{"result":{"agents":[{"name":null,"pane_id":"wA:p1","agent_session":{"value":"s1"}}]}}'
run stop 42 wA:p1 --session s9
expect_rc 1
has err 'wA:p1 runs an unnamed agent (session s1), not the lead of root 42'
lacks calls 'herdr|pane|send-keys'
run stop 42 wA:p1 --session s1
expect_rc 0
has calls 'herdr|pane|send-keys|wA:p1|esc|ctrl+c|ctrl+c'

new_case 'stop and move refuse a root adopted on another host'
CAMPAIGN='{"root":{"id":42,"name":"example","role":"orchestrator","status":"open","pane_id":"wA:p1","host":"other.example.com"}}'
AGENTS=$old_lead
run stop 42 wA:p1
expect_rc 1
has err 'root 42 was adopted on other.example.com, not this host'
move --no-handover
expect_rc 1
has err 'root 42 was adopted on other.example.com, not this host'
lacks calls 'herdr|pane|send-keys'
CALLER_HOST=other.example.com
run stop 42 wA:p1
expect_rc 0
CAMPAIGN=$moved_campaign
run stop 42 wA:p1
expect_rc 1
has err 'root 42 was adopted on the ledger host, not this host (other.example.com)'

new_case 'check live'
LEASE=live
run check 42
expect_rc 0
has out live

for process in dropped flag channels other-generation; do
    new_case "check process $process"
    LEASE=live PROCESS=$process
    run check 42
    [ -f "$case_dir/awk-env-checked" ] || fail 'check did not keep the config out of helper argv'
    if [ "$process" = dropped ]; then
        expect_rc 1
        has out push-dropped
        has out 'herdr-lead move 42'
        has out '--resume'
        [ "$(wc -l <"$case_dir/out")" -eq 2 ] || fail 'expected status and repair line'
    else
        expect_rc 0
        has out live
    fi
done

new_case 'check free is stale'
run check 42
expect_rc 1
has out stale

new_case 'check old generation is stale'
LEASE=live LEASE_GEN=6
run check 42
expect_rc 1
has out stale

new_case 'check unreadable is unknown'
FAIL='taskr consumer'
run check 42
expect_rc 2
has out unknown

new_case 'check malformed is unknown'
LEASE=bad
run check 42
expect_rc 2
has out unknown
# Session cap: idle lists worker lanes inactive 12 h or more, or whose session read 150 M tokens or more,
# and writes nothing.
stamp() { jq -nr --argjson h "$1" 'now - $h * 3600 | strftime("%Y-%m-%dT%H:%M:%S.123Z")'; }
# A Claude session of $2 tokens: message m1 is written over two lines and must count once.
claude_session() {
    dir=$home/claude/projects/-work
    mkdir -p "$dir"
    jq -nc --argjson t "$2" '($t / 2 | floor) as $a | ($t / 4 | floor) as $b
        | {type:"user",message:{role:"user"}},
          ({type:"assistant",message:{id:"m1",usage:{input_tokens:1,cache_read_input_tokens:$a,cache_creation_input_tokens:$b,output_tokens:9}}} | ., .),
          {type:"assistant",message:{id:"m2",usage:{input_tokens:($t - $a - $b - 1),output_tokens:9}}}' >"$dir/sess-$1.jsonl"
}
# A Codex rollout whose last token_count totals $2 input tokens.
codex_session() {
    dir=$home/codex/sessions/2026/11/01
    mkdir -p "$dir"
    jq -nc --argjson t "$2" '{type:"session_meta",payload:{id:"sess-x"}},
        {type:"event_msg",payload:{type:"token_count",info:{total_token_usage:{input_tokens:1,cached_input_tokens:1}}}},
        {type:"event_msg",payload:{type:"token_count",info:null}},
        {type:"event_msg",payload:{type:"token_count",info:{total_token_usage:{input_tokens:$t,cached_input_tokens:1}}}}' \
        >"$dir/rollout-2026-11-01T00-00-00-sess-$1.jsonl"
}
# Each spec is ID:NAME:ROLE:AGE_HOURS:SESSION[:HOST]; SESSION is cTOKENS (Claude), xTOKENS (Codex),
# o (OpenCode), m (Claude, file missing) or n (no launch).
idle_fixture() {
    [ $# -gt 0 ] || set -- 51:impl:implementer:13:c1000 52:fresh:implementer:11:c1000 53:prompted:implementer:13:c1000 \
        54:lead:orchestrator:13:c1000 55:sub:sub-orchestrator:13:c1000 56:check:gate:13:c1000
    printf '{"lanes":[' >"$case_dir/campaign"
    sep=
    for spec; do
        IFS=: read -r id lname lrole age session lhost <<SPEC
$spec
SPEC
        printf '%s{"id":%s,"name":"%s","role":"%s","status":"open","host":"%s"}' "$sep" "$id" "$lname" "$lrole" "$lhost" >>"$case_dir/campaign"
        sep=,
        case $session in
            c*) provider=claude; claude_session "$id" "${session#c}" ;;
            x*) provider=codex; codex_session "$id" "${session#x}" ;;
            o) provider=opencode ;;
            m) provider=claude ;;
        esac
        native=$home/$provider
        {
            # An older launch of another provider is not the current one.
            [ "$session" = n ] || printf '{"record":"launch","id":1,"task_id":%s,"provider":"codex","native_home":"/missing","session_ref":"old"}\n%s\n' \
                "$id" "$(printf '{"record":"launch","id":2,"task_id":%s,"provider":"%s","native_home":"%s","session_ref":"sess-%s"}' "$id" "$provider" "$native" "$id")"
            printf '{"record":"event","id":%s0,"kind":"note","created_at":"%s"}\n' "$id" "$(stamp "$age")"
            # The prompt is newer steering text and resets the clock.
            [ "$id" != 53 ] || printf '{"record":"event","id":%s1,"kind":"prompt","created_at":"%s"}\n' "$id" "$(stamp 1)"
        } >"$case_dir/log-$id"
    done
    printf ']}\n' >>"$case_dir/campaign"
}
read_only() {
    if grep -v '^taskr|campaign|50|env=/$' "$case_dir/calls" | grep -v '^taskr|glance|env=/$' |
        grep -v '^taskr|log|[56][0-9]|--limit|1|env=/$' | grep . >/dev/null; then
        fail "idle made a non-read call: $(cat "$case_dir/calls")"
    fi
    [ ! -e "$home/.local/state" ] || fail 'idle created state'
}
out_is() { [ "$(cat "$case_dir/out")" = "$1" ] || fail "out: $(cat "$case_dir/out")"; }

new_case 'idle lists only a worker lane inactive 12 h or more'
idle_fixture
run idle 50
expect_rc 0
out_is 'idle 51 impl implementer 13 last_event=510 tokens=1000 reason=inactive'
read_only

new_case 'idle --hours 1 lowers the threshold'
idle_fixture
run idle 50 --hours 1
expect_rc 0
has out 'idle 51 impl implementer 13 last_event=510 tokens=1000 reason=inactive'
has out 'idle 52 fresh implementer 11 last_event=520 tokens=1000 reason=inactive'
lacks out 'orchestrator'
lacks out ' gate '
read_only

new_case 'idle with no inactive lane prints nothing'
idle_fixture
run idle 50 --hours 14
expect_rc 0
[ ! -s "$case_dir/out" ] || fail "out: $(cat "$case_dir/out")"

new_case 'idle lists a session at 150 M tokens, counting a split message once, and not one below'
idle_fixture 61:big:implementer:1:c150000000 62:under:implementer:1:c149999999 63:both:researcher:13:c200000000
run idle 50
expect_rc 0
out_is 'idle 61 big implementer 1 last_event=610 tokens=150000000 reason=tokens
idle 63 both researcher 13 last_event=630 tokens=200000000 reason=both'
read_only

new_case 'idle --tokens 10M lowers the token threshold'
idle_fixture 61:small:implementer:1:c10000000 62:smaller:implementer:1:c9999999
run idle 50 --tokens 10M
expect_rc 0
out_is 'idle 61 small implementer 1 last_event=610 tokens=10000000 reason=tokens'
run idle 50 --tokens 9999999 --hours 2
expect_rc 0
has out 'idle 62 smaller implementer 1 last_event=620 tokens=9999999 reason=tokens'

new_case 'idle reports an unreadable session and lists it only when inactive'
idle_fixture 61:gone:implementer:13:m 62:gonefresh:implementer:1:m 63:nolaunch:implementer:1:n \
    64:remote:implementer:1:c200000000:dev-b.example
mkdir -p "$home/claude/projects/-work"
printf '{"type":"assistant","message":' >"$home/claude/projects/-work/sess-65.jsonl"
jq -c '.lanes += [{"id":65,"name":"torn","role":"implementer","status":"open","host":""}]' "$case_dir/campaign" >"$case_dir/c2"
mv "$case_dir/c2" "$case_dir/campaign"
sed 's/62/65/g; s/gonefresh/torn/' "$case_dir/log-62" >"$case_dir/log-65"
run idle 50
expect_rc 0
out_is 'unread 61 gone implementer cause=missing
idle 61 gone implementer 13 last_event=610 tokens=unknown(missing) reason=inactive
unread 62 gonefresh implementer cause=missing
unread 63 nolaunch implementer cause=no-launch
unread 64 remote implementer cause=other-host
unread 65 torn implementer cause=parse'
read_only

new_case 'idle reads Codex totals and reports OpenCode as unread'
idle_fixture 61:cx:implementer:1:x150000001 62:cxlow:implementer:1:x5 63:oc:implementer:13:o
run idle 50
expect_rc 0
out_is 'idle 61 cx implementer 1 last_event=610 tokens=150000001 reason=tokens
unread 63 oc implementer cause=provider-opencode
idle 63 oc implementer 13 last_event=630 tokens=unknown(provider-opencode) reason=inactive'
read_only

new_case 'idle never lists orchestrator, sub-orchestrator or gate lanes over the token cap'
idle_fixture 54:lead:orchestrator:13:c900000000 55:sub:sub-orchestrator:13:c900000000 56:check:gate:13:c900000000
run idle 50
expect_rc 0
[ ! -s "$case_dir/out" ] || fail "out: $(cat "$case_dir/out")"
read_only

new_case 'idle failed status read exits nonzero'
idle_fixture
FAIL='taskr campaign'
run idle 50
[ "$rc" != 0 ] || fail 'exit 0 on a failed read'
[ ! -s "$case_dir/out" ] || fail "out: $(cat "$case_dir/out")"

new_case 'idle failed lane log read exits nonzero'
idle_fixture
rm "$case_dir/log-52"
run idle 50
[ "$rc" != 0 ] || fail 'exit 0 on a failed read'

for bad in '--hours 0' '--tokens 0' '--tokens M' '--tokens 10G' '--tokens' '--days 1'; do
    new_case "idle refuses $bad"
    # shellcheck disable=SC2086 # split the flag and its value
    run idle 50 $bad
    expect_rc 2
    [ ! -s "$case_dir/calls" ] || fail 'made a control-plane call'
done

# Review 7908 F1: A reads a dead owner and pauses mid-reclaim while B and then C start. Only one may enter.
for script in herdr-lead herdr-hub; do
    new_case "$script start.lock reclaim admits one starter while another reclaims"
    race=$case_dir/race
    mkdir -p "$race/bin"
    # A pauses once, right after its first read of the owner file (cat or sed, whichever the launcher uses).
    cat >"$race/bin/cat" <<'EOF'
#!/bin/sh
PATH=/usr/bin:/bin "${0##*/}" "$@"; rc=$?
case "$WHO:$*" in
    A:*start.lock/owner)
        if [ ! -f "$RACE/paused-A" ]; then
            : >"$RACE/paused-A"
            i=0; until [ -f "$RACE/go-A" ] || [ "$i" -ge 600 ]; do i=$((i + 1)); sleep 0.05; done
        fi ;;
esac
exit "$rc"
EOF
    cp "$race/bin/cat" "$race/bin/sed"
    chmod 0755 "$race/bin/cat" "$race/bin/sed"
    {
        printf '%s\n' 'set -u' 'state_dir=$RACE root=42 host=$(uname -n) guard= lock=' \
            "number() { case \$1 in '' | *[!0-9]* | 0) return 1 ;; esac; }" \
            'fail() { printf "%s\n" "$1" >&2; [ -z "$guard" ] || rmdir -- "$guard"; exit 1; }'
        awk '/^# start.guard serializes/ { on = 1 } on { print } /^release_lock\(\) \{/ { last = 1 } last && /^}/ { exit }' "$repo_dir/bin/$script"
        printf '%s\n' 'take_lock' ': >"$RACE/entered-$WHO"' \
            'i=0; until [ -f "$RACE/release" ] || [ "$i" -ge 600 ]; do i=$((i + 1)); sleep 0.05; done'
    } >"$race/take.sh"
    mkdir "$race/start.lock"
    printf '2147483647 %s\n' "$(uname -n)" >"$race/start.lock/owner"
    starter() { env -i PATH="$race/bin:/usr/bin:/bin" RACE="$race" WHO="$1" sh "$race/take.sh" 2>"$race/$1.err" & }
    wait_file() {
        i=0
        until [ -f "$race/$1" ]; do i=$((i + 1)); [ "$i" -le 200 ] || { : >"$race/go-A"; : >"$race/release"; fail "no $1"; }; sleep 0.05; done
    }
    starter A; a=$!
    wait_file paused-A
    starter B; b=$!
    sleep 1
    [ ! -f "$race/entered-B" ] || { : >"$race/go-A"; : >"$race/release"; fail 'B entered while A was reclaiming'; }
    : >"$race/go-A"
    wait_file entered-A
    rc=0; wait "$b" || rc=$?
    [ "$rc" = 1 ] || fail "B exit $rc"
    grep -F 'another start needs reconciliation (start.lock owner: ' "$race/B.err" >/dev/null || fail "B: $(cat "$race/B.err")"
    starter C; c=$!
    rc=0; wait "$c" || rc=$?
    [ "$rc" = 1 ] || fail "C exit $rc"
    : >"$race/release"
    wait "$a" || fail 'A failed'
    [ ! -f "$race/entered-B" ] && [ ! -f "$race/entered-C" ] || fail 'a second starter entered'
    [ ! -e "$race/start.guard" ] || fail 'start.guard left behind'
done

printf 'PASS: %s herdr-lead cases\n' "$count"
