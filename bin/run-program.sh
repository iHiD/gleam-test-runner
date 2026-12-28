#!/usr/bin/env sh

# Synopsis:
# Run the program that bin/build-program.sh built, once.

# Arguments:
# $1: path to the folder that holds the built program

# The caller sets INTEROP_CALLS and INTEROP_REPLIES to the paths of two named
# pipes, and the program's library uses them.

# Output:
# The program's output, error output and exit code.
# If INTEROP_CALLS is set, the program's prints go on the calls pipe as
# @stdout_written, in place of the output.

# Example:
# INTEROP_CALLS=/tmp/calls INTEROP_REPLIES=/tmp/replies ./bin/run-program.sh path/to/program/folder/

if [ -z "$1" ]; then
  echo "usage: ./bin/run-program.sh path/to/program/folder/" >&2
  exit 1
fi

# The program inherits this open end of the calls pipe, so a caller that reads
# the pipe until it closes also reads the program's calls.
if [ -n "${INTEROP_CALLS:-}" ]; then
    exec 9> "${INTEROP_CALLS}"
    printf '@launched\ttests.results_per_test\tprograms.stdout\tprograms.stdout_per_line\n' >&9
fi

cd "$1" || exit 1

if [ ! -f program/build/dev/erlang/program/ebin/main.beam ] || [ ! -d .worlds ]; then
  echo "The program has not been built. Build it with bin/build-program.sh first." >&2
  exit 1
fi

# This is what `gleam run` starts, without the build tool in front of it.
# worlds_stdout runs main:main/0 with a group leader that sends each print.
exec erl -pa program/build/dev/erlang/*/ebin -pa .worlds -noinput -eval 'program@@main:run(worlds_stdout)'
