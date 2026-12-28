%% Sends the errors of a student's program on the calls pipe in INTEROP_CALLS,
%% as @error_raised and @error_frame_added.
%%
%% If gleam build fails, bin/build-program.sh calls compile_errors/1 with the
%% compiler's output, which sends each error in main.gleam. Otherwise it calls
%% build/0. bin/run-program.sh runs main/0, which runs main:main/0 and sends
%% the error if the program crashes.
-module(worlds_errors).
-export([build/0, compile_errors/1, main/0, run/1]).

%% ---------------------------------------------------------------------
%% Building

%% With type optimisation, the compiler turns a call it can prove will fail
%% into a tail call, so the callers' frames vanish from the stack.
build() ->
    _ = worlds_beam:rebuild([no_type_opt]),
    ok.

%% gleam build has no machine-readable output, so this reads its text, where
%% each error is a block like this:
%%
%%   error: Unknown variable
%%     ┌─ main.gleam:6:14
%%     │
%%   6 │   io.println(undefined_thing)
%%     │              ^^^^^^^^^^^^^^^
%%
%%   The name `undefined_thing` is not in scope here.
compile_errors(Path) ->
    {ok, Output} = file:read_file(Path),
    Blocks = re:split(Output, <<"(?m)^(?=error: |warning: )">>, [unicode]),
    Errors = [Error || <<"error: ", _/binary>> = Block <- Blocks,
                       {ok, Error} <- [compile_error(Block)]],
    [send(Fields) || {_, Fields} <- first_syntax_error(Errors)],
    ok.

%% After a syntax error the compiler stops, but send only the first one in
%% case it reports more.
first_syntax_error(Errors) ->
    case [Error || {"syntax", _} = Error <- Errors] of
        [First | _] -> [First];
        [] -> Errors
    end.

%% An error in a file other than main.gleam, or with no place in a file, is
%% left to the error output.
compile_error(Block0) ->
    Block = string:trim(Block0, trailing),
    [<<"error: ", Title/binary>> | Lines] = binary:split(Block, <<"\n">>, [global]),
    case location(Lines) of
        {<<"main.gleam">>, Line, Column} ->
            Kind = case Title of
                       <<"Syntax error">> -> "syntax";
                       _ -> "compile"
                   end,
            {Carets, Label} = carets(Lines),
            EndColumn = case Carets of
                            0 -> [];
                            _ -> ["end_column", binary_to_integer(Column) + Carets - 1]
                        end,
            {ok, {Kind, ["error_raised", Kind, Line, Title, message(Lines, Label, Title),
                         "file", "main.gleam", "start_column", Column] ++ EndColumn ++ ["raw", Block]}};
        _ ->
            none
    end.

location(Lines) ->
    case [Match || L <- Lines,
                   {match, Match} <- [re:run(L, <<"┌─ (.*):(\\d+):(\\d+)$"/utf8>>, [unicode, {capture, all_but_first, binary}])]] of
        [[Path, Line, Column] | _] -> {filename:basename(Path), Line, Column};
        [] -> none
    end.

%% The first line of carets marks the error's span on its first line, and the
%% text after the carets labels it.
carets(Lines) ->
    case [Match || L <- Lines,
                   {match, Match} <- [re:run(L, <<"^ *│ *(\\^+) ?(.*)$"/utf8>>, [unicode, {capture, all_but_first, binary}])]] of
        [[Carets, Label] | _] -> {byte_size(Carets), Label};
        [] -> {0, <<>>}
    end.

%% The text after the source snippet, or else the label under the carets,
%% or else the title.
message(Lines, Label, Title) ->
    After = lists:reverse(lists:takewhile(fun(L) -> not snippet(L) end, lists:reverse(Lines))),
    case {string:trim(lists:join(<<"\n">>, After)), Label} of
        {<<>>, <<>>} -> Title;
        {<<>>, _} -> Label;
        {Text, _} -> Text
    end.

snippet(L) ->
    binary:match(L, <<"│"/utf8>>) =/= nomatch orelse binary:match(L, <<"┌─"/utf8>>) =/= nomatch.

%% ---------------------------------------------------------------------
%% Running

%% bin/run-program.sh starts the program with program@@main:run(worlds_errors),
%% the way gleam run starts it with program@@main:run(main).
main() ->
    run(fun main:main/0).

%% Runs the program. If it crashes, this sends the error, then raises it again
%% for program@@main, which prints it as Gleam always does and stops with
%% exit code 1.
run(Program) ->
    %% The BEAM keeps 8 frames of a stack by default.
    erlang:system_flag(backtrace_depth, 64),
    try
        Program()
    catch
        Class:Reason:FullStack ->
            Stack = lists:takewhile(fun(Frame) -> not runner(element(1, Frame)) end, FullStack),
            runtime_error(Class, Reason, Stack),
            erlang:raise(Class, Reason, Stack)
    end.

%% The stack has a frame for each call that was still running, innermost
%% first. A call in the last position of a function leaves no frame.
runtime_error(Class, Reason, Stack) ->
    Frames = [{Line, function(Function, Arity)}
              || {main, Function, Arity, Location} <- Stack,
                 Line <- [proplists:get_value(line, Location)], is_integer(Line)],
    Line = case {Reason, Frames} of
               %% Gleam's panic, todo, assert and let assert name their line.
               {#{gleam_error := _, module := <<"main">>, line := L}, _} -> L;
               {_, [{First, _} | _]} -> First;
               _ -> none
           end,
    send(["error_raised", "runtime", Line, type(Class, Reason), message(Reason),
          "file", "main.gleam", "raw", raw(Class, Reason, Stack)]),
    [send(["error_frame_added", FrameLine, "main.gleam", Name]) || {FrameLine, Name} <- Frames],
    ok.

%% The stack below the program's frames is the runner's own modules, then
%% program@@main.
runner(Module) ->
    lists:prefix("worlds_", atom_to_list(Module)) orelse Module =:= 'program@@main'.

%% panic, todo, assert or let_assert, else the Erlang error's tag (badarith,
%% undef), or throw or exit.
type(_, #{gleam_error := Kind}) -> Kind;
type(error, Reason) when is_atom(Reason) -> Reason;
type(error, Reason) when is_tuple(Reason), is_atom(element(1, Reason)) -> element(1, Reason);
type(Class, _) -> Class.

%% The messages Gleam prints for each kind of error.
message(#{gleam_error := _, message := Message}) -> Message;
message(undef) -> <<"A function was called but it did not exist.">>;
message({case_clause, _}) -> <<"No pattern matched in an Erlang case expression.">>;
message({badmatch, _}) -> <<"An Erlang assignment pattern did not match.">>;
message(function_clause) -> <<"No Erlang function clause matched the arguments it was called with.">>;
message(_) -> <<"An error occurred outside of Gleam.">>.

%% The error as Gleam prints it, without the colours.
raw(Class, Reason, Stack) ->
    Name = case Reason of
               #{gleam_error := let_assert} -> "let assert";
               #{gleam_error := Kind} -> atom_to_list(Kind);
               _ -> ["Erlang ", atom_to_list(Class)]
           end,
    Details = case Reason of
                  #{gleam_error := let_assert, value := V} -> ["unmatched value:\n  ", inspect(V), "\n\n"];
                  {case_clause, V} -> ["unmatched value:\n  ", inspect(V), "\n\n"];
                  {badmatch, V} -> ["unmatched value:\n  ", inspect(V), "\n\n"];
                  #{gleam_error := _} -> [];
                  function_clause -> [];
                  undef -> [];
                  _ -> ["erlang:", atom_to_list(Class), "(", inspect(Reason), ")\n\n"]
              end,
    ["runtime error: ", Name, "\n\n", message(Reason), "\n\n", Details, "stacktrace:",
     [["\n  ", raw_frame(Frame)] || Frame <- Stack]].

raw_frame({Module, Function, _, Location}) ->
    Name = [string:replace(atom_to_list(Module), "@", "/", all), ".", atom_to_list(Function)],
    case {proplists:get_value(file, Location), proplists:get_value(line, Location)} of
        {File, Line} when is_list(File), is_integer(Line) ->
            Short = case string:prefix(File, "src/") of
                        nomatch -> File;
                        Rest -> Rest
                    end,
            [Name, " ", Short, ":", integer_to_list(Line)];
        _ ->
            [Name, " unknown source"]
    end.

inspect(Value) ->
    try gleam_stdlib:inspect(Value)
    catch _:_ -> io_lib:format("~p", [Value])
    end.

%% A Gleam function's name, as Gleam prints it. An anonymous function is
%% named after the function it is written in, such as main.walk.
function(Function, _Arity) ->
    case re:run(atom_to_list(Function), "^-(.*)/\\d+-", [{capture, all_but_first, list}, unicode]) of
        {match, [Outer]} -> ["fn in main.", Outer];
        nomatch -> ["main.", atom_to_list(Function)]
    end.

%% ---------------------------------------------------------------------
%% The calls pipe

send(Fields) ->
    case os:getenv("INTEROP_CALLS") of
        Path when Path =:= false; Path =:= "" ->
            ok;
        Path ->
            {ok, Pipe} = file:open(Path, [append, raw, binary]),
            ok = file:write(Pipe, ["@", lists:join("\t", [escape(Field) || Field <- Fields]), "\n"]),
            ok = file:close(Pipe)
    end.

escape(none) -> <<>>;
escape(Field) when is_integer(Field) -> integer_to_binary(Field);
escape(Field) when is_atom(Field) -> atom_to_binary(Field);
escape(Field) ->
    lists:foldl(fun({From, To}, Text) -> binary:replace(Text, From, To, [global]) end,
                unicode:characters_to_binary(Field),
                [{<<"\\">>, <<"\\\\">>}, {<<"\t">>, <<"\\t">>}, {<<"\n">>, <<"\\n">>}, {<<"\r">>, <<"\\r">>}]).
