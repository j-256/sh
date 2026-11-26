#!/bin/bash
# wt.test.sh - Tests for wt
# shellcheck source-path=SCRIPTDIR disable=SC2329

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test-helpers.sh
source "${TEST_HELPERS:-$SCRIPT_DIR/test-helpers.sh}"

UNDER_TEST="${WT_UNDER_TEST:-$SCRIPT_DIR/../scripts/wt}"

export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_CONFIG_COUNT

write_shims() {
    export XDG_STATE_HOME="$TEST_DIR/state"
    export XDG_DATA_HOME="$TEST_DIR/data"
}

run_wt_from() {
    local cwd="$1"
    shift
    (
        cd "$cwd" || exit 1
        env TEST_DIR="$TEST_DIR" PATH="$SHIM_DIR:$PATH" "$UNDER_TEST" "$@"
    ) >"$TEST_DIR/stdout" 2>"$TEST_DIR/stderr"
    printf '%s\n' "$?" > "$TEST_DIR/rc"
}

init_repo() {
    local repo="${1:-$TEST_DIR/repo}"
    mkdir -p "$repo"
    git -C "$repo" init -q -b main
    git -C "$repo" config user.name "WT Test"
    git -C "$repo" config user.email "wt@example.invalid"
    printf 'base\n' > "$repo/base.txt"
    printf 'ignored/\n' > "$repo/.gitignore"
    git -C "$repo" add -- base.txt .gitignore
    git -C "$repo" commit -q -m initial -- base.txt .gitignore
    printf '%s\n' "$repo"
}

fixture_directory() {
    local directory="$1"
    local fixture
    local actual
    [ -n "$directory" ] && [ -d "$directory" ] || return 1
    fixture="$(cd "$TEST_DIR" && pwd -P)" || return 1
    actual="$(cd "$directory" && pwd -P)" || return 1
    case "$actual/" in "$fixture/"*) return 0 ;; esac
    return 1
}

fixture_setup_failed() {
    assert_eq "worktree fixture setup succeeded" 1 0
}

fixture_worktree() {
    local directory; directory="$(get_stdout)" || return 1
    # Git -C '' keeps the caller directory, so setup output must stay in the fixture
    fixture_directory "$directory" && [ -f "$directory/.git" ] || return 1
    printf '%s\n' "$directory"
}

commit_path() {
    local repo="$1"
    local path="$2"
    local content="$3"
    local message="$4"
    fixture_directory "$repo" || return 1
    mkdir -p "$(dirname "$repo/$path")"
    printf '%s\n' "$content" > "$repo/$path"
    git -C "$repo" add -- "$path"
    git -C "$repo" commit -q -m "$message" -- "$path"
}

start_task() {
    local repo="$1"
    local branch="$2"
    local root="${3:-$TEST_DIR/worktrees}"
    run_wt_from "$repo" --root "$root" "$branch"
    [ "$(get_rc)" = 0 ] || return 1
    fixture_worktree
}

start_legacy_task() {
    local repo="$1"
    local branch="$2"
    local suffix="$3"
    local parent="$TEST_DIR/worktrees/repo-worktree.$suffix"
    local worktree="$parent/worktree"
    local marker="$parent/.wt-metadata"
    git -C "$repo" branch "$branch"
    mkdir -p "$parent"
    git -C "$repo" worktree add -q "$worktree" "$branch"
    worktree="$(cd "$worktree" && pwd -P)"
    parent="${worktree%/*}"
    marker="$parent/.wt-metadata"
    git config --file "$marker" wt.version 1
    git config --file "$marker" wt.commondir "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)"
    git config --file "$marker" wt.branchref "refs/heads/$branch"
    git config --file "$marker" wt.worktree "$worktree"
    printf '%s\n' "$worktree"
}

assert_path_absent() {
    local label="$1"
    local path="$2"
    if [ ! -e "$path" ]; then
        assert_eq "$label" 0 0
    else
        assert_eq "$label" 1 0
    fi
}

assert_dir_exists() {
    local label="$1"
    local path="$2"
    if [ -d "$path" ]; then
        assert_eq "$label" 0 0
    else
        assert_eq "$label" 1 0
    fi
}

inject_remove_failure() {
    local mode="$1"
    export WT_REMOVE_FAILURE="$mode"
    export WT_REAL_GIT
    WT_REAL_GIT="$(command -v git)"
    export WT_REMOVE_ADMIN
    WT_REMOVE_ADMIN="$(git -C "$worktree" rev-parse --path-format=absolute --git-dir)"
    cat > "$SHIM_DIR/git" <<'SHIM'
#!/bin/bash
if [ "$1" = -C ] && [ "$3" = worktree ] && [ "$4" = list ] && [ -f "$TEST_DIR/fail-scan" ]; then
    exit 1
fi
if [ "$1" = worktree ] && [ "$2" = remove ]; then
    worktree="$3"
    case "$WT_REMOVE_FAILURE" in
        registered) exit 1 ;;
        vanished)
            "$WT_REAL_GIT" "$@" || exit $?
            exit 1 ;;
        replaced)
            "$WT_REAL_GIT" "$@" || exit $?
            mkdir -p "$worktree"
            printf 'external replacement\n' > "$worktree/notes.txt"
            exit 1 ;;
        symlink)
            "$WT_REAL_GIT" "$@" || exit $?
            mkdir "$TEST_DIR/replacement"
            printf 'external data\n' > "$TEST_DIR/replacement/notes.txt"
            ln -s "$TEST_DIR/replacement" "$worktree"
            exit 1 ;;
        missing-link) rm "$worktree/.git" ;;
        changed-link) printf 'gitdir: /external/changed\n' > "$worktree/.git" ;;
        changed-branch)
            "$WT_REAL_GIT" -c user.name='WT Test' -c user.email='wt@example.invalid' commit -q --allow-empty -m concurrent
            "$WT_REAL_GIT" update-ref refs/heads/task/changed-branch HEAD ;;
    esac
    mkdir -p "$worktree/nested"
    printf 'late metadata\n' > "$worktree/nested/.DS_Store"
    printf 'new data\n' > "$worktree/notes.txt"
    rm "$worktree/base.txt"
    rm -rf "$WT_REMOVE_ADMIN"
    [ "$WT_REMOVE_FAILURE" != scan-failed ] || : > "$TEST_DIR/fail-scan"
    if [ "$WT_REMOVE_FAILURE" = removed-parent ]; then
        rmdir "${WT_REMOVE_ADMIN%/*}" || exit 1
    fi
    if [ "$WT_REMOVE_FAILURE" = changed-admin ]; then
        mkdir -p "$WT_REMOVE_ADMIN"
        printf 'external registration\n' > "$WT_REMOVE_ADMIN/HEAD"
    fi
    printf 'error: failed to delete worktree: Directory not empty\n' >&2
    [ "$WT_REMOVE_FAILURE" != false-success ] || exit 0
    exit 1
fi
exec "$WT_REAL_GIT" "$@"
SHIM
    chmod +x "$SHIM_DIR/git"
}

test_help_and_usage() {
    run_script --help
    assert_rc "long help exits 0" 0
    assert_stdout_contains "help names commands" "wt close"
    assert_stdout_contains "help documents fallback" "wt.root"

    run_script -h
    assert_rc "short help exits 0" 0

    run_script
    assert_rc "missing branch exits 2" 2
    assert_stderr_contains "missing branch is explained" "A task branch is required"

    run_script --unknown task/test
    assert_rc "unknown option exits 2" 2

    run_script --root= task/test
    assert_rc "empty root exits 2" 2
}

test_start_creates_and_resumes_full_worktree() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/create)" || { fixture_setup_failed; return 1; }
    local worktree_root; worktree_root="$(cd "$TEST_DIR/worktrees" && pwd -P)"

    assert_eq "start exits 0" "$(get_rc)" 0
    assert_file_exists "tracked file is checked out" "$worktree/base.txt"
    assert_eq "task branch is checked out" "$(git -C "$worktree" branch --show-current)" "task/create"
    assert_contains "worktree name includes repository and branch" "$(basename "$worktree")" "repo-task-create."
    assert_eq "worktree is created directly under the root" "$(dirname "$worktree")" "$worktree_root"
    assert_eq "stdout contains only the result path" "$(get_stdout)" "$worktree"

    run_wt_from "$repo" task/create --root "$TEST_DIR/unused"
    assert_rc "repeat start exits 0" 0
    assert_eq "repeat start resumes the same path" "$(get_stdout)" "$worktree"
    assert_path_absent "unused root is not created during resume" "$TEST_DIR/unused"
}

test_start_attaches_an_existing_branch() {
    local repo; repo="$(init_repo)"
    git -C "$repo" branch task/existing

    local worktree; worktree="$(start_task "$repo" task/existing)" || { fixture_setup_failed; return 1; }
    assert_eq "existing branch start exits 0" "$(get_rc)" 0
    assert_eq "existing branch is attached" "$(git -C "$worktree" branch --show-current)" "task/existing"
    assert_stderr_contains "existing branch is reported" "Attaching existing branch"
}

test_full_start_preserves_native_post_checkout_hook_arguments() {
    local repo; repo="$(init_repo)"
    local hooks="$TEST_DIR/hooks"
    local branch
    local worktree
    local head; head="$(git -C "$repo" rev-parse HEAD)"
    local zero; zero="$(printf '%s' "$head" | tr '0-9a-f' '0')"
    mkdir -p "$hooks"
    cat > "$hooks/post-checkout" <<'HOOK'
#!/bin/bash
printf '%s\n' "$@" >> "$TEST_DIR/post-checkout.args"
HOOK
    chmod +x "$hooks/post-checkout"
    git -C "$repo" config core.hooksPath "$hooks"
    git -C "$repo" branch task/existing-hook
    for branch in task/new-hook task/existing-hook; do
        : > "$TEST_DIR/post-checkout.args"
        worktree="$(start_task "$repo" "$branch")" || { fixture_setup_failed; return 1; }
        assert_rc "$branch creation succeeds" 0
        assert_eq "$branch invokes native hook exactly once" "$(cat "$TEST_DIR/post-checkout.args")" "$(printf '%s\n%s\n1' "$zero" "$head")"
        assert_file_exists "$branch checks out content" "$worktree/base.txt"
    done
}

test_separate_git_metadata_is_refused_consistently() {
    local repo; repo="$(init_repo)"
    git -C "$repo" init -q --separate-git-dir "$TEST_DIR/git-admin"
    git -C "$repo" config core.worktree "$repo"
    run_wt_from "$repo" --root "$TEST_DIR/worktrees" separate-admin
    assert_rc "unsupported primary metadata refuses" 2
    assert_stderr_contains "unsupported layout is explained" "real .git directory"
    assert_path_absent "metadata refusal creates no worktree storage" "$TEST_DIR/worktrees"
}

test_start_uses_primary_head_when_called_from_another_task() {
    local repo; repo="$(init_repo)"
    local first; first="$(start_task "$repo" task/first)" || { fixture_setup_failed; return 1; }
    commit_path "$first" first-only.txt first first
    local first_head; first_head="$(git -C "$first" rev-parse HEAD)"
    local primary_head; primary_head="$(git -C "$repo" rev-parse HEAD)"

    run_wt_from "$first" --root "$TEST_DIR/other-worktrees" task/second
    assert_rc "nested start exits 0" 0
    local second; second="$(fixture_worktree)" || { fixture_setup_failed; return 1; }
    assert_eq "new task starts at primary head" "$(git -C "$second" rev-parse HEAD)" "$primary_head"
    assert_not_contains "new task excludes caller-only commit" "$(git -C "$second" rev-list HEAD)" "$first_head"
    assert_path_absent "new task excludes caller-only file" "$second/first-only.txt"
}

test_sparse_start_infers_scope_and_adds_hooks() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" proj/demo/demo.txt demo demo
    commit_path "$repo" other/other.txt other other
    commit_path "$repo" .githooks/pre-commit hook hook
    git -C "$repo" config wt.sparseWorktrees true
    git -C "$repo" config wt.projectRoot proj
    git -C "$repo" config wt.includeScope .githooks

    run_wt_from "$repo/proj/demo" --root "$TEST_DIR/worktrees" task/sparse
    assert_rc "sparse start exits 0" 0
    local worktree; worktree="$(fixture_worktree)" || { fixture_setup_failed; return 1; }
    assert_file_exists "inferred project is checked out" "$worktree/proj/demo/demo.txt"
    assert_file_exists "hooks are checked out" "$worktree/.githooks/pre-commit"
    assert_path_absent "unselected subtree is absent" "$worktree/other/other.txt"
    assert_contains "sparse list contains project" "$(git -C "$worktree" sparse-checkout list)" "proj/demo"
    assert_contains "sparse list contains hooks" "$(git -C "$worktree" sparse-checkout list)" ".githooks"
}

test_sparse_root_requires_explicit_scope() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" proj/demo/demo.txt demo demo
    git -C "$repo" config wt.sparseWorktrees true

    run_wt_from "$repo" --root "$TEST_DIR/worktrees" task/no-scope
    assert_rc "root sparse start exits 2" 2
    assert_stderr_contains "root scope refusal is explained" "pass --scope"
    assert_eq "failed start does not create branch" "$(git -C "$repo" show-ref --verify --quiet refs/heads/task/no-scope; printf '%s' "$?")" 1
}

test_sparse_explicit_scopes() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" one/one.txt one one
    commit_path "$repo" two/two.txt two two
    commit_path "$repo" sec/secret.txt secret secret
    git -C "$repo" config wt.sparseWorktrees true

    run_wt_from "$repo" --root "$TEST_DIR/worktrees" --scope one -stwo task/multiple
    assert_rc "repeated scope start exits 0" 0
    local worktree; worktree="$(fixture_worktree)" || { fixture_setup_failed; return 1; }
    assert_file_exists "first explicit scope is checked out" "$worktree/one/one.txt"
    assert_file_exists "second explicit scope is checked out" "$worktree/two/two.txt"
    assert_path_absent "sec is absent without selection" "$worktree/sec/secret.txt"
}

test_status_reports_landable_and_integrated_states() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/status)" || { fixture_setup_failed; return 1; }

    run_wt_from "$worktree" status
    assert_rc "initial status exits 0" 0
    assert_stdout_contains "initial branch is integrated" "RELATION            integrated"
    assert_stdout_contains "initial next step is close" "wt close task/status"

    commit_path "$worktree" task.txt task task
    run_wt_from "$worktree" status
    assert_rc "advanced status exits 0" 0
    assert_stdout_contains "advanced branch is landable" "RELATION            landable"
    assert_stdout_contains "advanced next step is land" "wt land task/status after approval"
}

test_sync_rebases_local_task_onto_primary() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/sync)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" task.txt task task
    commit_path "$repo" primary.txt primary primary

    run_wt_from "$worktree" sync
    assert_rc "sync exits 0" 0
    assert_eq "sync returns task path" "$(get_stdout)" "$worktree"
    git -C "$repo" merge-base --is-ancestor main task/sync
    assert_eq "primary is ancestor after sync" "$?" 0
    assert_file_exists "rebased task contains primary change" "$worktree/primary.txt"
    assert_file_exists "rebased task retains task change" "$worktree/task.txt"
    assert_stderr_not_contains "ordinary sync skips no primary history" "skipping"
}

test_sync_replays_only_task_commits_after_primary_rewrite() {
    local repo; repo="$(init_repo)"
    local initial; initial="$(git -C "$repo" rev-parse HEAD)"
    commit_path "$repo" base.txt one 'primary: one'
    commit_path "$repo" base.txt two 'primary: two'
    local worktree; worktree="$(start_task "$repo" task/rewrite)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" task.txt task task
    # Replay the primary's commits onto a new base that conflicts with the first of them
    git -C "$repo" reset -q --hard "$initial"
    commit_path "$repo" base.txt upstream 'upstream: base'
    commit_path "$repo" base.txt one-replayed 'primary: one'
    commit_path "$repo" base.txt two 'primary: two'

    run_wt_from "$worktree" sync
    assert_rc "sync after primary rewrite exits 0" 0
    assert_eq "only the task commit is replayed" "$(git -C "$repo" log --format=%s main..task/rewrite)" task
    git -C "$repo" merge-base --is-ancestor main task/rewrite
    assert_eq "rewritten primary is ancestor after sync" "$?" 0
    assert_eq "task keeps the rewritten primary content" "$(cat "$worktree/base.txt")" two
    assert_stderr_contains "sync reports skipped pre-rewrite commits" "skipping 2 commits"
}

test_linear_history_is_default_and_merge_history_needs_repo_opt_out() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/merged)" || { fixture_setup_failed; return 1; }
    git -C "$worktree" switch -q -c task/side
    commit_path "$worktree" side.txt side side
    git -C "$worktree" switch -q task/merged
    commit_path "$worktree" task.txt task task
    git -C "$worktree" merge --no-ff -m 'Merge side' task/side >/dev/null
    local merge_head; merge_head="$(git -C "$worktree" rev-parse HEAD)"
    local primary_head; primary_head="$(git -C "$repo" rev-parse HEAD)"

    run_wt_from "$worktree" status
    assert_rc "status accepts merge-bearing task" 0
    assert_stdout_contains "linear history is the default" "LINEAR_HISTORY      true"
    assert_stdout_contains "status identifies task merge" "TASK_MERGE_COMMIT   $merge_head"
    assert_stdout_contains "status directs merge review" "inspect and flatten task merge commits"

    run_wt_from "$worktree" sync
    assert_rc "default sync refuses merge-bearing task" 1
    assert_stderr_contains "sync explains merge refusal" "contains merge commit"
    assert_eq "sync did not rewrite the merge" "$(git -C "$worktree" rev-parse HEAD)" "$merge_head"

    run_wt_from "$worktree" land
    assert_rc "default land refuses merge-bearing task" 1
    assert_stderr_contains "land explains merge refusal" "contains merge commit"
    assert_eq "primary stays unchanged" "$(git -C "$repo" rev-parse HEAD)" "$primary_head"

    git -C "$repo" config wt.linearHistory false
    commit_path "$repo" primary.txt primary primary
    run_wt_from "$worktree" sync
    assert_rc "opted-out sync recreates merge history" 0
    assert_eq "opted-out task retains a merge" "$(git -C "$worktree" rev-list --count --merges main..task/merged)" 1
    assert_file_exists "opted-out task retains side change" "$worktree/side.txt"
    assert_file_exists "opted-out task contains primary change" "$worktree/primary.txt"

    run_wt_from "$worktree" land
    assert_rc "opted-out land accepts merge history" 0
    assert_eq "primary includes the merge" "$(git -C "$repo" rev-list --count --merges main)" 1
}

test_invalid_linear_history_setting_fails_closed() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/invalid-policy)" || { fixture_setup_failed; return 1; }
    git -C "$repo" config wt.linearHistory maybe

    run_wt_from "$worktree" status
    assert_rc "invalid policy is rejected" 2
    assert_stderr_contains "invalid policy is explained" "wt.linearHistory must be true or false"
}

test_sync_refuses_remote_tracking_evidence() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/published)" || { fixture_setup_failed; return 1; }
    git -C "$repo" update-ref refs/remotes/origin/task/published refs/heads/task/published

    run_wt_from "$worktree" sync
    assert_rc "published sync exits 1" 1
    assert_stderr_contains "published sync is explained" "matching remote-tracking ref"
}

test_land_fast_forwards_and_verifies_primary() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/land)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" task.txt task task
    local task_head; task_head="$(git -C "$worktree" rev-parse HEAD)"

    run_wt_from "$worktree" land
    assert_rc "land exits 0" 0
    assert_eq "land returns primary path" "$(get_stdout)" "$(cd "$repo" && pwd -P)"
    assert_eq "primary advances to task" "$(git -C "$repo" rev-parse HEAD)" "$task_head"
    assert_stderr_contains "land verification is reported" "Verified local integration"
}

test_land_refuses_diverged_primary() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/diverged)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" task.txt task task
    commit_path "$repo" primary.txt primary primary

    run_wt_from "$worktree" land
    assert_rc "diverged land exits 1" 1
    assert_stderr_contains "diverged land directs sync" "run wt sync"
}

test_close_removes_only_integrated_worktree_and_branch() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/close)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" task.txt task task
    run_wt_from "$worktree" land
    assert_rc "pre-close land exits 0" 0

    run_wt_from "$repo" close task/close
    assert_rc "close exits 0" 0
    assert_eq "close returns primary path" "$(get_stdout)" "$(cd "$repo" && pwd -P)"
    assert_path_absent "worktree is removed" "$worktree"
    assert_dir_exists "shared worktree root remains" "$TEST_DIR/worktrees"
    git -C "$repo" show-ref --verify --quiet refs/heads/task/close
    assert_eq "task branch is deleted" "$?" 1
    assert_stderr_contains "close completion is reported" "Closed task/close"
}

test_close_refuses_unintegrated_work() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/unintegrated)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" task.txt task task

    run_wt_from "$repo" close task/unintegrated
    assert_rc "unintegrated close exits 1" 1
    assert_stderr_contains "unintegrated close is explained" "commits not contained"
    assert_file_exists "unintegrated worktree remains" "$worktree/task.txt"
    git -C "$repo" show-ref --verify --quiet refs/heads/task/unintegrated
    assert_eq "unintegrated branch remains" "$?" 0
}

test_close_accepts_only_exact_replayed_tree() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/replayed)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" task.txt task task
    local task_head; task_head="$(git -C "$worktree" rev-parse HEAD)"
    GIT_COMMITTER_DATE='2001-01-01T00:00:00Z' git -C "$repo" cherry-pick "$task_head" >/dev/null

    run_wt_from "$repo" close task/replayed
    assert_rc "ordinary close rejects replayed branch" 1
    run_wt_from "$repo" close --equivalent-tree task/replayed
    assert_rc "equivalent-tree close accepts matching replay" 0
    assert_path_absent "replayed worktree is removed" "$worktree"

    worktree="$(start_task "$repo" task/different)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" other.txt other other
    run_wt_from "$repo" close --equivalent-tree task/different
    assert_rc "equivalent-tree close rejects a different tree" 1
    assert_file_exists "different worktree remains" "$worktree/other.txt"
}

test_close_accepts_matching_primary_ancestor_after_later_commits() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/delayed)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" task.txt task task
    local task_head; task_head="$(git -C "$worktree" rev-parse HEAD)"
    GIT_COMMITTER_DATE='2001-01-01T00:00:00Z' git -C "$repo" cherry-pick "$task_head" >/dev/null
    local merged_head; merged_head="$(git -C "$repo" rev-parse HEAD)"
    commit_path "$repo" later.txt later later

    run_wt_from "$repo" close --equivalent-tree task/delayed
    assert_rc "current tree rejects delayed replay" 1
    run_wt_from "$repo" close --equivalent-tree-at "$(git -C "$repo" rev-parse HEAD)" task/delayed
    assert_rc "later tree rejects delayed replay" 1
    run_wt_from "$repo" close --equivalent-tree-at "$merged_head" task/delayed
    assert_rc "matching ancestor closes delayed replay" 0
    assert_path_absent "delayed worktree is removed" "$worktree"
}

test_close_refuses_dirty_files() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/files)" || { fixture_setup_failed; return 1; }
    printf 'dirty\n' >> "$worktree/base.txt"

    run_wt_from "$repo" close task/files
    assert_rc "dirty close exits 1" 1
    assert_stderr_contains "dirty close is explained" "tracked or untracked changes"
    assert_file_exists "dirty worktree remains" "$worktree/base.txt"
}

test_close_restores_registration_after_partial_removal() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/partial)" || { fixture_setup_failed; return 1; }
    local snapshot="$TEST_DIR/index.before"
    local admin; admin="$(git -C "$worktree" rev-parse --path-format=absolute --git-dir)"
    cp "$admin/index" "$snapshot"
    mkdir -p "$repo/.git/git-crypt"
    ln -s "$repo/.git/git-crypt" "$admin/git-crypt"
    inject_remove_failure partial

    run_wt_from "$repo" close task/partial
    assert_rc "partial removal returns failure" 1
    assert_file_exists "late data is preserved" "$worktree/notes.txt"
    assert_file_exists "late metadata is preserved" "$worktree/nested/.DS_Store"
    assert_eq "registration remains usable" "$(git -C "$worktree" branch --show-current 2>/dev/null)" task/partial
    cmp "$admin/index" "$snapshot" >/dev/null 2>&1
    assert_eq "captured index is restored byte for byte" "$?" 0
    assert_eq "git-crypt metadata remains a symlink" "$(readlink "$admin/git-crypt")" "$repo/.git/git-crypt"
    assert_stderr_contains "partial failure names recovery" "Restored worktree registration"
    assert_stderr_contains "partial failure names retained branch" task/partial
    assert_stdout_not_contains "failed close emits no success path" "$repo"
    run_wt_from "$repo" status task/partial
    assert_rc "restored task can be inspected" 0
    assert_stdout_contains "partial checkout is dirty" "CLEAN               no"
}

test_close_restores_missing_link_after_partial_removal_from_task() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/missing-link)" || { fixture_setup_failed; return 1; }
    inject_remove_failure missing-link

    run_wt_from "$worktree" close
    assert_rc "partial removal from task returns failure" 1
    assert_eq "missing Git link is restored" "$(git -C "$worktree" branch --show-current 2>/dev/null)" task/missing-link
    assert_file_exists "task-local failure keeps new data" "$worktree/notes.txt"
    assert_stderr_contains "task-local failure reports recovery" "Restored worktree registration"
}

test_close_restores_registration_when_git_removes_registry_parent() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/removed-parent)" || { fixture_setup_failed; return 1; }
    inject_remove_failure removed-parent

    run_wt_from "$repo" close task/removed-parent
    assert_rc "last-worktree removal failure stays nonzero" 1
    assert_eq "deleted registry parent is recreated safely" "$(git -C "$worktree" branch --show-current 2>/dev/null)" task/removed-parent
    assert_file_exists "registry recovery preserves unexpected files" "$worktree/notes.txt"
}

test_close_preserves_existing_registration_on_remove_failure() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/registered)" || { fixture_setup_failed; return 1; }
    inject_remove_failure registered

    run_wt_from "$repo" close task/registered
    assert_rc "Git refusal remains a failure" 1
    assert_eq "surviving registration is untouched" "$(git -C "$worktree" branch --show-current)" task/registered
    assert_file_exists "refused checkout remains" "$worktree/base.txt"
    assert_stderr_contains "surviving-registration failure is actionable" "Worktree removal failed"
    assert_stderr_contains "surviving-registration failure names path" "$worktree"
}

test_close_does_not_overwrite_changed_link_or_registration() {
    local mode
    for mode in changed-link changed-admin; do
        local repo; repo="$(init_repo "$TEST_DIR/$mode")"
        local worktree; worktree="$(start_task "$repo" "task/$mode")" || { fixture_setup_failed; return 1; }
        inject_remove_failure "$mode"

        run_wt_from "$repo" close "task/$mode"
        assert_rc "$mode remains a failure" 1
        assert_file_exists "$mode preserves new data" "$worktree/notes.txt"
        if [ "$mode" = changed-link ]; then
            assert_eq "changed Git link is not overwritten" "$(cat "$worktree/.git")" 'gitdir: /external/changed'
        else
            assert_eq "replacement registration is not overwritten" "$(cat "$WT_REMOVE_ADMIN/HEAD")" 'external registration'
        fi
        assert_stderr_contains "$mode retains a recovery snapshot" "Recovery snapshot retained"
        git -C "$repo" show-ref --verify --quiet "refs/heads/task/$mode"
        assert_eq "$mode keeps task branch" "$?" 0
        rm "$SHIM_DIR/git"
    done
}

test_close_preserves_replacement_directory_on_remove_failure() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/replaced)" || { fixture_setup_failed; return 1; }
    inject_remove_failure replaced

    run_wt_from "$repo" close task/replaced
    assert_rc "replacement directory prevents recovery" 1
    assert_eq "replacement content remains" "$(cat "$worktree/notes.txt")" 'external replacement'
    assert_path_absent "replacement directory gets no Git link" "$worktree/.git"
    assert_stderr_contains "replacement preserves recovery snapshot" "Recovery snapshot retained"
}

test_close_preserves_directory_symlink_on_remove_failure() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/symlink)" || { fixture_setup_failed; return 1; }
    inject_remove_failure symlink

    run_wt_from "$repo" close task/symlink
    assert_rc "replacement symlink prevents metadata recovery" 1
    assert_eq "replacement symlink is untouched" "$(readlink "$worktree")" "$TEST_DIR/replacement"
    assert_eq "symlink destination data remains" "$(cat "$TEST_DIR/replacement/notes.txt")" 'external data'
    assert_path_absent "symlink destination gets no Git link" "$TEST_DIR/replacement/.git"
    assert_stderr_contains "symlink replacement keeps recovery snapshot" "Recovery snapshot retained"
}

test_close_removes_older_matching_snapshots_after_success() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/retry-close)" || { fixture_setup_failed; return 1; }
    inject_remove_failure registered
    run_wt_from "$repo" close task/retry-close
    assert_rc "failed close retains evidence" 1
    local snapshots=("$repo"/.git/wt-close.*)
    local old_snapshot="${snapshots[0]}"
    assert_dir_exists "failed close creates a snapshot" "$old_snapshot"
    run_wt_from "$repo" close task/retry-close
    assert_rc "repeated failed close retains evidence" 1
    snapshots=("$repo"/.git/wt-close.*)
    assert_eq "each failed close preserves its evidence" "${#snapshots[@]}" 2
    rm "$SHIM_DIR/git"

    run_wt_from "$repo" close task/retry-close
    assert_rc "later close succeeds" 0
    local snapshot
    for snapshot in "${snapshots[@]}"; do
        assert_path_absent "successful close removes prior snapshot" "$snapshot"
    done
    snapshots=("$repo"/.git/wt-close.*)
    assert_path_absent "successful close leaves no matching snapshots" "${snapshots[0]}"
}

test_close_preserves_unrelated_or_uncertain_snapshots() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/snapshot-owner)" || { fixture_setup_failed; return 1; }
    inject_remove_failure registered
    run_wt_from "$repo" close task/snapshot-owner
    assert_rc "first close fails" 1
    local snapshots=("$repo"/.git/wt-close.*)
    local original="${snapshots[0]}"
    local kind
    for kind in other-branch other-path other-identity incomplete; do
        cp -RP "$original" "$repo/.git/wt-close.$kind"
    done
    printf 'ref: refs/heads/other-task\n' > "$repo/.git/wt-close.other-branch/admin/HEAD"
    printf '/other/worktree\0' > "$repo/.git/wt-close.other-path/before"
    printf '0:0:0\n' > "$repo/.git/wt-close.other-identity/identities"
    rm "$repo/.git/wt-close.incomplete/identities"
    ln -s "$original" "$repo/.git/wt-close.symlink"
    rm "$SHIM_DIR/git"

    run_wt_from "$repo" close task/snapshot-owner
    assert_rc "close succeeds with unrelated evidence present" 0
    assert_path_absent "matching snapshot is removed" "$original"
    for kind in other-branch other-path other-identity incomplete; do
        assert_dir_exists "preserves $kind evidence" "$repo/.git/wt-close.$kind"
    done
    [ -L "$repo/.git/wt-close.symlink" ]
    assert_eq "does not remove symlinked snapshots" "$?" 0
}

test_close_keeps_evidence_if_branch_deletion_fails() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/branch-delete)" || { fixture_setup_failed; return 1; }
    inject_remove_failure registered
    run_wt_from "$repo" close task/branch-delete
    assert_rc "initial close retains evidence" 1
    local snapshots=("$repo"/.git/wt-close.*)
    local original="${snapshots[0]}"
    cat > "$SHIM_DIR/git" <<'SHIM'
#!/bin/bash
if [ "$1" = branch ] && [ "$2" = -d ]; then exit 1; fi
exec "$WT_REAL_GIT" "$@"
SHIM
    run_wt_from "$repo" close task/branch-delete
    assert_rc "branch deletion failure remains a failure" 1
    assert_dir_exists "older evidence survives incomplete close" "$original"
    snapshots=("$repo"/.git/wt-close.*)
    assert_eq "current evidence survives incomplete close" "${#snapshots[@]}" 2
    assert_stderr_contains "branch failure reports evidence" 'Recovery snapshot retained'
}

test_close_revalidates_older_snapshot_before_cleanup() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/changed-snapshot)" || { fixture_setup_failed; return 1; }
    inject_remove_failure registered
    run_wt_from "$repo" close task/changed-snapshot
    assert_rc "initial close fails" 1
    local snapshots=("$repo"/.git/wt-close.*)
    export WT_OLDER_SNAPSHOT="${snapshots[0]}"
    cat > "$SHIM_DIR/git" <<'SHIM'
#!/bin/bash
if [ "$1" = branch ] && [ "$2" = -d ]; then
    mv "$WT_OLDER_SNAPSHOT" "$WT_OLDER_SNAPSHOT.saved"
    mkdir "$WT_OLDER_SNAPSHOT"
    printf 'replacement data\n' > "$WT_OLDER_SNAPSHOT/notes.txt"
fi
exec "$WT_REAL_GIT" "$@"
SHIM
    run_wt_from "$repo" close task/changed-snapshot
    assert_rc "close succeeds while preserving changed evidence" 0
    assert_file_exists "replacement snapshot data survives" "$WT_OLDER_SNAPSHOT/notes.txt"
    assert_dir_exists "moved snapshot is not swept" "$WT_OLDER_SNAPSHOT.saved"
    assert_stderr_contains "changed snapshot is reported" 'Older recovery snapshot changed'
}

test_close_keeps_snapshot_when_registration_inspection_fails() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/scan-failed)" || { fixture_setup_failed; return 1; }
    inject_remove_failure scan-failed

    run_wt_from "$repo" close task/scan-failed
    assert_rc "failed outcome inspection remains nonzero" 1
    assert_file_exists "failed inspection preserves remaining data" "$worktree/notes.txt"
    assert_stderr_contains "failed inspection is explicit" "Cannot inspect removal outcome"
    assert_stderr_contains "failed inspection retains recovery evidence" "Recovery snapshot retained"
}

test_close_refuses_registration_restore_when_branch_changed() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/changed-branch)" || { fixture_setup_failed; return 1; }
    inject_remove_failure changed-branch

    run_wt_from "$repo" close task/changed-branch
    assert_rc "changed branch prevents metadata recovery" 1
    assert_path_absent "old registration is not installed for changed branch" "$WT_REMOVE_ADMIN"
    assert_file_exists "changed branch preserves new files" "$worktree/notes.txt"
    assert_stderr_contains "changed branch retains recovery evidence" "Recovery snapshot retained"
}

test_close_checks_directory_even_when_git_reports_success() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/false-success)" || { fixture_setup_failed; return 1; }
    inject_remove_failure false-success

    run_wt_from "$repo" close task/false-success
    assert_rc "remaining directory prevents success" 1
    assert_eq "false success restores inspectable registration" "$(git -C "$worktree" branch --show-current 2>/dev/null)" task/false-success
    assert_file_exists "false success preserves unexpected files" "$worktree/notes.txt"
}

test_close_never_removes_files_when_snapshot_copy_fails() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/snapshot-failed)" || { fixture_setup_failed; return 1; }
    cat > "$SHIM_DIR/cp" <<'SHIM'
#!/bin/bash
exit 1
SHIM
    chmod +x "$SHIM_DIR/cp"

    run_wt_from "$repo" close task/snapshot-failed
    assert_rc "snapshot failure stops removal" 1
    assert_file_exists "snapshot failure keeps original checkout" "$worktree/base.txt"
    assert_eq "snapshot failure keeps original registration" "$(git -C "$worktree" branch --show-current)" task/snapshot-failed
    assert_stderr_contains "snapshot failure explains no removal" "removal was not attempted"
}

test_close_preserves_contents_when_inventory_inspection_fails() {
    local mode
    for mode in hash identity; do
        local repo; repo="$(init_repo "$TEST_DIR/$mode")"
        local worktree; worktree="$(start_task "$repo" "task/$mode")" || { fixture_setup_failed; return 1; }
        mkdir "$worktree/ignored"
        printf 'generated\n' > "$worktree/ignored/output.js"
        export WT_INVENTORY_FAILURE="$mode"
        export WT_REAL_GIT; WT_REAL_GIT="$(command -v git)"
        export WT_REAL_STAT; WT_REAL_STAT="$(command -v stat)"
        cat > "$SHIM_DIR/git" <<'SHIM'
#!/bin/bash
if [ "$WT_INVENTORY_FAILURE" = hash ] && [ "$1" = hash-object ] && [ "${3:-}" = --stdin-paths ]; then exit 1; fi
exec "$WT_REAL_GIT" "$@"
SHIM
        cat > "$SHIM_DIR/stat" <<'SHIM'
#!/bin/bash
if [ "$WT_INVENTORY_FAILURE" = identity ] && [ "$#" -gt 3 ]; then
    case "$2" in '%d:%i:%p'|'%d:%i:%f') exit 1 ;; esac
fi
exec "$WT_REAL_STAT" "$@"
SHIM
        chmod +x "$SHIM_DIR/git" "$SHIM_DIR/stat"
        run_wt_from "$repo" close "task/$mode"
        assert_rc "$mode inventory failure refuses removal" 1
        assert_file_exists "$mode inventory failure keeps source" "$worktree/base.txt"
        assert_file_exists "$mode inventory failure keeps ignored output" "$worktree/ignored/output.js"
        assert_eq "$mode inventory failure keeps registration" "$(git -C "$worktree" branch --show-current)" "task/$mode"
        assert_stderr_contains "$mode inventory failure retains evidence" 'Recovery snapshot retained'
        rm "$SHIM_DIR/git" "$SHIM_DIR/stat"
    done
}

test_close_reports_nonzero_remove_even_when_directory_vanished() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/vanished)" || { fixture_setup_failed; return 1; }
    inject_remove_failure vanished

    run_wt_from "$worktree" close
    assert_rc "nonzero remove is not disguised as success" 1
    assert_path_absent "already removed directory is not recreated" "$worktree"
    git -C "$repo" show-ref --verify --quiet refs/heads/task/vanished
    assert_eq "nonzero removal retains branch" "$?" 0
    assert_stderr_contains "removed-directory outcome is explicit" "directory and registration were removed"
    assert_stderr_contains "nonzero removal retains diagnostic evidence" "Recovery snapshot retained"
}

test_close_succeeds_when_called_from_task_directory() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/from-task)" || { fixture_setup_failed; return 1; }

    run_wt_from "$worktree" close
    assert_rc "task-local close succeeds" 0
    assert_path_absent "task-local close removes checkout" "$worktree"
    git -C "$repo" show-ref --verify --quiet refs/heads/task/from-task
    assert_eq "task-local close removes branch" "$?" 1
}

test_close_removes_ds_store_but_refuses_other_untracked_files() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/ds-store)" || { fixture_setup_failed; return 1; }
    mkdir -p "$worktree/nested"
    printf 'finder metadata\n' > "$worktree/.DS_Store"
    printf 'finder metadata\n' > "$worktree/nested/.DS_Store"
    printf 'keep\n' > "$worktree/nested/notes.txt"

    run_wt_from "$worktree" status
    assert_stdout_contains "other untracked file blocks close" "CLEAN               no"

    run_wt_from "$repo" close task/ds-store
    assert_rc "other untracked file prevents close" 1
    assert_file_exists "metadata remains after refused close" "$worktree/.DS_Store"
    assert_file_exists "other untracked file remains" "$worktree/nested/notes.txt"

    rm "$worktree/nested/notes.txt"
    run_wt_from "$worktree" status
    assert_stdout_contains "metadata alone is clean for close" "CLEAN               yes"
    assert_stdout_contains "metadata permits close" "NEXT                wt close task/ds-store"

    run_wt_from "$repo" close task/ds-store
    assert_rc "metadata only close exits 0" 0
    assert_path_absent "worktree and metadata are removed" "$worktree"
}

test_close_refuses_tracked_ds_store_changes() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" .DS_Store original metadata
    local worktree; worktree="$(start_task "$repo" task/tracked-ds-store)" || { fixture_setup_failed; return 1; }
    printf 'changed\n' > "$worktree/.DS_Store"

    run_wt_from "$repo" close task/tracked-ds-store
    assert_rc "tracked metadata change prevents close" 1
    assert_file_exists "tracked metadata remains" "$worktree/.DS_Store"
}

inject_finder_race() {
    export WT_FINDER_RACE="$1"
    export WT_REAL_GIT
    WT_REAL_GIT="$(command -v git)"
    export WT_REMOVE_ADMIN
    WT_REMOVE_ADMIN="$(git -C "$worktree" rev-parse --path-format=absolute --git-dir)"
    cat > "$SHIM_DIR/git" <<'SHIM'
#!/bin/bash
if [ "$1" = -C ] && [ "$3" = status ] && [ "${WT_FINDER_RACE:-}" = status-failed ] && [ -f "$TEST_DIR/race-injected" ]; then
    exit 128
fi
if [ "$1" = worktree ] && [ "$2" = remove ]; then
    printf '%s\n' "$*" >> "$TEST_DIR/remove.calls"
    worktree="$3"
    if [ -f "$TEST_DIR/race-injected" ] && [ "$WT_FINDER_RACE" != repeated ]; then
        exec "$WT_REAL_GIT" "$@"
    fi
    : > "$TEST_DIR/race-injected"
    case "$WT_FINDER_RACE" in
        sweep)
            if [ -e "$worktree/.DS_Store" ] || [ -e "$worktree/nested space/.DS_Store" ] || [ -e "$worktree/ignored/.DS_Store" ]; then
                exit 1
            fi
            exec "$WT_REAL_GIT" "$@" ;;
        late|repeated)
            printf 'late Finder metadata\n' > "$worktree/.DS_Store"
            exec "$WT_REAL_GIT" "$@" ;;
        tracked)
            printf 'concurrent tracked metadata edit\n' > "$worktree/.DS_Store"
            exit 1 ;;
        symlink)
            ln -s "$TEST_DIR/keep" "$worktree/.DS_Store"
            exit 1 ;;
        directory)
            mkdir "$worktree/.DS_Store"
            printf 'keep\n' > "$worktree/.DS_Store/notes.txt"
            exit 1 ;;
        replaced-link|replaced-admin|replaced-common|status-failed|primary-moved|primary-dirty|locked)
            printf 'late metadata\n' > "$worktree/.DS_Store"
            case "$WT_FINDER_RACE" in
                replaced-link)
                    mv "$worktree/.git" "$TEST_DIR/original-link"
                    cp "$TEST_DIR/original-link" "$worktree/.git" ;;
                replaced-admin)
                    mv "$WT_REMOVE_ADMIN" "$WT_REMOVE_ADMIN.original"
                    cp -RP "$WT_REMOVE_ADMIN.original" "$WT_REMOVE_ADMIN" ;;
                replaced-common)
                    common="$("$WT_REAL_GIT" rev-parse --path-format=absolute --git-common-dir)" || exit 1
                    mv "$common" "$common.original"
                    cp -RP "$common.original" "$common"
                    rm -rf "$WT_REMOVE_ADMIN"
                    rm "$worktree/.git" ;;
                primary-moved)
                    "$WT_REAL_GIT" -c user.name='WT Test' -c user.email='wt@example.invalid' commit --allow-empty -qm concurrent -- base.txt ;;
                primary-dirty) printf 'concurrent primary edit\n' > base.txt ;;
                locked) "$WT_REAL_GIT" worktree lock "$worktree" ;;
            esac
            exit 1 ;;
    esac
    # Emulate Git deleting tracked content before ENOTEMPTY and registry removal
    rm "$worktree/base.txt"
    case "$WT_FINDER_RACE" in partial-tracked|artifacts|changed-artifact|changed-source|new-ignored|staged-residue|replaced-parent|changed-dependency-link) ;; *) rm "$worktree/.gitignore" ;; esac
    mkdir -p "$worktree/nested space/deeper" "$worktree/ignored"
    printf 'Finder metadata\n' > "$worktree/.DS_Store"
    printf 'Finder metadata\n' > "$worktree/nested space/deeper/.DS_Store"
    printf 'Finder metadata\n' > "$worktree/ignored/.DS_Store"
    case "$WT_FINDER_RACE" in
        replaced-parent)
            mv "$worktree/ignored/node_modules/pkg" "$TEST_DIR/original-pkg"
            mkdir "$worktree/ignored/node_modules/pkg"
            mv "$TEST_DIR/original-pkg/index.js" "$worktree/ignored/node_modules/pkg/index.js" ;;
        changed-dependency-link)
            rm "$worktree/ignored/node_modules/tool"
            ln -s "$TEST_DIR/keep" "$worktree/ignored/node_modules/tool" ;;
        changed-artifact) printf 'changed dependency\n' > "$worktree/ignored/node_modules/pkg/index.js" ;;
        changed-source) printf 'concurrent source edit\n' > "$worktree/.gitignore" ;;
        new-ignored) printf 'new ignored user data\n' > "$worktree/ignored/new.txt" ;;
        staged-residue) printf 'staged user data\n' > "$worktree/staged.txt"; "$WT_REAL_GIT" -C "$worktree" add staged.txt ;;
        unknown) printf 'new user data\n' > "$worktree/notes.txt" ;;
        ignored-unknown) printf 'generated or user data\n' > "$worktree/ignored/notes.txt" ;;
        mutable-rule)
            printf '!keep.log\n' > "$worktree/nested/.gitignore"
            printf 'late output\n' > "$worktree/nested/keep.log" ;;
        nested-ignored|negated)
            rm "$worktree/nested/.gitignore"
            if [ "$WT_FINDER_RACE" = negated ]; then name=keep.log; else name=generated.log; fi
            printf 'late output\n' > "$worktree/nested/$name" ;;
        partial-admin) rm "$WT_REMOVE_ADMIN/index" ;;
        retained-admin|staged-residue) ;;
        *) rm -rf "$WT_REMOVE_ADMIN"; rm "$worktree/.git" ;;
    esac
    printf 'error: failed to delete worktree: Directory not empty\n' >&2
    exit 1
fi
exec "$WT_REAL_GIT" "$@"
SHIM
    chmod +x "$SHIM_DIR/git"
}

test_close_sweeps_ordinary_nested_and_ignored_metadata_before_git_removal() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/sweep)" || { fixture_setup_failed; return 1; }
    mkdir -p "$worktree/nested space" "$worktree/ignored"
    printf 'Finder metadata\n' > "$worktree/.DS_Store"
    printf 'Finder metadata\n' > "$worktree/nested space/.DS_Store"
    printf 'Finder metadata\n' > "$worktree/ignored/.DS_Store"
    inject_finder_race sweep
    run_wt_from "$repo" close task/sweep
    assert_rc "all regular Finder metadata is swept before Git" 0
    assert_path_absent "ordinary metadata cleanup removes the checkout" "$worktree"
    assert_eq "ordinary metadata needs no retry" "$(wc -l < "$TEST_DIR/remove.calls" | tr -d ' ')" 1
}

test_close_recovery_rechecks_identity_heads_locks_and_inspection() {
    local mode
    for mode in replaced-link replaced-admin replaced-common status-failed primary-moved primary-dirty locked; do
        local repo; repo="$(init_repo "$TEST_DIR/$mode")"
        local worktree; worktree="$(start_task "$repo" "task/$mode")" || { fixture_setup_failed; return 1; }
        inject_finder_race "$mode"
        run_wt_from "$repo" close "task/$mode"
        assert_rc "$mode blocks retry" 1
        assert_eq "$mode makes no second removal attempt" "$(wc -l < "$TEST_DIR/remove.calls" | tr -d ' ')" 1
        assert_file_exists "$mode preserves late metadata" "$worktree/.DS_Store"
        assert_file_exists "$mode preserves tracked content" "$worktree/base.txt"
        git -C "$repo" show-ref --verify --quiet "refs/heads/task/$mode"
        assert_eq "$mode preserves the task branch" "$?" 0
        if [ "$mode" = replaced-common ]; then
            assert_path_absent "replacement common directory gets no restored admin" "$WT_REMOVE_ADMIN"
            assert_path_absent "replacement common directory gets no restored link" "$worktree/.git"
        fi
        rm "$SHIM_DIR/git" "$TEST_DIR/race-injected" "$TEST_DIR/remove.calls"
    done
}

inject_late_close_rmdir() {
    export WT_LATE_CLOSE_ROOT="$1"
    export WT_LATE_CLOSE_MODE="$2"
    export WT_LATE_CLOSE_PRIMARY="${3:-}"
    cat > "$SHIM_DIR/rmdir" <<'SHIM'
#!/bin/bash
if [ "$1" = "$WT_LATE_CLOSE_ROOT/nested space/deeper" ]; then
    printf 'attempt\n' >> "$TEST_DIR/late-rmdir.calls"
    if [ ! -f "$TEST_DIR/late-injected" ] || [ "$WT_LATE_CLOSE_MODE" = repeated ]; then
        : > "$TEST_DIR/late-injected"
        case "$WT_LATE_CLOSE_MODE" in
            unknown) printf 'keep\n' > "$1/notes.txt" ;;
            symlink) ln -s "$TEST_DIR/keep" "$1/.DS_Store" ;;
            special) mkfifo "$1/.DS_Store" ;;
            replaced-directory)
                mv "$1" "$TEST_DIR/original-directory"
                mkdir "$1"
                printf 'keep\n' > "$1/.DS_Store" ;;
            budget)
                for ((i=0; i<500; i++)); do mkdir "$1/extra-$i"; done ;;
            *) printf 'late metadata\n' > "$1/.DS_Store" ;;
        esac
        case "$WT_LATE_CLOSE_MODE" in
            index) printf 'changed index\n' >> "$WT_REMOVE_ADMIN/index" ;;
            lock) : > "$WT_REMOVE_ADMIN/locked" ;;
            operation) : > "$WT_REMOVE_ADMIN/MERGE_HEAD" ;;
            head) "$WT_REAL_GIT" -C "$WT_LATE_CLOSE_ROOT" symbolic-ref HEAD refs/heads/main ;;
            ref) "$WT_REAL_GIT" -C "$WT_LATE_CLOSE_ROOT" update-ref refs/heads/task/ref HEAD~1 ;;
            primary-head) "$WT_REAL_GIT" -C "$WT_LATE_CLOSE_PRIMARY" commit --allow-empty -qm concurrent ;;
            primary-operation) : > "$WT_LATE_CLOSE_PRIMARY/.git/MERGE_HEAD" ;;
            gitfile)
                mv "$WT_LATE_CLOSE_ROOT/.git" "$TEST_DIR/original-gitfile"
                cp "$TEST_DIR/original-gitfile" "$WT_LATE_CLOSE_ROOT/.git" ;;
        esac
    fi
fi
exec /bin/rmdir "$@"
SHIM
    chmod +x "$SHIM_DIR/rmdir"
    if [ "$2" = find-failure ]; then
        cat > "$SHIM_DIR/find" <<'SHIM'
#!/bin/bash
/usr/bin/find "$@" || exit $?
[ ! -f "$TEST_DIR/late-injected" ] || exit 1
SHIM
        chmod +x "$SHIM_DIR/find"
    fi
}

test_close_retries_a_late_nested_metadata_rmdir_once() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/late-rmdir)" || { fixture_setup_failed; return 1; }
    inject_finder_race residue
    inject_late_close_rmdir "$worktree" metadata
    run_wt_from "$repo" close task/late-rmdir
    assert_rc "metadata arriving during residue rmdir is recovered" 0
    assert_path_absent "late nested metadata checkout is removed" "$worktree"
    assert_path_absent "late nested metadata administration is removed" "$WT_REMOVE_ADMIN"
    assert_eq "late directory gets one retry" "$(wc -l < "$TEST_DIR/late-rmdir.calls" | tr -d ' ')" 2
    git -C "$repo" show-ref --verify --quiet refs/heads/task/late-rmdir
    assert_eq "successful recovery removes task branch" "$?" 1
}

test_close_late_metadata_retry_preserves_uncertainty_and_stops() {
    local mode
    for mode in unknown symlink special replaced-directory tracked index lock operation head ref primary-head primary-operation gitfile find-failure budget repeated; do
        local repo; repo="$(init_repo "$TEST_DIR/$mode")"
        if [ "$mode" = tracked ]; then
            commit_path "$repo" 'nested space/deeper/.DS_Store' 'Finder metadata' metadata
        elif [ "$mode" = ref ]; then
            git -C "$repo" commit --allow-empty -qm 'additional base'
        fi
        local worktree; worktree="$(start_task "$repo" "task/$mode")" || { fixture_setup_failed; return 1; }
        inject_finder_race residue
        inject_late_close_rmdir "$worktree" "$mode" "$repo"
        run_wt_from "$repo" close "task/$mode"
        assert_rc "$mode stops bounded metadata recovery" 1
        assert_dir_exists "$mode keeps checkout remainder" "$worktree"
        assert_dir_exists "$mode keeps registration" "$WT_REMOVE_ADMIN"
        assert_stderr_contains "$mode retains evidence" 'Recovery snapshot retained'
        git -C "$repo" show-ref --verify --quiet "refs/heads/task/$mode"
        assert_eq "$mode keeps branch" "$?" 0
        case "$mode" in
            unknown) assert_eq "new user data survives" "$(cat "$worktree/nested space/deeper/notes.txt")" keep ;;
            symlink) assert_eq "metadata symlink survives" "$(readlink "$worktree/nested space/deeper/.DS_Store")" "$TEST_DIR/keep" ;;
            special)
                if [ -p "$worktree/nested space/deeper/.DS_Store" ]; then
                    assert_eq "special metadata survives" yes yes
                else
                    assert_eq "special metadata survives" no yes
                fi ;;
            replaced-directory) assert_eq "replacement contents survive" "$(cat "$worktree/nested space/deeper/.DS_Store")" keep ;;
            tracked) assert_eq "tracked metadata change survives" "$(cat "$worktree/nested space/deeper/.DS_Store")" 'late metadata' ;;
            budget) assert_stderr_contains "large remainder reaches its work budget" 'metadata recovery entry limit' ;;
        esac
        local attempts=1
        [ "$mode" != repeated ] || attempts=2
        assert_eq "$mode does not retry indefinitely" "$(wc -l < "$TEST_DIR/late-rmdir.calls" | tr -d ' ')" "$attempts"
        rm "$SHIM_DIR/git" "$SHIM_DIR/rmdir" "$TEST_DIR/race-injected" "$TEST_DIR/remove.calls" "$TEST_DIR/late-injected" "$TEST_DIR/late-rmdir.calls"
        [ ! -f "$SHIM_DIR/find" ] || rm "$SHIM_DIR/find"
    done
}

test_close_success_skips_ignored_inventory() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/normal)" || { fixture_setup_failed; return 1; }
    mkdir -p "$worktree/ignored/node_modules/pkg"
    local index
    for ((index=0; index<200; index++)); do
        printf 'generated\n' > "$worktree/ignored/node_modules/pkg/file-$index.js"
    done
    export WT_NORMAL_REAL_GIT
    WT_NORMAL_REAL_GIT="$(command -v git)"
    cat > "$SHIM_DIR/git" <<'SHIM'
#!/bin/bash
if [ "$1" = hash-object ]; then
    printf '%s\n' "$*" >> "$TEST_DIR/hash.calls"
    if [ "${3:-}" = --stdin-paths ]; then
        /bin/cat > "$TEST_DIR/hash.paths"
        exec "$WT_NORMAL_REAL_GIT" "$@" < "$TEST_DIR/hash.paths"
    fi
fi
exec "$WT_NORMAL_REAL_GIT" "$@"
SHIM
    cat > "$SHIM_DIR/find" <<'SHIM'
#!/bin/bash
printf 'find\n' >> "$TEST_DIR/find.calls"
exec /usr/bin/find "$@"
SHIM
    export WT_NORMAL_REAL_STAT
    WT_NORMAL_REAL_STAT="$(command -v stat)"
    cat > "$SHIM_DIR/stat" <<'SHIM'
#!/bin/bash
for arg in "$@"; do
    case "$arg" in *node_modules*) printf 'ignored file stat\n' >> "$TEST_DIR/ignored-stat.calls"; exit 1 ;; esac
done
exec "$WT_NORMAL_REAL_STAT" "$@"
SHIM
    chmod +x "$SHIM_DIR/git" "$SHIM_DIR/find" "$SHIM_DIR/stat"
    run_wt_from "$repo" close task/normal
    assert_rc "ordinary close succeeds" 0
    assert_path_absent "normal inventory does not stat ignored dependencies" "$TEST_DIR/ignored-stat.calls"
    assert_path_absent "normal inventory does not walk ignored dependencies" "$TEST_DIR/find.calls"
    assert_not_contains "ignored dependencies never enter hash input" "$(cat "$TEST_DIR/hash.paths")" 'node_modules'
    assert_contains "tracked files still enter hash input" "$(cat "$TEST_DIR/hash.paths")" 'base.txt'
    assert_eq "normal close keeps one batched hash operation" "$(cat "$TEST_DIR/hash.calls")" 'hash-object --no-filters --stdin-paths'
    assert_stderr_not_contains "ordinary close does not enter metadata retry" 'bounded Finder metadata validation'
}

test_close_warns_when_only_snapshot_housekeeping_fails() {
    local kind
    for kind in older current; do
        local repo; repo="$(init_repo "$TEST_DIR/$kind")"
        repo="$(cd "$repo" && pwd -P)"
        local worktree; worktree="$(start_task "$repo" task/housekeeping)" || { fixture_setup_failed; return 1; }
        export WT_HOUSEKEEPING_TARGET=current
        if [ "$kind" = older ]; then
            inject_remove_failure registered
            run_wt_from "$repo" close task/housekeeping
            assert_rc "initial refusal creates older evidence" 1
            local snapshots=("$repo"/.git/wt-close.*)
            WT_HOUSEKEEPING_TARGET="${snapshots[0]}"
            rm "$SHIM_DIR/git"
        fi
        cat > "$SHIM_DIR/rm" <<'SHIM'
#!/bin/bash
for arg in "$@"; do
    case "$arg" in
        */.git/wt-close.*)
            if [ "$WT_HOUSEKEEPING_TARGET" = current ] || [ "$arg" = "$WT_HOUSEKEEPING_TARGET" ]; then
                printf '%s\n' "$arg" >> "$TEST_DIR/housekeeping.calls"
                /bin/rm -f -- "$arg/hashes"
                printf 'keep unknown contents\n' > "$arg/notes.txt"
                printf '%s\n' "$arg" > "$TEST_DIR/retained-snapshot"
                exit 1
            fi ;;
    esac
done
exec /bin/rm "$@"
SHIM
        chmod +x "$SHIM_DIR/rm"
        run_wt_from "$repo" close task/housekeeping
        assert_rc "$kind snapshot failure does not undo verified close" 0
        assert_path_absent "$kind housekeeping failure leaves no checkout" "$worktree"
        git -C "$repo" show-ref --verify --quiet refs/heads/task/housekeeping
        assert_eq "$kind housekeeping failure leaves no task branch" "$?" 1
        assert_eq "$kind close still returns primary" "$(get_stdout)" "$repo"
        assert_stderr_contains "$kind retention is a warning" '[WRN]'
        assert_stderr_contains "$kind retained snapshot is reported" 'snapshot retained'
        local retained; retained="$(cat "$TEST_DIR/retained-snapshot")"
        assert_eq "$kind unknown snapshot data is preserved" "$(cat "$retained/notes.txt")" 'keep unknown contents'
        assert_eq "$kind snapshot removal is not retried" "$(wc -l < "$TEST_DIR/housekeeping.calls" | tr -d ' ')" 1
        rm "$SHIM_DIR/rm" "$TEST_DIR/retained-snapshot" "$TEST_DIR/housekeeping.calls"
    done
}

test_close_preserves_arrivals_during_final_residue_rmdir() {
    local mode
    for mode in metadata unknown replacement-link replacement-directory; do
        local repo; repo="$(init_repo "$TEST_DIR/$mode")"
        local worktree; worktree="$(start_task "$repo" "task/$mode")" || { fixture_setup_failed; return 1; }
        inject_finder_race residue
        export WT_RMDIR_WORKTREE="$worktree"
        export WT_RMDIR_MODE="$mode"
        cat > "$SHIM_DIR/rmdir" <<'SHIM'
#!/bin/bash
if [ "$1" = "$WT_RMDIR_WORKTREE" ]; then
    if [ "$WT_RMDIR_MODE" = replacement-directory ]; then
        /bin/rmdir "$@" || exit $?
        mkdir -p "$1/ignored"
        printf 'gitdir: %s\n' "$WT_REMOVE_ADMIN" > "$1/.git"
        printf 'base\n' > "$1/base.txt"
        printf 'ignored/\n' > "$1/.gitignore"
        printf 'replacement data\n' > "$1/ignored/keep.txt"
        exit 0
    elif [ "$WT_RMDIR_MODE" = metadata ]; then
        printf 'late Finder metadata\n' > "$1/.DS_Store"
    elif [ "$WT_RMDIR_MODE" = unknown ]; then
        printf 'late user data\n' > "$1/notes.txt"
    else
        printf 'external replacement\n' > "$1/.git"
    fi
fi
exec /bin/rmdir "$@"
SHIM
        chmod +x "$SHIM_DIR/rmdir"
        run_wt_from "$repo" close "task/$mode"
        assert_rc "$mode arrival stops residue cleanup" 1
        assert_dir_exists "$mode retains the original directory" "$worktree"
        assert_stderr_contains "$mode retains recovery evidence" 'Recovery snapshot retained'
        if [ "$mode" = replacement-directory ]; then
            assert_eq "replacement directory data survives" "$(cat "$worktree/ignored/keep.txt")" 'replacement data'
        elif [ "$mode" != replacement-link ]; then
            if [ "$mode" = metadata ]; then
                assert_file_exists "late Finder arrival is retained" "$worktree/.DS_Store"
            else
                assert_eq "late user file is retained" "$(cat "$worktree/notes.txt")" 'late user data'
            fi
            assert_eq "our removed Git link is restored without overwrite" "$(git -C "$worktree" branch --show-current)" "task/$mode"
        else
            assert_eq "replacement Git link is not overwritten" "$(cat "$worktree/.git")" 'external replacement'
        fi
        rm "$SHIM_DIR/git" "$SHIM_DIR/rmdir" "$TEST_DIR/race-injected" "$TEST_DIR/remove.calls"
    done
}

test_close_retries_metadata_created_after_initial_sweep() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/late-finder)" || { fixture_setup_failed; return 1; }
    printf 'initial Finder metadata\n' > "$worktree/.DS_Store"
    inject_finder_race late
    run_wt_from "$worktree" close
    assert_rc "late Finder metadata is retried safely" 0
    assert_path_absent "late metadata worktree is removed" "$worktree"
    assert_eq "one additional nonforcing removal is attempted" "$(wc -l < "$TEST_DIR/remove.calls" | tr -d ' ')" 2
    assert_not_contains "retry never forces Git removal" "$(cat "$TEST_DIR/remove.calls")" --force
}

test_close_finishes_only_finder_residue_after_git_deletes_tracked_files() {
    local mode
    for mode in residue retained-admin; do
        local repo; repo="$(init_repo "$TEST_DIR/$mode")"
        local worktree; worktree="$(start_task "$repo" "task/$mode")" || { fixture_setup_failed; return 1; }
        inject_finder_race "$mode"
        run_wt_from "$repo" close "task/$mode"
        assert_rc "$mode finishes metadata-only residue" 0
        assert_path_absent "$mode removes the original directory" "$worktree"
        assert_path_absent "$mode removes administration" "$WT_REMOVE_ADMIN"
        git -C "$repo" show-ref --verify --quiet "refs/heads/task/$mode"
        assert_eq "$mode deletes only the integrated branch" "$?" 1
        rm "$SHIM_DIR/git" "$TEST_DIR/race-injected" "$TEST_DIR/remove.calls"
    done
}

test_close_recovers_tracked_and_disposable_ignored_residue() {
    local mode
    for mode in partial-tracked artifacts changed-artifact new-ignored changed-dependency-link ignored-unknown replaced-parent; do
        local repo; repo="$(init_repo "$TEST_DIR/$mode")"
        local worktree; worktree="$(start_task "$repo" "task/$mode")" || { fixture_setup_failed; return 1; }
        mkdir -p "$worktree/ignored/node_modules/pkg" "$worktree/ignored/node_modules/.bin" "$worktree/ignored/build"
        printf 'dependency\n' > "$worktree/ignored/node_modules/pkg/index.js"
        printf 'generated\n' > "$worktree/ignored/build/output.js"
        printf '!keep.log\n' > "$worktree/ignored/node_modules/pkg/.gitignore"
        printf 'odd filename\n' > "$worktree/ignored/build/quote\" slash\\ tab"$'\t newline\n'".js"
        ln -s ../pkg/index.js "$worktree/ignored/node_modules/.bin/tool"
        printf 'external data\n' > "$TEST_DIR/keep"
        ln -s pkg/index.js "$worktree/ignored/node_modules/tool"
        inject_finder_race "$mode"
        run_wt_from "$repo" close "task/$mode"
        assert_eq "$mode preserves external symlink target" "$(cat "$TEST_DIR/keep")" 'external data'
        assert_rc "$mode recovers without manual artifact deletion" 0
        assert_path_absent "$mode removes the disposable tree" "$worktree"
        assert_path_absent "$mode removes registration" "$WT_REMOVE_ADMIN"
        git -C "$repo" show-ref --verify --quiet "refs/heads/task/$mode"
        assert_eq "$mode deletes the integrated branch" "$?" 1
        rm "$SHIM_DIR/git" "$TEST_DIR/race-injected" "$TEST_DIR/remove.calls"
    done
}

test_close_preserves_parent_replaced_after_residue_classification() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/late-parent)" || { fixture_setup_failed; return 1; }
    mkdir -p "$worktree/ignored/node_modules/pkg"
    printf 'dependency\n' > "$worktree/ignored/node_modules/pkg/index.js"
    inject_finder_race artifacts
    # Interpose exactly after the second successful classification, before leaf deletion
    cat > "$TEST_DIR/interposition" <<'HOOK'
    _classify_close_residue() {
        _classify_close_residue_actual "$@" || return 1
        if [ ! -e "$TEST_DIR/classified-once" ]; then
            : > "$TEST_DIR/classified-once"
        else
            mv "$1/ignored/node_modules/pkg" "$TEST_DIR/moved-pkg" || return 1
            ln -s "$TEST_DIR/moved-pkg" "$1/ignored/node_modules/pkg" || return 1
        fi
    }
HOOK
    awk -v hook="$TEST_DIR/interposition" '
        /    _classify_close_residue\(\) \{/ { sub("_classify_close_residue", "_classify_close_residue_actual") }
        /    _remove_close_residue\(\) \{/ { while ((getline line < hook) > 0) print line; close(hook) }
        { print }
    ' "$UNDER_TEST" > "$TEST_DIR/wt"
    chmod +x "$TEST_DIR/wt"
    local UNDER_TEST="$TEST_DIR/wt"
    run_wt_from "$repo" close task/late-parent
    assert_rc "late parent replacement refuses recovery" 1
    assert_eq "moved dependency survives outside the worktree" "$(cat "$TEST_DIR/moved-pkg/index.js")" dependency
    assert_eq "replacement symlink survives" "$(readlink "$worktree/ignored/node_modules/pkg")" "$TEST_DIR/moved-pkg"
    assert_eq "late replacement retains registration" "$(git -C "$worktree" branch --show-current)" task/late-parent
    git -C "$repo" show-ref --verify --quiet refs/heads/task/late-parent
    assert_eq "late replacement retains branch" "$?" 0
    assert_stderr_contains "late replacement retains snapshot" 'Recovery snapshot retained'
}

test_close_preserves_changed_or_new_residue_after_partial_removal() {
    local mode
    for mode in changed-source staged-residue; do
        local repo; repo="$(init_repo "$TEST_DIR/$mode")"
        local worktree; worktree="$(start_task "$repo" "task/$mode")" || { fixture_setup_failed; return 1; }
        mkdir -p "$worktree/ignored/node_modules/pkg"
        printf 'dependency\n' > "$worktree/ignored/node_modules/pkg/index.js"
        printf 'external data\n' > "$TEST_DIR/keep"
        ln -s pkg/index.js "$worktree/ignored/node_modules/tool"
        inject_finder_race "$mode"
        run_wt_from "$repo" close "task/$mode"
        assert_rc "$mode refuses to discard uncertain residue" 1
        assert_file_exists "$mode classifies before deleting known artifacts" "$worktree/ignored/node_modules/pkg/index.js"
        assert_file_exists "$mode preserves remaining source" "$worktree/.gitignore"
        assert_eq "$mode keeps registration" "$(git -C "$worktree" branch --show-current)" "task/$mode"
        git -C "$repo" show-ref --verify --quiet "refs/heads/task/$mode"
        assert_eq "$mode keeps branch" "$?" 0
        assert_stderr_contains "$mode retains recovery evidence" 'Recovery snapshot retained'
        case "$mode" in
            changed-source) assert_eq "changed tracked contents survive" "$(cat "$worktree/.gitignore")" 'concurrent source edit' ;;
            staged-residue) assert_eq "staged contents survive" "$(git -C "$worktree" show :staged.txt)" 'staged user data' ;;
        esac
        rm "$SHIM_DIR/git" "$TEST_DIR/race-injected" "$TEST_DIR/remove.calls"
    done
}

test_close_preserves_changed_tracked_files_under_ignored_directory() {
    local repo; repo="$(init_repo)"
    mkdir -p "$repo/ignored/node_modules/pkg"
    printf 'tracked dependency\n' > "$repo/ignored/node_modules/pkg/index.js"
    git -C "$repo" add -f -- ignored/node_modules/pkg/index.js
    git -C "$repo" commit -qm 'Track dependency fixture' -- ignored/node_modules/pkg/index.js
    local worktree; worktree="$(start_task "$repo" task/tracked-ignored)" || { fixture_setup_failed; return 1; }
    inject_finder_race changed-artifact
    run_wt_from "$repo" close task/tracked-ignored
    assert_rc "changed tracked ignored file refuses recovery" 1
    assert_eq "tracked ignored edit survives" "$(cat "$worktree/ignored/node_modules/pkg/index.js")" 'changed dependency'
    assert_stderr_contains "tracked ignored edit retains evidence" 'Recovery snapshot retained'
}

test_close_uses_saved_nested_ignore_rules_after_partial_removal() {
    local mode
    for mode in nested-ignored negated ignored-rule mutable-rule new-rule; do
        local repo; repo="$(init_repo "$TEST_DIR/$mode")"
        commit_path "$repo" .gitignore $'ignored/\n*.log' 'Ignore generated logs'
        if [ "$mode" = ignored-rule ] || [ "$mode" = mutable-rule ] || [ "$mode" = new-rule ]; then
            commit_path "$repo" .gitignore $'ignored/\n*.log\n.gitignore' 'Ignore rule fixture'
            mkdir -p "$repo/nested"
        else
            commit_path "$repo" nested/.gitignore '!keep.log' 'Keep selected logs'
        fi
        local worktree; worktree="$(start_task "$repo" "task/$mode")" || { fixture_setup_failed; return 1; }
        local race="$mode"
        if [ "$mode" = ignored-rule ] || [ "$mode" = mutable-rule ] || [ "$mode" = new-rule ]; then
            mkdir -p "$worktree/nested"
            if [ "$mode" = mutable-rule ] || [ "$mode" = new-rule ]; then
                [ "$mode" != mutable-rule ] || : > "$worktree/nested/.gitignore"
                race=mutable-rule
            else
                printf '!keep.log\n' > "$worktree/nested/.gitignore"
                race=negated
            fi
        fi
        inject_finder_race "$race"
        run_wt_from "$repo" close "task/$mode"
        if [ "$mode" = nested-ignored ]; then
            assert_rc "saved rules classify newly created ignored logs" 0
            assert_path_absent "ignored log remainder is removed" "$worktree"
        else
            assert_rc "saved nested negation protects new non-ignored file" 1
            assert_eq "non-ignored log survives" "$(cat "$worktree/nested/keep.log")" 'late output'
        fi
        rm "$SHIM_DIR/git" "$TEST_DIR/race-injected" "$TEST_DIR/remove.calls"
    done
}

test_close_bounds_repeated_finder_failure() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/repeated-finder)" || { fixture_setup_failed; return 1; }
    inject_finder_race repeated
    run_wt_from "$repo" close task/repeated-finder
    assert_rc "repeated metadata creation stops" 1
    assert_eq "retry count is bounded" "$(wc -l < "$TEST_DIR/remove.calls" | tr -d ' ')" 2
    assert_eq "bounded failure keeps inspectable registration" "$(git -C "$worktree" branch --show-current)" task/repeated-finder
    assert_file_exists "bounded failure preserves late residue" "$worktree/.DS_Store"
    assert_stderr_contains "bounded failure explains the limit" "retry limit"
}

test_close_does_not_restore_partial_tracked_deletions_or_remove_unknown_residue() {
    local mode
    for mode in unknown partial-admin; do
        local repo; repo="$(init_repo "$TEST_DIR/$mode")"
        local worktree; worktree="$(start_task "$repo" "task/$mode")" || { fixture_setup_failed; return 1; }
        inject_finder_race "$mode"
        run_wt_from "$repo" close "task/$mode"
        assert_rc "$mode refuses automatic recovery" 1
        assert_path_absent "$mode never restores deleted tracked content" "$worktree/base.txt"
        assert_file_exists "$mode preserves metadata with unclassified residue" "$worktree/.DS_Store"
        assert_eq "$mode does not retry" "$(wc -l < "$TEST_DIR/remove.calls" | tr -d ' ')" 1
        case "$mode" in
            unknown) assert_eq "unknown user data remains" "$(cat "$worktree/notes.txt")" 'new user data' ;;
            partial-admin) assert_stderr_contains "partial registration retains snapshot" "Recovery snapshot retained" ;;
        esac
        rm "$SHIM_DIR/git" "$TEST_DIR/race-injected" "$TEST_DIR/remove.calls"
    done
}

test_close_preserves_late_tracked_metadata_and_special_paths() {
    local mode
    for mode in tracked symlink directory; do
        local repo; repo="$(init_repo "$TEST_DIR/$mode")"
        [ "$mode" != tracked ] || commit_path "$repo" .DS_Store original metadata
        local worktree; worktree="$(start_task "$repo" "task/$mode")" || { fixture_setup_failed; return 1; }
        printf 'keep\n' > "$TEST_DIR/keep"
        inject_finder_race "$mode"
        run_wt_from "$repo" close "task/$mode"
        assert_rc "$mode metadata refuses recovery" 1
        assert_eq "$mode does not retry removal" "$(wc -l < "$TEST_DIR/remove.calls" | tr -d ' ')" 1
        case "$mode" in
            tracked) assert_eq "late tracked edit remains" "$(cat "$worktree/.DS_Store")" 'concurrent tracked metadata edit' ;;
            symlink) assert_eq "late metadata symlink remains" "$(readlink "$worktree/.DS_Store")" "$TEST_DIR/keep" ;;
            directory) assert_file_exists "metadata directory content remains" "$worktree/.DS_Store/notes.txt" ;;
        esac
        rm "$SHIM_DIR/git" "$TEST_DIR/race-injected" "$TEST_DIR/remove.calls"
    done
}

test_close_refuses_initial_metadata_symlinks_and_directories() {
    local mode
    for mode in symlink ignored-symlink directory ignored-directory empty-directory; do
        local repo; repo="$(init_repo "$TEST_DIR/$mode")"
        local worktree; worktree="$(start_task "$repo" "task/$mode")" || { fixture_setup_failed; return 1; }
        local path="$worktree/.DS_Store"
        case "$mode" in ignored-*)
            mkdir "$worktree/ignored"
            path="$worktree/ignored/.DS_Store"
        ;; esac
        case "$mode" in *directory)
            mkdir "$path"
            [ "$mode" = empty-directory ] || printf 'keep\n' > "$path/notes.txt"
            ;;
        *)
            printf 'keep\n' > "$TEST_DIR/keep"
            ln -s "$TEST_DIR/keep" "$path"
            ;;
        esac
        run_wt_from "$repo" close "task/$mode"
        assert_rc "$mode metadata refuses initial cleanup" 1
        assert_dir_exists "$mode worktree remains" "$worktree"
        case "$mode" in *directory) assert_dir_exists "$mode is preserved" "$path" ;;
            *) assert_eq "$mode metadata link is preserved" "$(readlink "$path")" "$TEST_DIR/keep" ;; esac
    done
}

test_close_preserves_initialized_submodule_on_native_refusal() {
    local module; module="$(init_repo "$TEST_DIR/module")"
    local repo; repo="$(init_repo)"
    git -c protocol.file.allow=always -C "$repo" submodule add -q "$module" dependency
    git -C "$repo" commit -qm 'Add fixture dependency' -- .gitmodules dependency
    local worktree; worktree="$(start_task "$repo" task/submodule)" || { fixture_setup_failed; return 1; }
    git -c protocol.file.allow=always -C "$worktree" submodule update --init -q
    run_wt_from "$repo" close task/submodule
    assert_rc "native initialized submodule refusal is preserved" 1
    assert_file_exists "submodule source survives" "$worktree/dependency/base.txt"
    assert_file_exists "task source survives" "$worktree/base.txt"
    assert_eq "submodule refusal retains registration" "$(git -C "$worktree" branch --show-current)" task/submodule
    git -C "$repo" show-ref --verify --quiet refs/heads/task/submodule
    assert_eq "submodule refusal retains branch" "$?" 0
}

test_close_removes_ignored_files_with_worktree() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/ignored)" || { fixture_setup_failed; return 1; }
    mkdir -p "$worktree/ignored/node_modules/pkg" "$worktree/ignored/build"
    printf 'generated\n' > "$worktree/ignored/build/artifact.txt"
    printf 'dependency\n' > "$worktree/ignored/node_modules/pkg/index.js"
    printf 'metadata\n' > "$worktree/.DS_Store"
    printf 'metadata\n' > "$worktree/ignored/node_modules/.DS_Store"

    run_wt_from "$worktree" status
    assert_rc "ignored status exits 0" 0
    assert_stdout_contains "ignored files are reported" "IGNORED_FILES       yes"
    assert_stdout_contains "ignored files do not block close" "NEXT                wt close task/ignored"

    run_wt_from "$repo" close task/ignored
    assert_rc "ignored close exits 0" 0
    assert_path_absent "worktree and ignored file are removed" "$worktree"
    git -C "$repo" show-ref --verify --quiet refs/heads/task/ignored
    assert_eq "ignored task branch is deleted" "$?" 1
}

test_close_refuses_locked_and_active_worktrees() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" task/protected)" || { fixture_setup_failed; return 1; }
    git -C "$repo" worktree lock --reason test "$worktree"

    run_wt_from "$repo" close task/protected
    assert_rc "locked close exits 1" 1
    assert_stderr_contains "locked close is explained" "worktree is locked"
    git -C "$repo" worktree unlock "$worktree"

    local merge_head; merge_head="$(git -C "$worktree" rev-parse --path-format=absolute --git-path MERGE_HEAD)"
    git -C "$worktree" rev-parse HEAD > "$merge_head"
    run_wt_from "$repo" close task/protected
    assert_rc "active-operation close exits 1" 1
    assert_stderr_contains "active operation is explained" "MERGE_HEAD"
}

test_close_allows_unmapped_gitlink_outside_sparse_scope() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" selected/file.txt selected selected
    local head; head="$(git -C "$repo" rev-parse HEAD)"
    git -C "$repo" update-index --add --cacheinfo 160000 "$head" orphan-submodule
    git -C "$repo" commit -q -m gitlink
    git -C "$repo" config wt.sparseWorktrees true

    run_wt_from "$repo/selected" --root "$TEST_DIR/worktrees" task/gitlink
    assert_rc "gitlink sparse start exits 0" 0
    local worktree; worktree="$(fixture_worktree)" || { fixture_setup_failed; return 1; }
    local submodule_rc=0
    git -C "$worktree" submodule status --recursive >/dev/null 2>&1 || submodule_rc=$?
    assert_eq "fixture submodule status fails" "$submodule_rc" 128

    run_wt_from "$repo" close task/gitlink
    assert_rc "unmapped gitlink close exits 0" 0
    assert_path_absent "unmapped gitlink worktree is removed" "$worktree"
}

test_close_refuses_metadata_mismatch() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_legacy_task "$repo" task/metadata MISMATCH)"
    local marker="${worktree%/*}/.wt-metadata"
    git config --file "$marker" wt.branchref refs/heads/task/other

    run_wt_from "$repo" close task/metadata
    assert_rc "metadata mismatch exits 1" 1
    assert_stderr_contains "metadata mismatch is explained" "does not match"
    assert_file_exists "mismatched worktree remains" "$worktree/base.txt"
}

test_close_cleans_legacy_wrapper_parent() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_legacy_task "$repo" task/legacy LEGACY)"
    local parent="${worktree%/*}"

    run_wt_from "$repo" close task/legacy
    assert_rc "legacy close exits 0" 0
    assert_path_absent "legacy worktree is removed" "$worktree"
    assert_path_absent "legacy wrapper parent is removed" "$parent"
}

# Synthetic filter drivers exercise readiness without a git-crypt installation
configure_crypt() {
    local repo="$1"
    local key="${2:-default}"
    local filter=git-crypt
    [ "$key" = default ] || filter="git-crypt-$key"
    git -C "$repo" config "filter.$filter.required" true
    git -C "$repo" config "filter.$filter.clean" cat
    git -C "$repo" config "filter.$filter.smudge" cat
    mkdir -p "$repo/.git/git-crypt/keys"
    printf 'synthetic key\n' > "$repo/.git/git-crypt/keys/$key"
}

test_storage_configuration_and_explicit_override() {
    local repo; repo="$(init_repo)"
    git -C "$repo" config wt.root "$TEST_DIR/configured trees"
    run_wt_from "$repo" configured-root
    assert_rc "configured storage succeeds" 0
    assert_contains "configured root is used" "$(get_stdout)" "/configured trees/"
    run_wt_from "$repo" --root "$TEST_DIR/override" explicit-root
    assert_rc "explicit storage succeeds" 0
    assert_contains "explicit root overrides config" "$(get_stdout)" "/override/"
}

test_default_storage_uses_xdg_state() {
    local repo; repo="$(init_repo)"
    run_wt_from "$repo" xdg-root
    assert_rc "default storage succeeds" 0
    assert_contains "default storage is namespaced state" "$(get_stdout)" "/state/wt/worktrees/"
}

test_invalid_storage_refuses_before_creating_branch() {
    local repo; repo="$(init_repo)"
    git -C "$repo" config wt.root relative/path
    run_wt_from "$repo" bad-root
    assert_rc "relative configured root refuses" 2
    git -C "$repo" show-ref --verify --quiet refs/heads/bad-root
    assert_eq "invalid root does not create branch" "$?" 1
}

test_explicit_scope_enables_sparse_checkout() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" packages/ui/file.txt ui ui
    commit_path "$repo" packages/api/file.txt api api
    run_wt_from "$repo" start --root "$TEST_DIR/trees" --scope=packages/ui scoped
    assert_rc "explicit scope selects sparse mode" 0
    local worktree; worktree="$(fixture_worktree)" || { fixture_setup_failed; return 1; }
    assert_file_exists "explicit scope exists" "$worktree/packages/ui/file.txt"
    assert_path_absent "other package is absent" "$worktree/packages/api/file.txt"
}

test_project_scope_inference_is_configurable() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" packages/ui/src/file.txt ui ui
    commit_path "$repo" packages/api/file.txt api api
    git -C "$repo" config wt.sparseWorktrees true
    git -C "$repo" config wt.projectRoot packages
    run_wt_from "$repo/packages/ui/src" --root "$TEST_DIR/trees" inferred
    assert_rc "configured project root succeeds" 0
    local worktree; worktree="$(fixture_worktree)" || { fixture_setup_failed; return 1; }
    assert_file_exists "inferred child exists" "$worktree/packages/ui/src/file.txt"
    assert_path_absent "sibling project is absent" "$worktree/packages/api/file.txt"
}

test_protected_paths_require_explicit_selection() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" config/private/file.txt fixture fixture
    git -C "$repo" config wt.sparseWorktrees true
    git -C "$repo" config wt.protectedPath config/private
    run_wt_from "$repo/config" --root "$TEST_DIR/trees" implicit-protected
    assert_rc "inferred ancestor of protected path refuses" 1
    git -C "$repo" show-ref --verify --quiet refs/heads/implicit-protected
    assert_eq "refusal creates no branch" "$?" 1
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope config explicit-protected
    assert_rc "explicit ancestor permits protected scope" 0
    assert_file_exists "explicit protected file exists" "$(get_stdout)/config/private/file.txt"
}

test_protected_includes_cannot_select_sensitive_content_implicitly() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" public/file.txt public public
    commit_path "$repo" private/file.txt fixture fixture
    git -C "$repo" config wt.includeScope private
    git -C "$repo" config wt.protectedPath private
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope public implicit-include
    assert_rc "included protected scope needs explicit selection" 1
}

test_locked_crypt_is_checked_before_branch_creation() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" vault/item.txt synthetic fixture
    commit_path "$repo" .gitattributes 'vault/** filter=git-crypt' attributes
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope vault locked
    assert_rc "missing crypt key refuses" 1
    assert_stderr_contains "crypt refusal names filter" "git-crypt"
    git -C "$repo" show-ref --verify --quiet refs/heads/locked
    assert_eq "locked start creates no branch" "$?" 1
    configure_crypt "$repo"
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope vault unlocked
    assert_rc "configured default key permits checkout" 0
    assert_file_exists "unlocked fixture is checked out" "$(get_stdout)/vault/item.txt"
}

test_named_crypt_key_is_required_independently() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" team/item.txt synthetic fixture
    commit_path "$repo" .gitattributes 'team/** filter=git-crypt-team' attributes
    configure_crypt "$repo"
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope team named-locked
    assert_rc "default key does not unlock named filter" 1
    configure_crypt "$repo" team
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope team named-unlocked
    assert_rc "matching named key permits checkout" 0
}

test_crypt_required_filter_and_driver_cannot_be_disabled() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" vault/item.txt synthetic fixture
    commit_path "$repo" .gitattributes 'vault/** filter=git-crypt' attributes
    configure_crypt "$repo"
    git -C "$repo" config filter.git-crypt.required false
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope vault disabled-filter
    assert_rc "disabled required filter refuses" 1
    git -C "$repo" config filter.git-crypt.required true
    git -C "$repo" config --unset filter.git-crypt.smudge
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope vault missing-driver
    assert_rc "missing smudge driver refuses" 1
}

test_cone_ancestor_files_are_checked_for_encryption() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" packages/ui/file.txt ui ui
    commit_path "$repo" packages/credentials.txt synthetic fixture
    commit_path "$repo" .gitattributes 'packages/credentials.txt filter=git-crypt' attributes
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope packages/ui ancestor-crypt
    assert_rc "encrypted ancestor file refuses sparse checkout" 1
    assert_stderr_contains "ancestor file is diagnosed" "packages/credentials.txt"
}

test_excluded_crypt_paths_do_not_require_keys() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" public/file.txt public public
    commit_path "$repo" vault/item.txt synthetic fixture
    commit_path "$repo" .gitattributes 'vault/** filter=git-crypt' attributes
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope public public-only
    assert_rc "excluded locked content does not block" 0
    assert_path_absent "locked directory is absent" "$(get_stdout)/vault/item.txt"
    run_wt_from "$repo" --root "$TEST_DIR/trees" full-locked
    assert_rc "full checkout still checks encrypted files" 1
}

test_attaching_branch_uses_its_own_committed_attributes() {
    local repo; repo="$(init_repo)"
    git -C "$repo" checkout -qb encrypted-task
    commit_path "$repo" vault/item.txt synthetic fixture
    commit_path "$repo" .gitattributes 'vault/** filter=git-crypt' attributes
    git -C "$repo" checkout -q main
    run_wt_from "$repo" --root "$TEST_DIR/trees" encrypted-task
    assert_rc "attached task attributes are inspected" 1
    assert_contains "task remains unattached" "$(git -C "$repo" worktree list --porcelain)" "branch refs/heads/main"
    assert_not_contains "no task worktree is registered" "$(git -C "$repo" worktree list --porcelain)" "branch refs/heads/encrypted-task"
}

test_land_guards_receive_context_and_keep_stdout_clean() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" guarded)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" feature.txt feature feature
    local before; before="$(git -C "$repo" rev-parse HEAD)"
    # shellcheck disable=SC2016 # "Expressions don't expand in single quotes, use double quotes for that." -- The configured command expands variables in its child process
    git -C "$repo" config wt.landGuard 'printf "guard output\n"; test "$2" = "$PWD" && test "$3" = main && test "$4" = guarded && test -d "$1"; exit 2'
    run_wt_from "$worktree" sync
    assert_rc "sync does not invoke land guard" 0
    run_wt_from "$worktree" land
    assert_rc "guard rejection is propagated" 2
    assert_eq "rejected guard leaves primary unchanged" "$(git -C "$repo" rev-parse HEAD)" "$before"
    assert_eq "guard stdout is not a result path" "$(get_stdout)" ""
    assert_stderr_contains "guard output is routed to stderr" "guard output"
    # shellcheck disable=SC2016 # "Expressions don't expand in single quotes, use double quotes for that." -- The configured command expands variables in its child process
    git -C "$repo" config wt.landGuard 'test "$2" = "$PWD" && test "$3" = main && test "$4" = guarded && test -d "$1"'
    git -C "$repo" config --add wt.landGuard 'printf "second guard\n"'
    run_wt_from "$worktree" land
    assert_rc "all configured guards accept context" 0
    assert_eq "accepted guard preserves path-only stdout" "$(get_stdout)" "$(cd "$repo" && pwd -P)"
    assert_stderr_contains "additional guard runs" "second guard"
}

test_invalid_sparse_policy_refuses_closed() {
    local repo; repo="$(init_repo)"
    git -C "$repo" config wt.sparseWorktrees maybe
    run_wt_from "$repo" --root "$TEST_DIR/trees" invalid-sparse
    assert_rc "invalid sparse boolean refuses" 2
    git -C "$repo" config wt.sparseWorktrees true
    git -C "$repo" config wt.includeScope ../outside
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope missing unsafe-include
    assert_rc "unsafe configured scope refuses" 2
}

test_extended_option_grammar() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" ui/file.txt ui ui
    run_wt_from "$repo" grammar --root="$TEST_DIR/trees" -sui
    assert_rc "interleaved glued and equal forms work" 0
    local worktree; worktree="$(fixture_worktree)" || { fixture_setup_failed; return 1; }
    run_wt_from "$repo" close --equivalent-tree-at="$(git -C "$repo" rev-parse HEAD)" -- grammar
    assert_rc "equal recovery commit is accepted" 0
    run_wt_from "$repo" --root "$TEST_DIR/trees" start -- close
    assert_rc "reserved command can be an explicit branch" 0
    run_wt_from "$repo" close --equivalent-tree-at=
    assert_rc "empty recovery commit refuses" 2
}

write_failing_git() {
    export WT_REAL_GIT
    WT_REAL_GIT="$(command -v git)"
    cat > "$SHIM_DIR/git" <<'SHIM'
#!/bin/bash
for argument in "$@"; do
    [ "$argument" != "${WT_FAIL_COMMAND:-}" ] || exit 128
done
exec "$WT_REAL_GIT" "$@"
SHIM
    chmod +x "$SHIM_DIR/git"
}

test_failed_branch_inspection_cannot_choose_the_wrong_checkout_commit() {
    local repo; repo="$(init_repo)"
    git -C "$repo" branch existing-task
    write_failing_git
    WT_FAIL_COMMAND=show-ref run_wt_from "$repo" --root "$TEST_DIR/trees" existing-task
    assert_rc "branch inspection error refuses start" 1
    assert_stderr_contains "branch inspection error is explained" "Cannot inspect local branch"
    assert_path_absent "failed branch inspection creates no storage" "$TEST_DIR/trees"
}

test_failed_git_inspection_never_reports_clean_or_rebases() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" inspection)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" feature.txt feature feature
    write_failing_git
    WT_FAIL_COMMAND=status run_wt_from "$worktree" status
    assert_rc "status failure refuses state report" 1
    assert_not_contains "failed status does not claim clean" "$(get_stdout)" 'CLEAN               yes'
    WT_FAIL_COMMAND=status run_wt_from "$worktree" land
    assert_rc "failed cleanliness blocks land" 1
    WT_FAIL_COMMAND=--git-path run_wt_from "$worktree" sync
    assert_rc "failed operation inspection blocks rebase" 1
    WT_FAIL_COMMAND=for-each-ref run_wt_from "$worktree" sync
    assert_rc "failed publication inspection blocks rebase" 1
    WT_FAIL_COMMAND=merge-base run_wt_from "$worktree" status
    assert_rc "failed ancestry inspection refuses report" 1
    WT_FAIL_COMMAND=worktree run_wt_from "$worktree" status
    assert_rc "failed registry read refuses" 1
}

test_recovery_accepts_full_sha256_ancestor_ids() {
    local repo; repo="$(GIT_DEFAULT_HASH=sha256 init_repo)"
    local worktree; worktree="$(start_task "$repo" hash-recovery)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" feature.txt feature feature
    commit_path "$repo" feature.txt feature replay
    local replay; replay="$(git -C "$repo" rev-parse HEAD)"
    commit_path "$repo" later.txt later later
    run_wt_from "$repo" close --equivalent-tree-at="$replay" hash-recovery
    assert_rc "full SHA-256 recovery succeeds" 0
    assert_path_absent "SHA-256 replay worktree is removed" "$worktree"
}

test_configured_directories_are_validated_at_checkout_commit() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" public/file.txt public public
    git -C "$repo" config wt.protectedPath missing/private
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope public invalid-protected
    assert_rc "missing protected directory refuses" 2
    git -C "$repo" config --unset wt.protectedPath
    git -C "$repo" config wt.projectRoot missing/packages
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope public invalid-project-root
    assert_rc "missing project root refuses" 2
}

test_protected_scope_inference_checks_cone_ancestor_files() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" private/ui/file.txt ui ui
    commit_path "$repo" private/top.txt fixture fixture
    git -C "$repo" config wt.projectRoot private
    git -C "$repo" config wt.protectedPath private
    run_wt_from "$repo/private/ui" --root "$TEST_DIR/trees" inferred-private
    assert_rc "nested inferred project still requires explicit selection" 1
}

test_failed_checkout_preserves_registered_worktree() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" vault/item.txt synthetic fixture
    commit_path "$repo" .gitattributes 'vault/** filter=git-crypt' attributes
    configure_crypt "$repo"
    git -C "$repo" config filter.git-crypt.smudge false
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope vault failed-checkout
    assert_rc "failed smudge is reported" 1
    assert_contains "failed worktree stays registered" "$(git -C "$repo" worktree list --porcelain)" 'branch refs/heads/failed-checkout'
    assert_stderr_contains "recovery is explained" 'preserved for inspection'
}

test_crypt_driver_can_find_shared_keys_in_linked_worktrees() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" vault/item.txt synthetic fixture
    commit_path "$repo" .gitattributes 'vault/** filter=git-crypt' attributes
    configure_crypt "$repo"
    # shellcheck disable=SC2016 # "Expressions don't expand in single quotes, use double quotes for that." -- The configured command expands variables in its child process
    git -C "$repo" config filter.git-crypt.smudge 'test -f "$(git rev-parse --git-dir)/git-crypt/keys/default" && cat'
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope vault sparse-crypt-state
    assert_rc "sparse crypt driver finds common key state" 0
    local worktree; worktree="$(fixture_worktree)" || { fixture_setup_failed; return 1; }
    assert_file_exists "sparse encrypted fixture is checked out" "$worktree/vault/item.txt"
    run_wt_from "$repo" --root "$TEST_DIR/trees" full-crypt-state
    assert_rc "full crypt driver finds common key state" 0
    worktree="$(fixture_worktree)" || { fixture_setup_failed; return 1; }
    assert_file_exists "full encrypted fixture is checked out" "$worktree/vault/item.txt"
    run_wt_from "$repo" close full-crypt-state
    assert_rc "crypt worktree cleanup succeeds" 0
    assert_file_exists "cleanup preserves shared key state" "$repo/.git/git-crypt/keys/default"
}

test_explicit_descendant_does_not_authorize_broader_protected_include() {
    local repo; repo="$(init_repo)"
    commit_path "$repo" private/chosen/file.txt chosen chosen
    commit_path "$repo" private/other/file.txt other other
    git -C "$repo" config wt.protectedPath private
    git -C "$repo" config wt.includeScope private
    run_wt_from "$repo" --root "$TEST_DIR/trees" --scope private/chosen too-broad
    assert_rc "narrow explicit scope cannot authorize protected siblings" 1
    git -C "$repo" show-ref --verify --quiet refs/heads/too-broad
    assert_eq "broader protected selection creates no branch" "$?" 1
}

test_failed_ancestry_inspection_preserves_exact_tree_recovery() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" failed-recovery)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" feature.txt feature task
    commit_path "$repo" feature.txt feature replay
    write_failing_git
    WT_FAIL_COMMAND=merge-base run_wt_from "$repo" close --equivalent-tree failed-recovery
    assert_rc "ancestry inspection error refuses exact-tree cleanup" 1
    assert_dir_exists "failed ancestry keeps task worktree" "$worktree"
    git -C "$repo" show-ref --verify --quiet refs/heads/failed-recovery
    assert_eq "failed ancestry keeps task branch" "$?" 0
}

test_sourced_lifecycle_handles_inherited_errexit() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" source-task)" || { fixture_setup_failed; return 1; }
    (
        cd "$worktree" || exit 1
        /bin/bash -ec '. "$1" status; printf "source-returned\n"; case "$-" in *e*) exit 0 ;; *) exit 9 ;; esac' bash "$UNDER_TEST"
    ) > "$TEST_DIR/stdout" 2> "$TEST_DIR/stderr"
    printf '%s\n' "$?" > "$TEST_DIR/rc"
    assert_rc "sourced status succeeds under errexit" 0
    assert_stdout_contains "caller continues after sourcing" 'source-returned'
    (
        cd "$repo" || exit 1
        /bin/bash -e "$UNDER_TEST" --root "$TEST_DIR/other-trees" errexit-start
    ) > "$TEST_DIR/stdout" 2> "$TEST_DIR/stderr"
    printf '%s\n' "$?" > "$TEST_DIR/rc"
    assert_rc "creation handles absent config under errexit" 0
}

test_ordered_storage_candidates_and_xdg_fallback() {
    local repo; repo="$(init_repo)"
    git -C "$repo" config --add wt.root "$TEST_DIR/first"
    git -C "$repo" config --add wt.root "$TEST_DIR/second"
    run_wt_from "$repo" root-first
    assert_rc "preferred root succeeds" 0
    assert_contains "first configured root wins" "$(get_stdout)" '/first/'
    git -C "$repo" config --unset-all wt.root
    printf 'blocked\n' > "$TEST_DIR/blocked-root"
    git -C "$repo" config --add wt.root "$TEST_DIR/blocked-root"
    run_wt_from "$repo" root-fallback
    assert_rc "unusable candidates fall back" 0
    assert_contains "XDG is the final fallback" "$(get_stdout)" '/state/wt/worktrees/'
}

test_explicit_storage_stays_strict_and_candidates_are_validated() {
    local repo; repo="$(init_repo)"
    git -C "$repo" config --add wt.root "$TEST_DIR/usable"
    printf 'blocked\n' > "$TEST_DIR/blocked-root"
    run_wt_from "$repo" --root "$TEST_DIR/blocked-root" strict-root
    assert_rc "explicit unavailable root refuses" 1
    assert_path_absent "explicit failure does not try fallback" "$TEST_DIR/usable"
    git -C "$repo" config --add wt.root relative/root
    run_wt_from "$repo" invalid-root-list
    assert_rc "invalid fallback list refuses" 2
    assert_path_absent "all candidates validate before creation" "$TEST_DIR/usable"
}

test_resuming_does_not_resolve_storage_candidates() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" resume-storage)" || { fixture_setup_failed; return 1; }
    git -C "$repo" config --add wt.root relative/root
    run_wt_from "$repo" resume-storage
    assert_rc "resume ignores unused root configuration" 0
    assert_eq "resume returns registered path" "$(get_stdout)" "$worktree"
}

test_program_name_override_preserves_wrapper_identity() {
    WT_PROGRAM_NAME=local-wt run_script --help
    assert_rc "wrapper display name help succeeds" 0
    assert_stdout_contains "help uses wrapper identity" 'local-wt - manage'
    WT_PROGRAM_NAME=local-wt run_script --unknown
    assert_rc "wrapper invalid argument refuses" 2
    assert_stderr_contains "diagnostic uses wrapper identity" '[ERR][local-wt]'
}

test_archive_preserves_dirty_untracked_and_ignored_work_and_start_restores() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" experiment)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" experiment.txt committed experiment
    local head; head="$(git -C "$worktree" rev-parse HEAD)"
    printf 'edited\n' > "$worktree/base.txt"
    printf 'staged\n' > "$worktree/staged.txt"
    git -C "$worktree" add -- staged.txt
    printf 'untracked\n' > "$worktree/draft.txt"
    mkdir "$worktree/ignored"
    printf 'retained output\n' > "$worktree/ignored/result.txt"
    local before; before="$(git -C "$worktree" status --porcelain=v1 --untracked-files=all)"
    run_wt_from "$repo" archive experiment --archive-root "$TEST_DIR/archive with spaces" --reason 'Keep rejected experiment'
    assert_rc "archive succeeds without integrating the branch" 0
    local archived; archived="$(fixture_worktree)" || { fixture_setup_failed; return 1; }
    assert_path_absent "active directory moved" "$worktree"
    assert_file_exists "untracked file retained" "$archived/draft.txt"
    assert_file_exists "ignored file retained" "$archived/ignored/result.txt"
    assert_eq "head retained" "$(git -C "$archived" rev-parse HEAD)" "$head"
    assert_eq "dirty state retained" "$(git -C "$archived" status --porcelain=v1 --untracked-files=all)" "$before"
    assert_eq "archive receipt verified" "$(git config --file "${archived%/*}/.wt-archive" --get wt.state)" archived
    run_wt_from "$repo" audit
    assert_rc "verified archive has no cleanup finding" 0
    assert_stdout_contains "archive reported" ARCHIVED
    run_wt_from "$repo" start experiment --root "$TEST_DIR/restored"
    assert_rc "explicit start restores archive into active storage" 0
    local restored; restored="$(fixture_worktree)" || { fixture_setup_failed; return 1; }
    assert_contains "restored into requested root" "$restored" "$TEST_DIR/restored/"
    assert_eq "restored edits retained" "$(git -C "$restored" status --porcelain=v1 --untracked-files=all)" "$before"
    assert_file_exists "restored ignored file retained" "$restored/ignored/result.txt"
}

test_archive_refuses_clean_integrated_work_in_favor_of_close() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" completed)" || { fixture_setup_failed; return 1; }
    printf 'Finder metadata\n' > "$worktree/.DS_Store"
    run_wt_from "$repo" archive completed --archive-root "$TEST_DIR/archives" --reason Keep
    assert_rc "integrated work cannot take the archive shortcut" 1
    assert_stderr_contains "integrated work recommends guarded closure" 'wt close'
    assert_dir_exists "refusal preserves the worktree" "$worktree"
    assert_path_absent "refusal creates no archive storage" "$TEST_DIR/archives"
    run_wt_from "$repo" close completed
    assert_rc "recommended close completes cleanup" 0
    assert_path_absent "guarded close removes the worktree" "$worktree"
}

test_archived_work_becomes_review_due_without_mutation() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" experiment)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" experiment.txt committed experiment
    run_wt_from "$repo" archive experiment --archive-root "$TEST_DIR/archives" --reason Benchmark
    assert_rc "valuable unfinished work can be archived" 0
    local archived; archived="$(fixture_worktree)" || { fixture_setup_failed; return 1; }
    local receipt="${archived%/*}/.wt-archive"
    git config --file "$receipt" wt.created "$(( $(date +%s) - 8 * 86400 ))"
    local before; before="$(cat "$receipt")"
    local registered; registered="$(git -C "$repo" worktree list --porcelain)"
    run_wt_from "$repo" audit
    assert_rc "archives require review after the age threshold" 4
    assert_stdout_contains "aged archive has a distinct review finding" ARCHIVE_REVIEW_DUE
    assert_stdout_contains "archive review retains its purpose" Benchmark
    assert_eq "archive audit does not rewrite the receipt" "$(cat "$receipt")" "$before"
    assert_eq "archive audit does not change registrations" "$(git -C "$repo" worktree list --porcelain)" "$registered"
    assert_file_exists "review never disposes of archived work" "$archived/experiment.txt"
}

test_audit_prefers_closing_archived_work_after_integration() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" experiment)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" experiment.txt committed experiment
    run_wt_from "$repo" archive experiment --archive-root "$TEST_DIR/archives" --reason Benchmark
    assert_rc "unintegrated work can be archived" 0
    local archived; archived="$(fixture_worktree)" || { fixture_setup_failed; return 1; }
    git -C "$repo" merge --ff-only experiment > "$TEST_DIR/merge.log" 2>&1
    run_wt_from "$repo" audit
    assert_rc "integration turns an archive into a cleanup finding" 4
    assert_stdout_contains "integrated archive is distinguished" INTEGRATED_ARCHIVE
    assert_file_exists "audit preserves the archive for guarded cleanup" "$archived/experiment.txt"
    run_wt_from "$repo" start experiment --root "$TEST_DIR/restored"
    assert_rc "integrated archive can be restored for cleanup" 0
    run_wt_from "$repo" close experiment
    assert_rc "restored integrated archive closes normally" 0
}

test_archive_requires_reason_and_refuses_locked_or_busy_worktrees() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" experiment)" || { fixture_setup_failed; return 1; }
    run_wt_from "$repo" archive experiment --archive-root "$TEST_DIR/archives"
    assert_rc "archive requires explicit reason" 2
    assert_dir_exists "missing reason preserves work" "$worktree"
    git -C "$repo" worktree lock "$worktree"
    run_wt_from "$repo" archive experiment --archive-root "$TEST_DIR/archives" --reason Keep
    assert_rc "archive refuses locked worktree" 1
    git -C "$repo" worktree unlock "$worktree"
    cat > "$SHIM_DIR/lsof" <<'SHIM'
#!/bin/bash
printf '12345\n'
exit 0
SHIM
    chmod +x "$SHIM_DIR/lsof"
    run_wt_from "$repo" archive experiment --archive-root "$TEST_DIR/archives" --reason Keep
    assert_rc "archive refuses open files" 1
    assert_dir_exists "busy worktree preserved" "$worktree"
    assert_stderr_contains "busy refusal explained" 'open files'
}

test_archive_rejects_destination_inside_worktree_and_failed_move_is_auditable() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" experiment)" || { fixture_setup_failed; return 1; }
    run_wt_from "$repo" archive experiment --archive-root "$worktree/inside" --reason Keep
    assert_rc "archive refuses a nested destination" 2
    assert_path_absent "unsafe destination not created" "$worktree/inside"
    printf 'experiment\n' > "$worktree/base.txt"
    export WT_REAL_GIT; WT_REAL_GIT="$(command -v git)"
    cat > "$SHIM_DIR/git" <<'SHIM'
#!/bin/bash
if [ "$1" = -C ] && [ "$3" = worktree ] && [ "$4" = move ]; then exit 1; fi
exec "$WT_REAL_GIT" "$@"
SHIM
    chmod +x "$SHIM_DIR/git"
    run_wt_from "$repo" archive experiment --archive-root "$TEST_DIR/archives" --reason Keep
    assert_rc "failed move remains failure" 1
    assert_dir_exists "failed move preserves original" "$worktree"
    run_wt_from "$repo" audit
    assert_rc "unfinished archive remains an audit finding" 4
    assert_stdout_contains "archive failure visible" ARCHIVE_PENDING
}

test_audit_reports_integrated_orphan_missing_and_review_age_without_mutation() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" completed)" || { fixture_setup_failed; return 1; }
    local registered; registered="$(git -C "$repo" worktree list --porcelain)"
    local refs; refs="$(git -C "$repo" show-ref)"
    mkdir "$TEST_DIR/worktrees/orphan"
    printf 'gitdir: /missing/admin\n' > "$TEST_DIR/worktrees/orphan/.git"
    run_wt_from "$repo" audit --root "$TEST_DIR/worktrees"
    assert_rc "audit findings use exit 4" 4
    assert_stdout_contains "integrated leftovers reported" INTEGRATED
    assert_stdout_contains "orphan reported" ORPHAN
    assert_eq "audit does not alter refs" "$(git -C "$repo" show-ref)" "$refs"
    assert_eq "audit does not alter registrations" "$(git -C "$repo" worktree list --porcelain)" "$registered"
    commit_path "$worktree" feature.txt feature feature
    run_wt_from "$repo" audit --stale-days 0
    assert_rc "age prompts review without deletion" 4
    assert_stdout_contains "review age reported" REVIEW_DUE
    assert_dir_exists "review age does not delete work" "$worktree"
    mv "$worktree" "$TEST_DIR/displaced"
    run_wt_from "$repo" audit
    assert_rc "missing registration is a finding" 4
    assert_stdout_contains "missing worktree reported" MISSING
}

test_archive_root_configuration_and_argument_validation() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" experiment)" || { fixture_setup_failed; return 1; }
    commit_path "$worktree" experiment.txt committed experiment
    git -C "$repo" config wt.archiveRoot "$TEST_DIR/configured-archive"
    run_wt_from "$repo" archive experiment --reason Keep
    assert_rc "configured archive root works" 0
    assert_contains "configured archive root selected" "$(get_stdout)" "$TEST_DIR/configured-archive/"
    run_wt_from "$repo" audit --stale-days nope
    assert_rc "invalid age refuses" 2
    run_wt_from "$repo" status experiment --archive-root "$TEST_DIR/unused"
    assert_rc "archive root requires archive" 2
    assert_path_absent "unused archive root not created" "$TEST_DIR/unused"
    worktree="$(start_task "$repo" empty-config)" || { fixture_setup_failed; return 1; }
    git -C "$repo" config wt.archiveRoot ''
    run_wt_from "$repo" archive empty-config --reason Keep
    assert_rc "empty archive configuration refuses" 2
    assert_dir_exists "invalid configuration preserves source" "$worktree"
    assert_path_absent "invalid configuration does not create the fallback" "$XDG_DATA_HOME/wt/archive"
}

test_archive_refuses_active_operations_submodules_and_unusable_lsof() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" experiment)" || { fixture_setup_failed; return 1; }
    local admin; admin="$(git -C "$worktree" rev-parse --path-format=absolute --git-dir)"
    git -C "$worktree" rev-parse HEAD > "$admin/MERGE_HEAD"
    run_wt_from "$repo" archive experiment --archive-root "$TEST_DIR/archives" --reason Keep
    assert_rc "active operation refuses archive" 1
    assert_dir_exists "operation refusal preserves directory" "$worktree"
    rm "$admin/MERGE_HEAD"
    git -C "$worktree" update-index --add --cacheinfo "160000,$(git -C "$worktree" rev-parse HEAD),vendor"
    run_wt_from "$repo" archive experiment --archive-root "$TEST_DIR/archives" --reason Keep
    assert_rc "submodule-bearing task refuses archive" 1
    git -C "$worktree" update-index --force-remove vendor
    cat > "$SHIM_DIR/lsof" <<'SHIM'
#!/bin/bash
exit 127
SHIM
    chmod +x "$SHIM_DIR/lsof"
    run_wt_from "$repo" archive experiment --archive-root "$TEST_DIR/archives" --reason Keep
    assert_rc "archive-only dependency failure is distinct" 3
    run_wt_from "$repo" audit
    assert_rc "audit does not require lsof" 4
    assert_path_absent "all refusals avoid archive creation" "$TEST_DIR/archives"
}

test_archive_receipt_failure_preserves_moved_work_and_audit_reports_pending() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" experiment)" || { fixture_setup_failed; return 1; }
    printf 'keep me\n' > "$worktree/untracked.txt"
    export WT_REAL_GIT; WT_REAL_GIT="$(command -v git)"
    cat > "$SHIM_DIR/git" <<'SHIM'
#!/bin/bash
if [ "$1" = config ] && [ "$4" = wt.state ] && [ "$5" = archived ]; then exit 1; fi
exec "$WT_REAL_GIT" "$@"
SHIM
    chmod +x "$SHIM_DIR/git"
    run_wt_from "$repo" archive experiment --archive-root "$TEST_DIR/archives" --reason Keep
    assert_rc "late receipt failure remains an error" 1
    local moved; moved="$(git -C "$repo" for-each-ref --format='%(worktreepath)' refs/heads/experiment)"
    assert_file_exists "late failure preserves untracked work" "$moved/untracked.txt"
    assert_path_absent "source moved only once" "$worktree"
    run_wt_from "$repo" audit
    assert_rc "late receipt failure is auditable" 4
    assert_stdout_contains "late receipt diagnostic" ARCHIVE_PENDING
    run_wt_from "$repo" start experiment
    assert_rc "pending archive is not silently resumed" 1
}

test_early_archive_receipt_failure_is_visible_without_moving_work() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" experiment)" || { fixture_setup_failed; return 1; }
    printf 'keep me\n' > "$worktree/untracked.txt"
    export WT_REAL_GIT; WT_REAL_GIT="$(command -v git)"
    cat > "$SHIM_DIR/git" <<'SHIM'
#!/bin/bash
if [ "$1" = config ] && [ "$4" = wt.reason ]; then exit 1; fi
exec "$WT_REAL_GIT" "$@"
SHIM
    chmod +x "$SHIM_DIR/git"
    run_wt_from "$repo" archive experiment --archive-root "$TEST_DIR/archives" --reason Keep
    assert_rc "early receipt failure remains an error" 1
    assert_stderr_contains "receipt failure identifies recovery metadata" 'receipt'
    assert_file_exists "early receipt failure preserves source" "$worktree/untracked.txt"
    run_wt_from "$repo" audit
    assert_rc "early receipt failure is auditable" 4
    assert_stdout_contains "early failure identifies incomplete archive" ARCHIVE_PENDING
}

test_start_and_resume_report_verified_paths_when_stdout_is_captured() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" captured)" || { fixture_setup_failed; return 1; }
    assert_stderr_contains "captured creation retains path evidence" "[INF][wt] Worktree ready: $worktree"
    run_wt_from "$repo" start captured
    assert_rc "resume succeeds" 0
    assert_stderr_contains "resume retains path evidence" "[INF][wt] Worktree ready: $worktree"
    assert_eq "stdout remains path-only" "$(get_stdout)" "$worktree"
}

test_audit_invalidates_retention_after_branch_rename() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" experiment)" || { fixture_setup_failed; return 1; }
    printf 'edited\n' > "$worktree/base.txt"
    local admin; admin="$(git -C "$worktree" rev-parse --path-format=absolute --git-dir)"
    git config --file "$admin/wt-retained" wt.branchref refs/heads/experiment
    git config --file "$admin/wt-retained" wt.head "$(git -C "$worktree" rev-parse HEAD)"
    git -C "$worktree" status --porcelain=v1 -z --untracked-files=all > "$TEST_DIR/retained-status"
    git config --file "$admin/wt-retained" wt.status "$(git -C "$worktree" hash-object "$TEST_DIR/retained-status")"
    git config --file "$admin/wt-retained" wt.reason 'Awaiting review'
    git config --file "$admin/wt-retained" wt.updated "$(date +%s)"
    run_wt_from "$repo" audit
    assert_rc "matching branch retention is accepted" 0
    assert_stdout_contains "retention reason is visible" RETAINED
    git -C "$worktree" branch -m renamed
    run_wt_from "$repo" audit
    assert_rc "renamed branch invalidates retention" 4
    assert_stdout_contains "rename requires fresh disposition" RETENTION_CHANGED
}

test_audit_inspection_errors_are_incomplete_not_orphan_findings() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" experiment)" || { fixture_setup_failed; return 1; }
    export WT_REAL_GIT; WT_REAL_GIT="$(command -v git)"
    export WT_BAD_TREE="$worktree"
    cat > "$SHIM_DIR/git" <<'SHIM'
#!/bin/bash
if [ "$1" = rev-parse ] && [ "$2" = --is-inside-work-tree ] && [ "$PWD" = "$WT_BAD_TREE" ]; then exit 1; fi
exec "$WT_REAL_GIT" "$@"
SHIM
    chmod +x "$SHIM_DIR/git"
    run_wt_from "$repo" audit
    assert_rc "failed Git inspection returns incomplete audit" 1
    assert_stdout_contains "inspection failure is visible" INSPECTION_FAILED
}

test_audit_preserves_uncommitted_tasks_as_active_instead_of_cleanup_candidates() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" experiment)" || { fixture_setup_failed; return 1; }
    printf 'active work\n' > "$worktree/base.txt"
    run_wt_from "$repo" audit
    assert_rc "uncommitted work is not an integrated cleanup candidate" 0
    assert_stdout_contains "uncommitted task remains active" ACTIVE
    assert_eq "active edits are preserved" "$(cat "$worktree/base.txt")" 'active work'
}

test_archive_and_audit_follow_explicit_root_aliases_safely() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" experiment)" || { fixture_setup_failed; return 1; }
    ln -s "$TEST_DIR/worktrees" "$TEST_DIR/active-alias"
    run_wt_from "$repo" audit --root "$TEST_DIR/active-alias"
    assert_rc "read-only audit accepts a storage alias" 4
    assert_stdout_contains "aliased audit inspects the task" INTEGRATED
    mkdir "$TEST_DIR/archive-base"
    ln -s "$TEST_DIR/archive-base" "$TEST_DIR/archive-alias"
    printf 'experiment\n' > "$worktree/base.txt"
    run_wt_from "$repo" archive experiment --archive-root "$TEST_DIR/archive-alias/nested" --reason Keep
    assert_rc "archive accepts an explicit ancestor alias" 0
    assert_file_exists "aliased archive preserves source" "$(get_stdout)/base.txt"
}

test_audit_finder_metadata_does_not_hide_integrated_cleanup_candidates() {
    local repo; repo="$(init_repo)"
    local worktree; worktree="$(start_task "$repo" completed)" || { fixture_setup_failed; return 1; }
    printf 'Finder metadata\n' > "$worktree/.DS_Store"
    run_wt_from "$repo" audit
    assert_rc "untracked Finder metadata does not hide integration" 4
    assert_stdout_contains "Finder-only leftover is reported" INTEGRATED
    assert_file_exists "read-only audit preserves metadata" "$worktree/.DS_Store"
}

test_failed_setup_never_switches_the_callers_repository_branch() {
    local repo; repo="$(init_repo)"
    (
        cd "$repo" || exit 1
        UNDER_TEST="$TEST_DIR/missing-executable"
        commit_path() { return 1; }
        test_linear_history_is_default_and_merge_history_needs_repo_opt_out
    ) > "$TEST_DIR/failed-setup.log" 2>&1
    assert_eq "failed setup never falls back to the caller checkout" "$(git -C "$repo" branch --show-current)" main
    assert_eq "failed setup creates no caller-side test branch" "$(git -C "$repo" branch --list task/side)" ''
    assert_contains "failed setup remains an explicit test failure" "$(cat "$TEST_DIR/failed-setup.log")" '[FAIL]'
}

run_tests "$@"
