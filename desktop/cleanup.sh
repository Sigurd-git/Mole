#!/bin/bash
# Installed beside clean.sh. Discovery uses the CLI's read-only traversal.
# Only the apply entry point has a selection, bound to the reviewed objects.
set -euo pipefail
burrow_mode=${1:?}
burrow_workspace=${2:?}
burrow_system=${3:-user}
[[ -d "$burrow_workspace" && -O "$burrow_workspace" && ! -L "$burrow_workspace" ]] || exit 1
[[ "$burrow_mode" == scan || "$burrow_mode" == apply ]] || exit 1
source "$(dirname "$0")/clean.sh"

declare -a burrow_selected_paths=() burrow_parents=() burrow_parent_ids=() burrow_object_ids=()
declare -a burrow_selected_routes=()
burrow_selected_index=""
burrow_user_resources=""
if [[ "$burrow_mode" == apply ]]; then
    while IFS= read -r -d '' selected && IFS= read -r -d '' parent &&
        IFS= read -r -d '' parent_id && IFS= read -r -d '' object_id && IFS= read -r -d '' route; do
        [[ "$route" == trash || "$route" == clean ]] || exit 1
        burrow_selected_paths+=("$selected")
        burrow_parents+=("$parent")
        burrow_parent_ids+=("$parent_id")
        burrow_object_ids+=("$object_id")
        burrow_selected_routes+=("$route")
        burrow_selected_index+=$'\n'"$selected"$'\n'
    done < "$burrow_workspace/selection"
    [[ ${#burrow_selected_paths[@]} -gt 0 ]] || exit 1
fi

# Burrow renders each stage as progress in its window.
start_section() {
    TRACK_SECTION=1
    SECTION_ACTIVITY=0
    CURRENT_SECTION="$1"
    printf 'BURROW_STAGE %s\n' "$CURRENT_SECTION"
}

burrow_is_user_app_leftover() {
    local path="$1" parent="${1%/*}" bundle_id="${1##*/}"
    [[ "$parent" == "$HOME/Library/Caches" || "$parent" == "$HOME/Library/Logs" ]] || return 1
    [[ ! -L "$HOME/Library" && ! -L "$parent" && ! -L "$path" && -O "$path" ]] || return 1
    [[ -d "$path" || -f "$path" ]] || return 1
    [[ "$bundle_id" == "${_ORPHAN_CLEANUP_BUNDLE_ID:-}" ]] && mole_is_reverse_dns_bundle_id "$bundle_id"
}

burrow_leftover_still_eligible() {
    local path="$1"
    burrow_is_user_app_leftover "$path" || return 1
    is_path_whitelisted "$path" && return 1
    orphan_cleanup_candidate_still_eligible "$path"
}

# Called after the CLI's discovery checks. Special owner-managed operations
# (snapshots, database compaction, etc.) remain inventory-only. Never replay
# their dry-run paths through a generic deletion command.
append_dry_run_cleanup_target() {
    local candidate="$1" kb="${2:-0}" known="${4:-false}"
    local selectable=0 caller route=clean group="${CURRENT_SECTION:-Other}"
    for caller in "${FUNCNAME[@]}"; do
        case "$caller" in
            safe_sudo_remove)
                selectable=2
                break
                ;;
            _safe_clean_impl | mole_record_user_sink_dry_run_target | safe_remove)
                selectable=1
                break
                ;;
        esac
    done
    if [[ "$group" == 'User essentials' && "$selectable" == 1 ]]; then
        case "${candidate%/*}" in
            "$HOME/Library/Caches" | "$HOME/Library/Logs")
                # Do not broaden the generic cache/log sweep's owner and tool protections.
                burrow_user_resources+=$'\n'"$candidate"$'\n'
                ;;
        esac
    elif [[ "$group" == 'App leftovers' ]]; then
        # The CLI section also includes saved state, VM bundles, and system services.
        [[ "$selectable" == 1 && "${_ORPHAN_CLEANUP_KIND:-}" == bundle &&
            "${_MOLE_SAFE_CLEAN_BOUND_PATH:-}" == "$candidate" &&
            "$burrow_user_resources" == *$'\n'"$candidate"$'\n'* ]] || return 0
        burrow_is_user_app_leftover "$candidate" || return 0
        route=trash
    fi
    if [[ "$burrow_mode" == scan ]]; then
        printf '%s\0' "$candidate" "$kb" "$known" "$group" "${description:-}" "$selectable" >> "$burrow_workspace/items"
        return 0
    fi
    [[ "$selectable" != 0 && "$burrow_selected_index" == *$'\n'"$candidate"$'\n'* ]] || return 0
    local i result action_rc=0
    for ((i = 0; i < ${#burrow_selected_paths[@]}; i++)); do
        [[ "${burrow_selected_paths[i]}" == "$candidate" ]] || continue
        # A leftover can also be reported by the ordinary cache/log scan. Its
        # reviewed route must never fall back to that section's permanent sink.
        [[ "${burrow_selected_routes[i]}" == "$route" ]] || break
        local MOLE_DRY_RUN=0 DRY_RUN=false
        # Preserve the discovery caller's final guard and the stronger of
        # both identity checks (the reviewed object and its current owner).
        if [[ "${_MOLE_SAFE_CLEAN_BOUND_PATH:-}" == "$candidate" ]] &&
            ! _mole_path_matches_identity "$candidate" "$_MOLE_SAFE_CLEAN_EXPECTED_PARENT" \
                "$_MOLE_SAFE_CLEAN_EXPECTED_PARENT_ID" "$_MOLE_SAFE_CLEAN_EXPECTED_TARGET_ID"; then
            result=changed
        elif ! _mole_path_matches_identity "$candidate" "${burrow_parents[i]}" "${burrow_parent_ids[i]}" "${burrow_object_ids[i]}"; then
            result=changed
        elif [[ "$route" == trash ]]; then
            result=retained
            MOLE_DELETE_MODE=trash mole_delete "$candidate" false "$_ORPHAN_CLEANUP_EXPECTED_IDENTITY" \
                "" "" burrow_leftover_still_eligible || action_rc=$?
            if [[ $action_rc -eq 0 && ! -e "$candidate" && ! -L "$candidate" ]]; then
                result=trashed
            fi
        elif [[ "$selectable" == 2 ]]; then
            result=retained
            if [[ "$burrow_system" == system ]] && safe_sudo_remove "$candidate" "$kb" "${deadline_seconds:-}" \
                "${burrow_parents[i]}" "${burrow_parent_ids[i]}" "${burrow_object_ids[i]}" "${expected_file_sha256:-}" "${expected_absent_path:-}" &&
                [[ ! -e "$candidate" && ! -L "$candidate" ]]; then
                result=removed
            fi
        elif safe_remove "$candidate" true "$kb" "${_MOLE_CLEAN_SECTION_DEADLINE:-}" "${burrow_parents[i]}" "${burrow_parent_ids[i]}" "${burrow_object_ids[i]}" \
            "${expected_file_sha256:-}" "${expected_absent_path:-}" &&
            [[ ! -e "$candidate" && ! -L "$candidate" ]]; then
            result=removed
        else
            result=retained
        fi
        printf '%s\0%s\0%s\0' "$candidate" "$result" "$kb" >> "$burrow_workspace/outcomes"
        if mole_rc_timeout_or_signal "$action_rc"; then
            return "$action_rc"
        fi
        break
    done
    return 0
}

# The CLI normally derives its session totals from its display ledger.
# This private worker records the actual outcomes, including worker subprocesses.
render_clean_preview_from_ledger() {
    files_cleaned=0
    total_size_cleaned=0
    total_items=0
    [[ "$burrow_mode" == apply ]] || return 0
    local entry status kb
    while IFS= read -r -d '' entry && IFS= read -r -d '' status && IFS= read -r -d '' kb; do
        [[ "$status" == removed || "$status" == trashed ]] || continue
        files_cleaned=$((files_cleaned + 1))
        # Trash still occupies disk space until emptied.
        if [[ "$status" == removed && "$kb" =~ ^[0-9]+$ ]]; then
            total_size_cleaned=$((total_size_cleaned + kb))
        fi
    done < "$burrow_workspace/outcomes"
    total_items=$files_cleaned
}

# Keep the published CLI preview separate from this private scan.
CLEAN_PREVIEW_FINAL_FILE="$burrow_workspace/preview"
DRY_RUN=true
export MOLE_DRY_RUN=1
if [[ "$burrow_system" == system ]]; then
    export MOLE_DESKTOP_USER_SCOPE=0
    ensure_sudo_session "Include system maintenance items" || {
        : > "$burrow_workspace/denied"
        echo "BURROW_AUTH_DENIED" >&2
        exit 1
    }
fi
start_cleanup
if [[ "$burrow_mode" == apply ]]; then
    log_operation_session_end clean 0 0
    MOLE_DRY_RUN=0 log_operation_session_start clean
fi
perform_cleanup
