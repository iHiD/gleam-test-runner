#!/usr/bin/env escript
%% Gleam gives a function no way to learn the line it was called from.
%% So the test runner's build runs this script over its copy of the code before it compiles it.
%% Each of a world's functions has a twin that takes the line, such as move_at(line: Int),
%% and the script rewrites maze.move() on line 7 into maze.move_at(7)().

main([Dir]) ->
    Files = [{File, read(File)} || File <- filelib:wildcard(filename:join(Dir, "*.gleam"))],
    Library = maps:from_list([{list_to_binary(filename:basename(File, ".gleam")), Names}
                              || {File, Source} <- Files,
                                 Names <- [twins(Source)],
                                 Names =/= []]),
    lists:foreach(
        fun({File, Source}) ->
            case rewrite(Source, Library) of
                Source -> ok;
                Rewritten -> ok = file:write_file(File, Rewritten)
            end
        end,
        Files).

read(File) ->
    {ok, Source} = file:read_file(File),
    Source.

%% The names of the functions in a module that have a twin.
twins(Source) ->
    case re:run(Source, "pub fn ([a-z_][a-z0-9_]*)_at\\(line: Int\\)", [global, {capture, [1], binary}]) of
        {match, Matches} -> lists:append(Matches);
        nomatch -> []
    end.

rewrite(Source, Library) ->
    Tokens = lists:enumerate(tokens(Source, 1, [])),
    Code = [Token || {_, {Type, _, _}} = Token <- Tokens, Type =/= space],
    Imports = imports(Code, Library, #{modules => #{}, names => #{}}),
    Changes = changes(Code, none, Imports, #{}),
    iolist_to_binary([maps:get(Index, Changes, Text) || {Index, {_, Text, _}} <- Tokens]).

%% Splits the code into tokens that join back into the same text.
%% Comments and strings count as space, so nothing inside them is rewritten.
tokens(<<>>, _Line, Tokens) ->
    lists:reverse(Tokens);
tokens(<<"//", _/binary>> = Source, Line, Tokens) ->
    [Comment | _] = binary:split(Source, <<"\n">>),
    take(space, byte_size(Comment), Source, Line, Tokens);
tokens(<<$", Rest/binary>> = Source, Line, Tokens) ->
    take(space, 1 + string_length(Rest, 0), Source, Line, Tokens);
tokens(<<Char, _/binary>> = Source, Line, Tokens) when Char =:= $\s; Char =:= $\t; Char =:= $\r; Char =:= $\n ->
    take(space, 1, Source, Line, Tokens);
tokens(<<Char, _/binary>> = Source, Line, Tokens) when Char >= $a, Char =< $z; Char =:= $_ ->
    take(name, word_length(Source, 0), Source, Line, Tokens);
tokens(<<Char, _/binary>> = Source, Line, Tokens) when Char >= $A, Char =< $Z; Char >= $0, Char =< $9 ->
    take(other, word_length(Source, 0), Source, Line, Tokens);
tokens(Source, Line, Tokens) ->
    take(other, 1, Source, Line, Tokens).

take(Type, Length, Source, Line, Tokens) ->
    <<Text:Length/binary, Rest/binary>> = Source,
    tokens(Rest, Line + length(binary:matches(Text, <<"\n">>)), [{Type, Text, Line} | Tokens]).

string_length(<<$\\, _, Rest/binary>>, Length) -> string_length(Rest, Length + 2);
string_length(<<$", _/binary>>, Length) -> Length + 1;
string_length(<<_, Rest/binary>>, Length) -> string_length(Rest, Length + 1);
string_length(<<>>, Length) -> Length.

word_length(<<Char, Rest/binary>>, Length)
  when Char >= $a, Char =< $z; Char >= $A, Char =< $Z; Char >= $0, Char =< $9; Char =:= $_ ->
    word_length(Rest, Length + 1);
word_length(_, Length) ->
    Length.

%% Finds the names a file gives to the library's modules and functions, as in
%% import maze, import maze as m, and import maze.{move, turn_left as left}.
imports([{_, {name, <<"import">>, _}} | Code], Library, Imports) ->
    {Import, Rest} = import(Code),
    imports(Rest, Library, add_import(Import, Library, Imports));
imports([_ | Code], Library, Imports) ->
    imports(Code, Library, Imports);
imports([], _Library, Imports) ->
    Imports.

add_import({Module, Items, Alias}, Library, #{modules := Modules, names := Names} = Imports) ->
    case Library of
        #{Module := Functions} ->
            Imported = [{Local, {Alias, Function}} || {Function, Local} <- Items, lists:member(Function, Functions)],
            Imports#{modules := Modules#{Alias => Functions}, names := maps:merge(Names, maps:from_list(Imported))};
        _ ->
            Imports
    end.

%% Reads one import, and returns the code after it.
import([{_, {name, Module, _}} | Code]) ->
    import_path(Module, Code).

import_path(Path, [{_, {other, <<"/">>, _}}, {_, {name, Module, _}} | Code]) ->
    import_path(<<Path/binary, "/", Module/binary>>, Code);
import_path(Module, [{_, {other, <<".">>, _}}, {_, {other, <<"{">>, _}} | Code]) ->
    {Items, Rest} = lists:splitwith(fun({_, {_, Text, _}}) -> Text =/= <<"}">> end, Code),
    import_alias(Module, import_items([Text || {_, {_, Text, _}} <- Items]), drop(1, Rest));
import_path(Module, Code) ->
    import_alias(Module, [], Code).

import_alias(Module, Items, [{_, {name, <<"as">>, _}}, {_, {name, Alias, _}} | Code]) ->
    {{Module, Items, Alias}, Code};
import_alias(Module, Items, Code) ->
    {{Module, Items, Module}, Code}.

import_items([Function, <<"as">>, Local | Items]) -> [{Function, Local} | import_items(Items)];
import_items([<<",">> | Items]) -> import_items(Items);
import_items([<<"type">>, _ | Items]) -> import_items(Items);
import_items([Function | Items]) -> [{Function, Function} | import_items(Items)];
import_items([]) -> [].

drop(Count, List) when length(List) >= Count -> lists:nthtail(Count, List);
drop(_, _) -> [].

%% Returns the new text of each token that changes.
%% Previous is the text of the token before, which says whether a name is being used or defined.
changes([{_, {name, <<"import">>, _}} | Code], _Previous, Imports, Changes) ->
    {_, Rest} = import(Code),
    changes(Rest, none, Imports, Changes);
changes([{_, {name, Module, _}}, {_, {other, <<".">>, _}}, {Index, {name, Function, Line}} | Code],
        Previous, #{modules := Modules} = Imports, Changes)
  when Previous =/= <<".">>, is_map_key(Module, Modules) ->
    case lists:member(Function, map_get(Module, Modules)) of
        true ->
            changes(Code, Function, Imports, Changes#{Index => twin(Function, Line)});
        false ->
            changes(Code, Function, Imports, Changes)
    end;
changes([{Index, {name, Local, Line}} | Code], Previous, #{names := Names} = Imports, Changes)
  when is_map_key(Local, Names), Previous =/= <<".">>, Previous =/= <<"fn">>, Previous =/= <<"let">>, Previous =/= <<"use">> ->
    {Module, Function} = map_get(Local, Names),
    case Code of
        %% A label, as in step(move: 1) and fn step(move count: Int).
        [{_, {other, <<":">>, _}} | _] ->
            changes(Code, Local, Imports, Changes);
        [{_, {name, _, Line}} | _] ->
            changes(Code, Local, Imports, Changes);
        _ ->
            changes(Code, Local, Imports, Changes#{Index => [Module, ".", twin(Function, Line)]})
    end;
changes([{_, {_, Text, _}} | Code], _Previous, Imports, Changes) ->
    changes(Code, Text, Imports, Changes);
changes([], _Previous, _Imports, Changes) ->
    Changes.

twin(Function, Line) ->
    [Function, "_at(", integer_to_binary(Line), ")"].
