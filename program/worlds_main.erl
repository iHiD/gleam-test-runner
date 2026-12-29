%% Builds and runs a program with every feature's module: worlds_trace sends
%% the lines that run, worlds_stdout sends the prints, and worlds_errors sends
%% the errors.
-module(worlds_main).
-export([build/0, main/0]).

%% If the traced compile fails, main.beam is built without worlds_trace, and
%% bin/run-program.sh leaves programs.executed_lines out of @launched.
build() ->
    Options = [{parse_transform, worlds_stdout}, no_type_opt],
    case worlds_beam:rebuild([{parse_transform, worlds_trace} | Options]) of
        ok ->
            ok;
        error ->
            ok = file:write_file(".worlds/untraced", <<>>),
            _ = worlds_beam:rebuild(Options),
            ok
    end.

%% bin/run-program.sh starts the program with program@@main:run(worlds_main),
%% the way gleam run starts it with program@@main:run(main).
main() ->
    worlds_errors:run(fun() ->
        worlds_stdout:run(fun() ->
            worlds_trace:run(fun main:main/0)
        end)
    end).
