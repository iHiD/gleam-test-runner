#!/usr/bin/env sh

# Synopsis:
# Test bin/build-program.sh and bin/run-program.sh by building the programs in
# program-tests/ and running them with a stand-in for the caller on the other
# end of the two named pipes.

# Output:
# Outputs what differs from the expected calls, output and exit codes.

# Example:
# ./bin/run-program-tests.sh

exit_code=0
work_dir=$(mktemp -d)

# Copies a program's folder to a place the build can write to, and builds it.
# $1: program folder
build_program() {
  rm -rf "${work_dir}/program"
  cp -r "$1" "${work_dir}/program"
  bin/build-program.sh "${work_dir}/program" > "${work_dir}/build-output" 2>&1
  build_exit_code=$?
}

# Builds a program with a reader on the calls pipe, and keeps every line it reads.
# $1: program folder
build_program_with_pipe() {
  rm -rf "${work_dir}/program" "${work_dir}/calls"
  cp -r "$1" "${work_dir}/program"
  mkfifo "${work_dir}/calls"
  cat "${work_dir}/calls" > "${work_dir}/build-calls" &
  INTEROP_CALLS="${work_dir}/calls" bin/build-program.sh "${work_dir}/program" > "${work_dir}/build-output" 2>&1
  build_exit_code=$?
  wait
}

# Runs the built program, records each call as name:line, and answers each one.
# It keeps each error event whole, in the order they came.
# The program can move twice, and the test chooses the reply to turn_left.
# $1: reply to turn_left
run_program() {
  rm -f "${work_dir}/calls" "${work_dir}/replies"
  mkfifo "${work_dir}/calls" "${work_dir}/replies"
  : > "${work_dir}/received"
  : > "${work_dir}/errors"

  INTEROP_CALLS="${work_dir}/calls" INTEROP_REPLIES="${work_dir}/replies" \
    bin/run-program.sh "${work_dir}/program" > "${work_dir}/output" 2> "${work_dir}/error-output" &
  program=$!

  # A program that never opens the pipes would leave these opens waiting, so they run in the background.
  (
    exec 3< "${work_dir}/calls" 4> "${work_dir}/replies"
    moves=0
    while IFS="$(printf '\t')" read -r name line <&3; do
      case "${name}" in
        @error_*) printf '%s\t%s\n' "${name}" "${line}" >> "${work_dir}/errors" ;;
        *) echo "${name}:${line}" >> "${work_dir}/received" ;;
      esac
      case "${name}" in @*) continue ;; esac
      case "${name}" in
        can_move)
          if [ "${moves}" -lt 2 ]; then printf 'ok\ttrue\n' >&4; else printf 'ok\tfalse\n' >&4; fi
          ;;
        move)
          moves=$((moves + 1))
          printf 'ok\n' >&4
          ;;
        turn_left) printf '%b\n' "$1" >&4 ;;
        *) printf 'ok\n' >&4 ;;
      esac
    done
  ) &
  caller=$!

  wait "${program}"
  program_exit_code=$?
  kill "${caller}" 2> /dev/null
  wait "${caller}" 2> /dev/null
  received=$(tr '\n' ' ' < "${work_dir}/received")
  output=$(tr '\n' ' ' < "${work_dir}/output")
  errors=$(cat "${work_dir}/errors")
}

check() {
  if [ "$2" != "$3" ]; then
    echo "$1: expected '$3', got '$2'"
    exit_code=1
  fi
}

launched="$(printf '@launched\ttests.results_per_test\tprograms.stdout\tprograms.structured_errors')"
expected_calls="$(printf '@launched:tests.results_per_test\tprograms.stdout\tprograms.structured_errors') program_started:0 can_move:12 move:14 can_move:12 move:14 can_move:12 turn_left:7 "

echo "maze: one build, then three runs of it"
build_program program-tests/maze
check "maze: build exit code" "${build_exit_code}" 0
check "maze: build output" "$(cat "${work_dir}/build-output")" ""
# The runs below would fail if they needed the code, because only the built files are left.
rm "${work_dir}"/program/*.gleam "${work_dir}"/program/*.erl "${work_dir}/program/preprocess.escript"
rm -r "${work_dir}/program/program/src"

run_program 'ok'
check "maze, ok: calls" "${received}" "${expected_calls}"
check "maze, ok: output" "${output}" "Starting Finished "
check "maze, ok: exit code" "${program_exit_code}" 0

run_program 'done'
check "maze, done: calls" "${received}" "${expected_calls}"
check "maze, done: output" "${output}" "Starting "
check "maze, done: exit code" "${program_exit_code}" 0

run_program 'error\tYou walked into a wall'
check "maze, error: calls" "${received}" "${expected_calls}"
check "maze, error: output" "${output}" "Starting "
check "maze, error: exit code" "${program_exit_code}" 1

echo "does-not-compile: the build fails and names the line"
build_program program-tests/does-not-compile
check "does-not-compile: build exit code" "${build_exit_code}" 1
if ! grep -q ' main.gleam:5:' "${work_dir}/build-output"; then
  echo "does-not-compile: the build's output doesn't name line 5"
  cat "${work_dir}/build-output"
  exit_code=1
fi

echo "does-not-compile: the build sends the error"
build_program_with_pipe program-tests/does-not-compile
check "does-not-compile: build exit code with a pipe" "${build_exit_code}" 1
check "does-not-compile: build calls" "$(cat "${work_dir}/build-calls")" "$(printf '%s\n' "${launched}" \
  '@error_raised	compile	5	Type mismatch	Expected type:\n\n    Int\n\nFound type:\n\n    String	file	main.gleam	start_column	20	end_column	26	raw	error: Type mismatch\n  ┌─ main.gleam:5:20\n  │\n5 │   let count: Int = "three"\n  │                    ^^^^^^^\n\nExpected type:\n\n    Int\n\nFound type:\n\n    String')"

echo "does-not-compile: a run of a program that was never built"
run_program 'ok'
check "does-not-compile: run exit code" "${program_exit_code}" 1
check "does-not-compile: calls" "${received}" ""

echo "crashes: the run sends the error with a frame for each call"
build_program program-tests/crashes
check "crashes: build exit code" "${build_exit_code}" 0
run_program 'ok'
check "crashes: exit code" "${program_exit_code}" 1
check "crashes: output" "${output}" "Starting "
check "crashes: errors" "${errors}" "$(printf '%s\n' \
  '@error_raised	runtime	20	let_assert	Pattern match failed, no pattern matched the value.	file	main.gleam	raw	runtime error: let assert\n\nPattern match failed, no pattern matched the value.\n\nunmatched value:\n  1\n\nstacktrace:\n  main.-check/1-fun-0- main.gleam:20\n  gleam/list.map gleam/list.gleam:387\n  main.check main.gleam:19\n  main.count main.gleam:14\n  main.main main.gleam:8' \
  '@error_frame_added	20	main.gleam	fn in main.check' \
  '@error_frame_added	19	main.gleam	main.check' \
  '@error_frame_added	14	main.gleam	main.count' \
  '@error_frame_added	8	main.gleam	main.main')"
if ! grep -q 'main.count' "${work_dir}/error-output"; then
  echo "crashes: the error output doesn't show the crash as Gleam prints it"
  cat "${work_dir}/error-output"
  exit_code=1
fi

if [ ${exit_code} -eq 0 ]; then
  echo "run-program tests passed"
fi

exit ${exit_code}
