# Collapse equivalent legacy registrations from different Claude homes.
# Other handlers, matcher scopes, and handler options retain their order.
repair_claude_session_hooks() (
    [ "$keep_usable" -eq 1 ] || return 0
    while IFS= read -r kept; do
        if resolves_inside_home "$kept" && [ -f "$inside_path" ]; then
            printf '%s\n' "$inside_path"
        fi
    done <"$keep_list" >"$work_dir/kept-targets"

    : >"$work_dir/claude-settings-targets"
    : >"$work_dir/claude-session-commands"
    for config in "$home_dir/.claude" "$home_dir"/.local/share/codator/claude/*/native; do
        settings=$config/settings.json
        if [ ! -L "$settings" ] && [ -f "$settings" ] && resolves_inside_home "${settings#"$home_dir"/}"; then
            printf '%s\n' "$inside_path" >>"$work_dir/claude-settings-targets"
        fi
        if [ -f "$config/hooks/herdr-agent-state.sh" ]; then
            printf "bash '%s/hooks/herdr-agent-state.sh' session\n" "$config" "$home_physical${config#"$home_dir"}" \
                >>"$work_dir/claude-session-commands"
        fi
    done

    for config in "$home_dir/.claude" "$home_dir"/.local/share/codator/claude/*/native; do
        settings=$config/settings.json
        [ -L "$settings" ] || [ -f "$settings" ] || continue
        if ! resolves_inside_home "${settings#"$home_dir"/}"; then
            printf 'WARN: skipping SessionStart repair for %s (settings path leaves HOME or cannot be resolved)\n' "$settings" >&2
            continue
        fi
        # The placement resolver leaves inside_path at the physical regular file.
        target=$inside_path
        if [ -L "$settings" ] && ! grep -Fxq -e "$target" "$work_dir/claude-settings-targets"; then
            printf 'WARN: skipping SessionStart repair for %s (symlink target is not a scanned Claude settings file)\n' "$settings" >&2
            continue
        fi
        # Normal placement can stage its template, while this repair owns edits to the legacy settings.
        if [ "$config" = "$home_dir/.claude" ] && grep -Fq 'herdr-agent-state.sh' "$target"; then
            : >"$work_dir/claude-settings-repair-protected"
        fi
        grep -Fxq -e "$target" "$work_dir/kept-targets" && continue
        grep -Fq 'herdr-agent-state.sh' "$target" || continue
        if ! command -v jq >/dev/null 2>&1; then
            printf 'WARN: jq is required to repair duplicate SessionStart hooks in %s\n' "$target" >&2
            continue
        fi
        staged=$work_dir/claude-session-repair.json
        if ! jq -s --arg home "$home_dir" --arg physical "$home_physical" \
            --rawfile installed "$work_dir/claude-session-commands" '
            def legacy:
                type == "object" and .type == "command" and (.command | type == "string")
                and (.command as $command | any($home, $physical;
                    ("bash \u0027" + . + "/") as $prefix | $command |
                    startswith($prefix) and (ltrimstr($prefix) |
                    test("^(\\.claude|\\.local/share/codator/claude/[^/]+/native)/hooks/herdr-agent-state\\.sh\u0027 session$"))));
            def hook_group: type == "object" and (.hooks | type == "array");
            def identity($group): [($group | del(.hooks)), del(.command)];
            def dedupe:
                ($installed | split("\n")) as $commands |
                [.[] | select(hook_group) as $group | $group.hooks[] |
                    select(legacy) | {key: identity($group), hook: .}] as $hooks |
                reduce .[] as $group ({seen: [], groups: []};
                    if ($group | hook_group) then
                        .current = [] |
                        reduce $group.hooks[] as $hook (.;
                            if ($hook | legacy) then
                                ($hook | identity($group)) as $key |
                                if any(.seen[]; . == $key) then . else
                                    [$hooks[] | select(.key == $key) | .hook] as $matches |
                                    (if ($matches | length) == 1 then $hook else
                                        first($matches[] | .command as $command |
                                            select(any($commands[]; . == $command))) //
                                            error("no registered herdr-agent-state.sh script exists for a duplicate group")
                                    end) as $survivor |
                                    .seen += [$key] |
                                    .current += [$survivor]
                                end
                            else .current += [$hook] end) |
                        .current as $kept |
                        if $kept == [] and $group.hooks != [] then .
                        else .groups += [$group | .hooks = $kept] end
                    else .groups += [$group] end) | .groups;
            if length != 1 then error("expected one settings object") else .[0] end |
            select(type == "object" and (.hooks | type == "object") and (.hooks.SessionStart | type == "array")) |
            . as $original | .hooks.SessionStart |= dedupe | select(. != $original)
        ' "$target" >"$staged"; then
            printf 'WARN: left SessionStart hooks unchanged in %s\n' "$target" >&2
        elif [ -s "$staged" ]; then
            # Reuse atomic placement without recording this user-owned settings file.
            if replace_file "$staged" "$target" 0600; then
                printf 'UPDATE %s (deduplicated legacy SessionStart hooks)\n' "$target"
            else
                printf 'WARN: could not repair SessionStart hooks in %s\n' "$target" >&2
            fi
        fi
    done
)

# Explicit hook opt-in; preserve existing keys and stage edits through place().
install_notifications() {
    command -v jq >/dev/null 2>&1 || fail 'jq is required for --notifications'
    for harness in claude codex; do
        case $harness in
            claude) hook_dest=$home_dir/.claude/settings.json; hook_minimal=$setup_dir/claude/settings.json ;;
            codex) hook_dest=$home_dir/.codex/hooks.json; hook_minimal=$setup_dir/codex/hooks.json ;;
        esac
        hook_base=$hook_minimal
        if [ -f "$hook_dest" ] && [ ! -L "$hook_dest" ]; then
            hook_base=$hook_dest
        fi
        jq -s '
            if (.[0] | type) != "object" then error("settings must be an object") else . end |
            .[0] as $base |
            reduce .[1:][] as $fragment ($base;
                reduce ($fragment.hooks | to_entries[]) as $event (.;
                    .hooks[$event.key] = ((.hooks[$event.key] // []) + $event.value | unique)))
        ' "$hook_base" "$hook_minimal" "$setup_dir/$harness/notifications.json" >"$work_dir/$harness-notifications.json" || fail "invalid $harness settings for --notifications"
        place "$work_dir/$harness-notifications.json" "$hook_dest" 0600
    done
}
