#!/usr/bin/env zsh

TEST_DIR="${0:A:h}"
REPO_DIR="${TEST_DIR:h}"
source "${TEST_DIR}/testlib.sh"

assert_not_contains() {
    local haystack="$1"
    local needle="$2"
    local message="${3:-text contains unexpected value}"
    case "$haystack" in
        *"$needle"*) fail_test "$message: found '$needle'" ;;
    esac
}

make_trash_fixture() {
    TEST_TMP=$(mktemp -d)
    mkdir -p "${TEST_TMP}/home" "${TEST_TMP}/data"
    TRASH_DIR="${TEST_TMP}/home/.mytrash"
    TRASH_DIRS=("$TRASH_DIR")
    source "${REPO_DIR}/zsh/trash.zsh" >/dev/null 2>&1
}

cleanup_fixture() {
    /bin/rm -rf "$TEST_TMP"
}

test_same_device_trash_is_selected() {
    make_trash_fixture
    trap cleanup_fixture EXIT
    mkdir -p "${TEST_TMP}/data/sub"

    local picked
    picked=$(delfile_trash_pick "${TEST_TMP}/data/sub")
    assert_eq "$TRASH_DIR" "$picked" "same-device trash should be picked"
}

test_missing_candidate_falls_back_to_trash() {
    make_trash_fixture
    trap cleanup_fixture EXIT
    TRASH_DIRS=("${TEST_TMP}/no-such-parent/.mytrash")
    mkdir -p "${TEST_TMP}/data/sub"

    local picked rc
    picked=$(delfile_trash_pick "${TEST_TMP}/data/sub")
    rc=$?
    assert_eq "${TEST_TMP}/no-such-parent/.mytrash" "$picked" "fallback should use the first TRASH_DIRS entry"
    assert_eq "1" "$rc" "fallback should report no same-device match"
}

test_flags_are_ignored() {
    make_trash_fixture
    trap cleanup_fixture EXIT
    echo x > "${TEST_TMP}/data/a.txt"

    func_delfile -rf "${TEST_TMP}/data/a.txt" >/dev/null

    [ ! -e "${TEST_TMP}/data/a.txt" ] || fail_test "target should be moved"
    local count
    count=$(ls -A "$TRASH_DIR" | /usr/bin/grep -c '_a\.txt$')
    assert_eq "1" "$count" "exactly one trash entry expected"
}

test_helpers_survive_snapshot_filter() {
    make_trash_fixture
    trap cleanup_fixture EXIT
    echo x > "${TEST_TMP}/data/c.txt"

    # Claude Code 的 shell 快照会丢弃单下划线开头的函数，这里模拟该环境
    unfunction _trash_dev _trash_pick _trash_dirs 2>/dev/null
    local name
    for name in delfile_trash_dev delfile_trash_pick delfile_trash_dirs; do
        [ -n "${functions[$name]}" ] || fail_test "$name should be defined"
    done

    func_delfile "${TEST_TMP}/data/c.txt" >/dev/null

    [ ! -e "${TEST_TMP}/data/c.txt" ] || fail_test "target should be moved without _trash_* helpers"
    local count
    count=$(ls -A "$TRASH_DIR" | /usr/bin/grep -c '_c\.txt$')
    assert_eq "1" "$count" "exactly one trash entry expected"
}

test_empty_trash_dirs_falls_back_at_runtime() {
    make_trash_fixture
    trap cleanup_fixture EXIT
    echo x > "${TEST_TMP}/data/d.txt"

    # shell 快照只保存函数和已 export 的环境变量，TRASH_DIRS 是 zsh 数组、无法 export，
    # 顶层赋值也不会被捕获，所以运行时可能是空数组；兜底必须在函数内部生效
    local saved_home="$HOME"
    HOME="${TEST_TMP}/home"
    unset TRASH_DIRS

    local out
    out=$(func_delfile "${TEST_TMP}/data/d.txt" 2>&1)
    local rc=$?
    HOME="$saved_home"

    assert_not_contains "$out" "未找到可用的回收站目录" "runtime fallback should provide a trash dir"
    assert_eq "0" "$rc" "fallback delete should succeed"
    [ ! -e "${TEST_TMP}/data/d.txt" ] || fail_test "target should be moved using the fallback trash"
    [ -d "${TEST_TMP}/home/.mytrash" ] || fail_test "fallback trash dir should be created under HOME"
}

test_configured_trash_dirs_are_not_overwritten() {
    make_trash_fixture
    trap cleanup_fixture EXIT

    delfile_trash_init
    assert_eq "1" "${#TRASH_DIRS[@]}" "existing TRASH_DIRS must not be replaced by the fallback"
    assert_eq "$TRASH_DIR" "${TRASH_DIRS[1]}" "existing TRASH_DIRS content must be kept"
}

test_failure_returns_nonzero() {
    make_trash_fixture
    trap cleanup_fixture EXIT

    func_delfile "${TEST_TMP}/data/nope" >/dev/null 2>&1
    assert_eq "1" "$?" "deleting a missing target must not report success"

    echo x > "${TEST_TMP}/data/e.txt"
    func_delfile "${TEST_TMP}/data/e.txt" >/dev/null 2>&1
    assert_eq "0" "$?" "a successful delete must return zero"
}

test_dot_and_dotdot_are_refused() {
    make_trash_fixture
    trap cleanup_fixture EXIT
    cd "${TEST_TMP}/data" || fail_test "cannot enter fixture"
    echo keep > sentinel

    local out_dot out_dotdot
    out_dot=$(func_delfile . 2>&1)
    out_dotdot=$(func_delfile .. 2>&1)

    assert_contains "$out_dot" "拒绝操作" "dot should be refused"
    assert_contains "$out_dotdot" "拒绝操作" "dotdot should be refused"
    [ -f sentinel ] || fail_test "fixture must stay intact"
}

test_missing_target_is_reported() {
    make_trash_fixture
    trap cleanup_fixture EXIT

    local out
    out=$(func_delfile "${TEST_TMP}/data/nope" 2>&1)
    assert_contains "$out" "不存在" "missing target should be reported"
}

test_mv_failure_is_not_reported_as_success() {
    make_trash_fixture
    trap cleanup_fixture EXIT
    echo x > "${TEST_TMP}/data/b.txt"

    mv() { return 1 }
    local out
    out=$(func_delfile "${TEST_TMP}/data/b.txt" 2>&1)
    unset -f mv

    assert_contains "$out" "移动失败" "mv failure should be reported"
    assert_not_contains "$out" "已移动" "mv failure must not print success"
}

test_trash_dirs_lists_existing_only() {
    make_trash_fixture
    trap cleanup_fixture EXIT
    mkdir -p "$TRASH_DIR"
    TRASH_DIRS=("$TRASH_DIR" "${TEST_TMP}/no-such-parent/.mytrash")

    local out
    out=$(delfile_trash_dirs)
    assert_eq "$TRASH_DIR" "$out" "only existing trash dirs should be listed"
}

test_restore_moves_files_back() {
    make_trash_fixture
    trap cleanup_fixture EXIT
    mkdir -p "$TRASH_DIR" "${TEST_TMP}/data"
    echo restored > "${TEST_TMP}/data/restored.txt"
    func_delfile "${TEST_TMP}/data/restored.txt" >/dev/null
    cd "${TEST_TMP}/data" || fail_test "cannot enter fixture"

    printf 'y\n' | func_delback >/dev/null 2>&1

    local count
    count=$(ls -A "${TEST_TMP}/data" | /usr/bin/grep -c '_restored\.txt$')
    assert_eq "1" "$count" "file should be restored (trash name retained)"
}

test_clear_empties_trash() {
    make_trash_fixture
    trap cleanup_fixture EXIT
    mkdir -p "$TRASH_DIR"
    echo junk > "${TEST_TMP}/data/junk.txt"
    func_delfile "${TEST_TMP}/data/junk.txt" >/dev/null

    printf 'y\n' | func_delclear >/dev/null 2>&1

    local left
    left=$(ls -A "$TRASH_DIR" | wc -l | tr -d ' ')
    assert_eq "0" "$left" "trash should be empty after clear"
}

run_test 'same-device trash is selected' test_same_device_trash_is_selected
run_test 'missing candidate falls back to TRASH' test_missing_candidate_falls_back_to_trash
run_test 'rm flags are ignored' test_flags_are_ignored
run_test 'helpers survive snapshot filter' test_helpers_survive_snapshot_filter
run_test 'empty TRASH_DIRS falls back at runtime' test_empty_trash_dirs_falls_back_at_runtime
run_test 'configured TRASH_DIRS are kept' test_configured_trash_dirs_are_not_overwritten
run_test 'failure returns nonzero' test_failure_returns_nonzero
run_test 'dot and dotdot are refused' test_dot_and_dotdot_are_refused
run_test 'missing target is reported' test_missing_target_is_reported
run_test 'mv failure is reported as failure' test_mv_failure_is_not_reported_as_success
run_test 'trash dirs lists existing only' test_trash_dirs_lists_existing_only
run_test 'restore moves files back' test_restore_moves_files_back
run_test 'clear empties trash' test_clear_empties_trash

finish_tests
