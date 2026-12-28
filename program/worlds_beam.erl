%% Compiles main.gleam's Erlang code again, with the runner's own options.
%%
%% Gleam compiles each module to Erlang abstract forms, which it keeps in
%% _gleam_artefacts/<module>.abstr, and every node of them holds the line of
%% main.gleam it came from. bin/build-program.sh has already built the program
%% with gleam build, so the compiler's errors and warnings describe the
%% student's code. rebuild/1 then compiles main.abstr again, for example with a
%% parse transform, and writes the result over main.beam.
-module(worlds_beam).
-export([rebuild/1]).

-define(FORMS, "program/build/dev/erlang/program/_gleam_artefacts/main.abstr").
-define(MAIN_BEAM, "program/build/dev/erlang/program/ebin/main.beam").

%% Runs in the program's folder. Returns ok, or error if the compile failed,
%% in which case Gleam's own main.beam stays.
rebuild(Options) ->
    {ok, Binary} = file:read_file(?FORMS),
    Forms = [without_inline(Form) || Form <- binary_to_term(Binary)],
    case compile:forms(Forms, [debug_info, return_errors, binary | Options]) of
        {ok, main, Beam} -> file:write_file(?MAIN_BEAM, Beam);
        _ -> error
    end.

%% Gleam asks the compiler to inline small functions into their callers. A
%% function inlined that way leaves no frame on the stack, so a crash in
%% half/1, called from check/1, called from main/0, showed only main/0.
without_inline({attribute, Anno, compile, Options}) when is_list(Options) ->
    {attribute, Anno, compile, Options -- [inline]};
without_inline(Form) ->
    Form.
