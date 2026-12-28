%% Sends each print of a student's program on the calls pipe in INTEROP_CALLS,
%% as @stdout_written with the line of main.gleam that printed it.
%%
%% Every print on the BEAM is a message to the printing process's group
%% leader, which replies once the text is written. run/1 puts a group leader in
%% front of the program that sends each print on the pipe before it replies, so
%% prints reach the pipe in order with the program's calls.
%%
%% The group leader can't learn the line from the stack, because a print in
%% the last position of a function leaves no frame for that function. So once
%% Gleam has built the program, bin/build-program.sh calls build/0, which
%% compiles the Erlang forms Gleam made for main.gleam again with this module
%% as a parse transform. io.println and io.print compile to calls to
%% gleam_stdlib:println/1 and print/1, and the transform turns each of those,
%% with its line, into a call to print_at/4. print_at/4 keeps the line in the
%% process dictionary while the print runs.
-module(worlds_stdout).
-export([build/0, parse_transform/2]).
-export([main/0, run/1, print_at/4]).

-define(PRINTERS, [println, print]).

%% ---------------------------------------------------------------------
%% Building

%% If the compile fails, Gleam's own build stays, and its prints are sent with
%% no line.
build() ->
    _ = worlds_beam:rebuild([{parse_transform, ?MODULE}]),
    ok.

%% ---------------------------------------------------------------------
%% The rewrite

%% Only main.gleam is rewritten.
parse_transform(Forms, _Options) ->
    case lists:keyfind(module, 3, Forms) of
        {attribute, _, module, main} -> rewrite(Forms);
        _ -> Forms
    end.

%% io.println("Hi") on line 7 becomes
%% worlds_stdout:print_at(7, gleam_stdlib, println, [<<"Hi">>]).
rewrite({call, Anno, {remote, _, {atom, _, gleam_stdlib}, {atom, _, Function}} = Callee, Args}) ->
    case lists:member(Function, ?PRINTERS) of
        true -> print_at(Anno, Function, rewrite(Args));
        false -> {call, Anno, Callee, rewrite(Args)}
    end;
%% A print passed as a function, as in list.each(names, io.println), becomes
%% an anonymous function that calls print_at/4 with the line where it is passed.
rewrite({'fun', Anno, {function, {atom, _, gleam_stdlib}, {atom, _, Function}, {integer, _, 1}}} = Fun) ->
    case lists:member(Function, ?PRINTERS) of
        true ->
            Var = {var, Anno, 'WorldsStdout__'},
            {'fun', Anno, {clauses, [{clause, Anno, [Var], [], [print_at(Anno, Function, [Var])]}]}};
        false ->
            Fun
    end;
rewrite(Tuple) when is_tuple(Tuple) ->
    list_to_tuple(rewrite(tuple_to_list(Tuple)));
rewrite(List) when is_list(List) ->
    [rewrite(X) || X <- List];
rewrite(Other) ->
    Other.

print_at(Anno, Function, Args) ->
    {call, Anno, {remote, Anno, {atom, Anno, ?MODULE}, {atom, Anno, print_at}},
     [{integer, Anno, erl_anno:line(Anno)}, {atom, Anno, gleam_stdlib}, {atom, Anno, Function}, list(Anno, Args)]}.

list(Anno, []) -> {nil, Anno};
list(Anno, [Head | Tail]) -> {cons, Anno, Head, list(Anno, Tail)}.

%% ---------------------------------------------------------------------
%% The call the rewrite adds

print_at(Line, Module, Function, Args) ->
    Outer = put({?MODULE, line}, Line),
    try
        apply(Module, Function, Args)
    after
        case Outer of
            undefined -> erase({?MODULE, line});
            _ -> put({?MODULE, line}, Outer)
        end
    end.

%% ---------------------------------------------------------------------
%% Running

%% bin/run-program.sh starts the program with program@@main:run(worlds_stdout),
%% the way gleam run starts it with program@@main:run(main).
main() ->
    run(fun main:main/0).

%% Runs the program with the group leader, which the processes it spawns
%% inherit. The interop layer connects first, so program_started comes before
%% the first print.
run(Program) ->
    case os:getenv("INTEROP_CALLS") of
        Path when Path =:= false; Path =:= "" ->
            Program();
        Path ->
            Original = group_leader(),
            Self = self(),
            Leader = spawn_link(fun() -> leader(open(Path, Self), Original) end),
            receive
                {Leader, opened} -> ok
            end,
            group_leader(Leader, self()),
            connect(),
            try
                Program()
            after
                group_leader(Original, self())
            end
    end.

open(Path, Parent) ->
    {ok, Pipe} = file:open(Path, [append, raw, binary]),
    Parent ! {self(), opened},
    Pipe.

connect() ->
    _ = code:ensure_loaded(interop_ffi),
    case erlang:function_exported(interop_ffi, connect, 0) of
        true -> interop_ffi:connect();
        false -> ok
    end.

%% ---------------------------------------------------------------------
%% The group leader

%% A request that isn't a print, such as reading input or setting the
%% encoding, goes to the original group leader, which replies straight to the
%% program.
leader(Pipe, Original) ->
    receive
        {io_request, From, ReplyAs, Request} = Message ->
            case text(Request) of
                {ok, <<>>} ->
                    From ! {io_reply, ReplyAs, ok};
                {ok, Text} ->
                    ok = file:write(Pipe, ["@stdout_written\t", line(From), "\t", escape(Text), "\n"]),
                    From ! {io_reply, ReplyAs, ok};
                {error, _} = Error ->
                    From ! {io_reply, ReplyAs, Error};
                forward ->
                    Original ! Message
            end;
        _ ->
            ok
    end,
    leader(Pipe, Original).

text({put_chars, Encoding, Chars}) ->
    binary(Encoding, Chars);
text({put_chars, Encoding, Module, Function, Args}) ->
    try apply(Module, Function, Args) of
        Chars -> binary(Encoding, Chars)
    catch
        _:_ -> {error, Function}
    end;
text({put_chars, Chars}) ->
    binary(latin1, Chars);
text({put_chars, Module, Function, Args}) ->
    text({put_chars, latin1, Module, Function, Args});
text({requests, Requests}) ->
    Texts = [text(Request) || Request <- Requests],
    case lists:all(fun({ok, _}) -> true; (_) -> false end, Texts) of
        true -> {ok, << <<Text/binary>> || {ok, Text} <- Texts >>};
        false -> forward
    end;
text(_) ->
    forward.

binary(Encoding, Chars) ->
    case unicode:characters_to_binary(Chars, Encoding) of
        Binary when is_binary(Binary) -> {ok, Binary};
        _ -> {error, put_chars}
    end.

%% The printing process waits for the reply, so its dictionary still holds
%% the line set by print_at/4. A print the rewrite didn't see, such as one
%% from a library, has no line.
line(Pid) ->
    case erlang:process_info(Pid, dictionary) of
        {dictionary, Dictionary} ->
            case lists:keyfind({?MODULE, line}, 1, Dictionary) of
                {_, Line} -> integer_to_binary(Line);
                false -> <<>>
            end;
        _ ->
            <<>>
    end.

escape(Text) ->
    lists:foldl(fun({From, To}, Acc) -> binary:replace(Acc, From, To, [global]) end, Text,
                [{<<"\\">>, <<"\\\\">>}, {<<"\t">>, <<"\\t">>}, {<<"\n">>, <<"\\n">>}, {<<"\r">>, <<"\\r">>}]).
