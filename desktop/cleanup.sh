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
burrow_selected_index=""
if [[ "$burrow_mode" == apply ]]; then
    while IFS= read -r -d '' selected && IFS= read -r -d '' parent &&
        IFS= read -r -d '' parent_id && IFS= read -r -d '' object_id; do
        burrow_selected_paths+=("$selected")
        burrow_parents+=("$parent")
        burrow_parent_ids+=("$parent_id")
        burrow_object_ids+=("$object_id")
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

# Called after the CLI's discovery checks. Special owner-managed operations
# (snapshots, database compaction, etc.) remain inventory-only. Never replay
# their dry-run paths through a generic deletion command.
append_dry_run_cleanup_target() {
    local candidate="$1" kb="${2:-0}" known="${4:-false}"
    local selectable=0 caller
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
    if [[ "$burrow_mode" == scan ]]; then
        printf '%s\0' "$candidate" "$kb" "$known" "${CURRENT_SECTION:-Other}" "${description:-}" "$selectable" >> "$burrow_workspace/items"
        return 0
    fi
    [[ "$selectable" != 0 && "$burrow_selected_index" == *$'\n'"$candidate"$'\n'* ]] || return 0
    local i result
    for ((i = 0; i < ${#burrow_selected_paths[@]}; i++)); do
        [[ "${burrow_selected_paths[i]}" == "$candidate" ]] || continue
        local MOLE_DRY_RUN=0 DRY_RUN=false
        # Preserve the discovery caller's final guard and the stronger of
        # both identity checks (the reviewed object and its current owner).
        if [[ "${_MOLE_SAFE_CLEAN_BOUND_PATH:-}" == "$candidate" ]] &&
            ! _mole_path_matches_identity "$candidate" "$_MOLE_SAFE_CLEAN_EXPECTED_PARENT" \
                "$_MOLE_SAFE_CLEAN_EXPECTED_PARENT_ID" "$_MOLE_SAFE_CLEAN_EXPECTED_TARGET_ID"; then
            result=changed
        elif ! _mole_path_matches_identity "$candidate" "${burrow_parents[i]}" "${burrow_parent_ids[i]}" "${burrow_object_ids[i]}"; then
            result=changed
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
        [[ "$status" == removed && "$kb" =~ ^[0-9]+$ ]] || continue
        files_cleaned=$((files_cleaned + 1))
        total_size_cleaned=$((total_size_cleaned + kb))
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
