%% Sends each line of main.gleam that runs as @line_started, and each variable
%% it binds as @variable_changed, on the calls pipe in INTEROP_CALLS.
%%
%% bin/build-program.sh calls build/0 once Gleam has built the program. It
%% compiles the Erlang forms Gleam made for main.gleam again, with this module
%% as a parse transform. Gleam gives every node of those forms the line of
%% main.gleam it came from, so the transform can add a call to line/1 before
%% each expression of every body, and a call to var/3 for each variable that
%% an expression binds, and no line moves. bin/run-program.sh runs main/0,
%% which opens the pipe and runs main:main/0.
-module(worlds_trace).
-export([build/0, parse_transform/2]).
-export([main/0, run/1, line/1, var/3]).

-define(LINE_LIMIT, 10000).

%% ---------------------------------------------------------------------
%% Building

%% If the traced compile fails, Gleam's own build stays, and
%% bin/run-program.sh leaves programs.executed_lines out of @launched.
build() ->
    case worlds_beam:rebuild([{parse_transform, ?MODULE}]) of
        ok -> ok;
        error -> ok = file:write_file(".worlds/untraced", <<>>)
    end.

%% ---------------------------------------------------------------------
%% The rewrite

%% Only main.gleam is traced.
parse_transform(Forms, _Options) ->
    case lists:keyfind(module, 3, Forms) of
        {attribute, _, module, main} ->
            put(worlds_trace_temporaries, 0),
            [form(F) || F <- Forms];
        _ ->
            Forms
    end.

%% Gleam adds functions of its own to a module that uses echo, such as echo/4
%% and inspect@binary/1. A Gleam function can't be named echo, or have an @ in
%% its name, so these are left alone.
form({function, Anno, Name, Arity, Clauses} = Function) ->
    case Name =:= echo orelse lists:member($@, atom_to_list(Name)) of
        true -> Function;
        false -> {function, Anno, Name, Arity, [clause(C, [], none) || C <- Clauses]}
    end;
form(Other) ->
    Other.

%% Previous is the line already sent when the clause's body starts: the line
%% of the case that holds it, or none for a function or an anonymous function,
%% which runs when it is called.
%%
%% A function's parameters are sent before its first line, each on the line
%% where it is named. That is the line of the `use` for a `use` callback.
%% The variables bound by a case clause's pattern, or by a `let assert`, are
%% sent on the clause's line, once that line has started.
clause({clause, Anno, Patterns, Guards, Body}, Bound0, Previous) ->
    New = [{Name, Line} || {Name, Line} <- pattern_vars(Patterns), not lists:member(Name, Bound0)],
    Bound = lists:usort(Bound0 ++ [Name || {Name, _} <- New]),
    Vars = [var_call(Line, Name) || {Name, Line} <- New],
    Line = erl_anno:line(Anno),
    Traced = case Previous of
                 none -> Vars ++ body(Body, Bound, none);
                 _ when Vars =:= [] -> body(Body, Bound, Previous);
                 Line -> Vars ++ body(Body, Bound, Line);
                 _ -> [line_call(Line) | Vars] ++ body(Body, Bound, Line)
             end,
    {clause, Anno, Patterns, Guards, Traced}.

%% Each expression of a body gets a line call before it, unless it is on the
%% same line as the one before. A `let` that binds new variables gets a var
%% call for each one after it. Nothing is added after a body's last
%% expression, so a call in last position stays a tail call. If the last
%% expression is a `let`, its value is kept in a temporary variable while its
%% variables are sent.
body([], _Bound, _Previous) ->
    [];
body([Expression0 | Rest], Bound, Previous) ->
    Anno = element(2, Expression0),
    Line = erl_anno:line(Anno),
    Expression = expr(Expression0, Bound, Line),
    Before = case Line of
                 Previous -> [];
                 _ when Line < 1 -> [];
                 _ -> [line_call(Line)]
             end,
    New = case Expression of
              {match, _, Pattern, _} -> [Name || {Name, _} <- pattern_vars([Pattern]), not lists:member(Name, Bound)];
              _ -> []
          end,
    Vars = [var_call(Line, Name) || Name <- New],
    case Rest of
        [] when New =:= [] ->
            Before ++ [Expression];
        [] ->
            Temporary = {var, Anno, temporary()},
            Before ++ [{match, Anno, Temporary, Expression}] ++ Vars ++ [Temporary];
        _ ->
            Before ++ [Expression] ++ Vars ++ body(Rest, lists:usort(Bound ++ bound_by(Expression0)), Line)
    end.

%% Walks into an expression to trace the bodies inside it. Line is the line
%% of the body's expression that holds it, which has just been sent, so a body
%% that starts on the same line doesn't send it again.
expr({'case', Anno, Expression, Clauses}, Bound, Line) ->
    {'case', Anno, expr(Expression, Bound, Line), [clause(C, Bound, Line) || C <- Clauses]};
expr({'if', Anno, Clauses}, Bound, Line) ->
    {'if', Anno, [clause(C, Bound, Line) || C <- Clauses]};
expr({'receive', Anno, Clauses}, Bound, Line) ->
    {'receive', Anno, [clause(C, Bound, Line) || C <- Clauses]};
expr({'receive', Anno, Clauses, Timeout, After}, Bound, Line) ->
    {'receive', Anno, [clause(C, Bound, Line) || C <- Clauses], expr(Timeout, Bound, Line), body(After, Bound, Line)};
expr({block, Anno, Body}, Bound, Line) ->
    {block, Anno, body(Body, Bound, Line)};
expr({'try', Anno, Body, Clauses, Catches, After}, Bound, Line) ->
    {'try', Anno, body(Body, Bound, Line),
     [clause(C, Bound, Line) || C <- Clauses],
     [clause(C, Bound, Line) || C <- Catches],
     body(After, Bound, Line)};
%% An anonymous function's parameters are new variables, even if a variable
%% outside has the same name.
expr({'fun', Anno, {clauses, Clauses}}, Bound, _Line) ->
    {'fun', Anno, {clauses, [clause(C, Bound -- clause_vars(C), none) || C <- Clauses]}};
expr({named_fun, Anno, Name, Clauses}, Bound, _Line) ->
    {named_fun, Anno, Name, [clause(C, Bound -- clause_vars(C), none) || C <- Clauses]};
expr(Tuple, Bound, Line) when is_tuple(Tuple) ->
    list_to_tuple([expr(X, Bound, Line) || X <- tuple_to_list(Tuple)]);
expr(List, Bound, Line) when is_list(List) ->
    [expr(X, Bound, Line) || X <- List];
expr(Other, _Bound, _Line) ->
    Other.

line_call(Line) ->
    call(Line, line, [{integer, anno(Line), Line}]).

var_call(Line, Name) ->
    call(Line, var, [{integer, anno(Line), Line}, {atom, anno(Line), gleam_name(Name)}, {var, anno(Line), Name}]).

call(Line, Function, Args) ->
    Anno = anno(Line),
    {call, Anno, {remote, Anno, {atom, Anno, ?MODULE}, {atom, Anno, Function}}, Args}.

%% Generated, so the compiler doesn't warn about the code the rewrite adds.
anno(Line) -> erl_anno:set_generated(true, erl_anno:new(Line)).

%% Gleam names the variable `steps` as 'Steps' in Erlang, and a second
%% `let steps` as 'Steps@1'.
gleam_name(Name) ->
    [[First | Rest] | _] = string:split(atom_to_list(Name), "@"),
    list_to_atom(string:to_lower([First]) ++ Rest).

temporary() ->
    N = get(worlds_trace_temporaries),
    put(worlds_trace_temporaries, N + 1),
    list_to_atom("WorldsTrace__" ++ integer_to_list(N)).

clause_vars({clause, _, Patterns, _, _}) -> [Name || {Name, _} <- pattern_vars(Patterns)].

%% Each variable a pattern binds, with the line where it first appears.
%% Gleam's own variables, such as _pipe and _use0, start with an underscore,
%% as do the student's unused ones.
pattern_vars(Patterns) ->
    Found = [{Name, erl_anno:line(Anno)} || {var, Anno, Name} <- vars(Patterns), hd(atom_to_list(Name)) =/= $_],
    first_of_each(Found, []).

first_of_each([], _Seen) -> [];
first_of_each([{Name, _} = Var | Rest], Seen) ->
    case lists:member(Name, Seen) of
        true -> first_of_each(Rest, Seen);
        false -> [Var | first_of_each(Rest, [Name | Seen])]
    end.

vars({var, _, _} = Var) -> [Var];
vars(T) when is_tuple(T) -> vars(tuple_to_list(T));
vars(L) when is_list(L) -> lists:append([vars(X) || X <- L]);
vars(_) -> [].

%% The variables an expression leaves bound. Those inside anonymous functions
%% stay inside them.
bound_by({'fun', _, _}) -> [];
bound_by({named_fun, _, _, _}) -> [];
bound_by({lc, _, _, _}) -> [];
bound_by({bc, _, _, _}) -> [];
bound_by({mc, _, _, _}) -> [];
bound_by({var, _, '_'}) -> [];
bound_by({var, _, V}) -> [V];
bound_by(T) when is_tuple(T) -> bound_by(tuple_to_list(T));
bound_by(L) when is_list(L) -> lists:append([bound_by(X) || X <- L]);
bound_by(_) -> [].

%% ---------------------------------------------------------------------
%% Running

%% bin/run-program.sh starts the program with program@@main:run(worlds_trace),
%% the way gleam run starts it with program@@main:run(main).
main() ->
    run(fun main:main/0).

run(Program) ->
    start(),
    Program().

%% Opens the calls pipe once, as an ordinary file, which any process can
%% write to. Each write waits until the text is written, so the events stay in
%% order with the interop layer's calls. The interop layer connects first, so
%% program_started comes before the first line.
start() ->
    case os:getenv("INTEROP_CALLS") of
        Path when Path =:= false; Path =:= "" ->
            ok;
        Path ->
            {ok, Pipe} = file:open(Path, [append, binary]),
            persistent_term:put({?MODULE, pipe}, Pipe),
            persistent_term:put({?MODULE, lines}, counters:new(1, [atomics])),
            connect()
    end.

connect() ->
    _ = code:ensure_loaded(interop_ffi),
    case erlang:function_exported(interop_ffi, connect, 0) of
        true -> interop_ffi:connect();
        false -> ok
    end.

line(Line) ->
    case persistent_term:get({?MODULE, lines}, undefined) of
        undefined ->
            ok;
        Lines ->
            counters:add(Lines, 1, 1),
            case counters:get(Lines, 1) of
                N when N =< ?LINE_LIMIT -> send(["line_started", Line]);
                N when N =:= ?LINE_LIMIT + 1 -> send(["lines_stopped", Line]);
                _ -> ok
            end
    end.

%% A value is written as Gleam's string.inspect writes it, such as
%% Point(x: 1, y: 2) or "maze".
var(Line, Name, Value) ->
    case persistent_term:get({?MODULE, lines}, undefined) of
        undefined ->
            ok;
        Lines ->
            case counters:get(Lines, 1) =< ?LINE_LIMIT of
                true -> send(["variable_changed", Line, Name, gleam_stdlib:inspect(Value)]);
                false -> ok
            end
    end.

send(Fields) ->
    Pipe = persistent_term:get({?MODULE, pipe}),
    ok = file:write(Pipe, ["@", lists:join("\t", [escape(Field) || Field <- Fields]), "\n"]).

escape(Field) when is_integer(Field) -> integer_to_binary(Field);
escape(Field) when is_atom(Field) -> atom_to_binary(Field);
escape(Field) ->
    lists:foldl(fun({From, To}, Text) -> binary:replace(Text, From, To, [global]) end,
                unicode:characters_to_binary(Field),
                [{<<"\\">>, <<"\\\\">>}, {<<"\t">>, <<"\\t">>}, {<<"\n">>, <<"\\n">>}, {<<"\r">>, <<"\\r">>}]).
