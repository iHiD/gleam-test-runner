#!/usr/bin/env sh

# Synopsis:
# Build the program in a folder once, so bin/run-program.sh can run it any number of times.

# Arguments:
# $1: path to the folder that holds the program, with main.gleam as its entry file

# Output:
# The compiler's errors and warnings on the error output, and its exit code.
# The built program is left in the folder, as a Gleam project named "program",
# and the runner's own modules from program/ in the folder's .worlds folder.
# main.beam is built again with worlds_stdout, which gives each print its line.

# Example:
# ./bin/build-program.sh path/to/program/folder/

if [ -z "$1" ]; then
  echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
  exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\ttests.results_per_test\tprograms.stdout\tprograms.stdout_per_line\n' > "${INTEROP_CALLS}"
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

build
print_output
if [ ${exit_code} -ne 0 ]; then
  exit ${exit_code}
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
    exit ${exit_code}
  fi
fi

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

# If the second build of main.beam fails, the program runs as Gleam built it,
# and its prints are sent with no line.
runner 'worlds_stdout:build()' || exit 1
