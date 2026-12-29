#!/usr/bin/env sh

# Synopsis:
# Build the program in a folder once, so bin/run-program.sh can run it any number of times.

# Arguments:
# $1: path to the folder that holds the program, with main.gleam as its entry file

# Output:
# The compiler's errors and warnings on the error output, and its exit code.
# The built program is left in the folder, as a Gleam project named "program",
# and the runner's own modules from program/ in the folder's .worlds folder.
# If INTEROP_CALLS is set, each error in main.gleam is also sent on the calls
# pipe as @error_raised.
# main.beam is built again with worlds_trace, which sends each line that runs,
# and worlds_stdout, which gives each print its line.

# Example:
# ./bin/build-program.sh path/to/program/folder/

if [ -z "$1" ]; then
  echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
  exit 1
fi

# The build keeps this end of the calls pipe open, so a caller that reads the
# pipe until it closes also reads the errors sent after this line.
if [ -n "${INTEROP_CALLS:-}" ]; then
    exec 9> "${INTEROP_CALLS}"
    printf '@launched\ttests.results_per_test\tprograms.stdout\tprograms.structured_errors\tprograms.executed_lines\tprograms.stdout_per_line\n' >&9
fi

root_dir=$(dirname "$(dirname "$(realpath "$0")")")
program_dir=$(realpath "${1%/}") || exit 1
project_dir="${program_dir}/program"

# The folder holds Gleam modules and Erlang files with no project around them,
# so the project is made here, with a copy of them as its code.
rm -rf "${project_dir}" "${program_dir}/.worlds"
mkdir -p "${project_dir}/src" || exit 1
for file in "${program_dir}"/*.gleam "${program_dir}"/*.erl; do
  if [ -f "${file}" ]; then
    cp "${file}" "${project_dir}/src/"
  fi
done

# The container has no network access, so the packages come from the
# precompiled Gleam project, as they do in bin/run.sh.
cp "${root_dir}/packages/manifest.toml" "${project_dir}/manifest.toml"
sed 's/name = ".*"/name = "program"/' "${root_dir}/packages/gleam.toml" > "${project_dir}/gleam.toml"
cp -r "${root_dir}/packages/build" "${project_dir}/build"
rm "${project_dir}"/build/packages/*/src/*.erl

cd "${project_dir}" || exit 1

build() {
  output=$(gleam build --no-print-progress 2>&1)
  exit_code=$?
}

# Prints the compiler's output with the names of the files as they are in the program's folder.
print_output() {
  if [ -n "${output}" ]; then
    printf '%s\n' "${output}" | sed "s|${project_dir}/src/||" >&2
  fi
}

# The runner's modules are compiled into the folder's .worlds folder, in the
# same Erlang that then uses them, which saves starting Erlang twice.
# $1: the Erlang expression to evaluate once they are loaded
runner() {
  mkdir -p "${program_dir}/.worlds" || exit 1
  (cd "${program_dir}" && WORLDS_RUNNER_DIR="${root_dir}" erl -noinput -eval '
    Modules = filelib:wildcard(filename:join(os:getenv("WORLDS_RUNNER_DIR"), "program/*.erl")),
    [{ok, _} = compile:file(Module, [{outdir, ".worlds"}, report]) || Module <- Modules],
    true = code:add_patha(".worlds"),
    '"$1"',
    halt().') >&2
}

# Sends the errors in the compiler's output on the calls pipe, and stops.
# The runner's modules are left in .worlds, with no main.beam beside them,
# so bin/run-program.sh still refuses to run the program.
fail() {
  if [ -n "${INTEROP_CALLS:-}" ]; then
    mkdir -p "${program_dir}/.worlds" || exit 1
    print_output 2> "${program_dir}/.worlds/build-output"
    runner 'worlds_errors:compile_errors(".worlds/build-output")'
  fi
  exit ${exit_code}
}

build
print_output
if [ ${exit_code} -ne 0 ]; then
  fail
fi

# Gleam gives a function no way to learn the line it was called from.
# A library that needs the line can put preprocess.escript in the folder.
# It gets the path of the copy of the code and changes the copy, and the
# program is built again. The first build was of the code as it was written,
# so its errors and warnings are the ones that were printed.
if [ -f "${program_dir}/preprocess.escript" ]; then
  escript "${program_dir}/preprocess.escript" "${project_dir}/src" >&2 || exit 1
  build
  if [ ${exit_code} -ne 0 ]; then
    print_output
    fail
  fi
fi

# main.beam is built again with both parse transforms, and without type
# optimisation. If that fails, it is built without worlds_trace, and
# .worlds/untraced tells bin/run-program.sh the program runs untraced.
runner 'worlds_main:build()' || exit 1
