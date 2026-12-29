#!/usr/bin/env sh

# Synopsis:
# Run the program that bin/build-program.sh built, once.

# Arguments:
# $1: path to the folder that holds the built program

# The caller sets INTEROP_CALLS and INTEROP_REPLIES to the paths of two named
# pipes, and the program's library uses them.

# Output:
# The program's output, error output and exit code.
# If INTEROP_CALLS is set, each line of main.gleam that runs is also sent on the
# calls pipe as @line_started, and each variable it binds as @variable_changed.
# The program's prints go on the calls pipe as @stdout_written, in place of the
# output. If the program crashes, the error is sent as @error_raised, with an
# @error_frame_added for each frame in main.gleam.

# Example:
# INTEROP_CALLS=/tmp/calls INTEROP_REPLIES=/tmp/replies ./bin/run-program.sh path/to/program/folder/

if [ -z "$1" ]; then
  echo "usage: ./bin/run-program.sh path/to/program/folder/" >&2
  exit 1
fi

# The program inherits this open end of the calls pipe, so a caller that reads
# the pipe until it closes also reads the program's calls.
# If the traced build of main.beam failed, the program runs untraced.
if [ -n "${INTEROP_CALLS:-}" ]; then
    exec 9> "${INTEROP_CALLS}"
    if [ -f "$1/.worlds/untraced" ]; then
        printf '@launched\ttests.results_per_test\tprograms.stdout\tprograms.structured_errors\tprograms.stdout_per_line\n' >&9
    else
        printf '@launched\ttests.results_per_test\tprograms.stdout\tprograms.structured_errors\tprograms.executed_lines\tprograms.stdout_per_line\n' >&9
    fi
fi

cd "$1" || exit 1

if [ ! -f program/build/dev/erlang/program/ebin/main.beam ] || [ ! -d .worlds ]; then
  echo "The program has not been built. Build it with bin/build-program.sh first." >&2
  exit 1
fi

# This is what `gleam run` starts, without the build tool in front of it.
# worlds_main runs main:main/0 inside worlds_trace, worlds_stdout and worlds_errors.
exec erl -pa program/build/dev/erlang/*/ebin -pa .worlds -noinput -eval 'program@@main:run(worlds_main)'
