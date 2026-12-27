-module(interop_ffi).
-export([exec/3]).

exec(Name, Line, Args) ->
    Call = lists:join("\t", [Name, integer_to_binary(Line) | Args]),
    Ref = make_ref(),
    server() ! {self(), Ref, [Call, "\n"]},
    receive
        {Ref, Value} -> Value
    end.

%% One process holds both pipes, because only the process that opens a raw file can use it.
%% Gleam runs no code before main, so the first call starts that process.
server() ->
    case whereis(?MODULE) of
        undefined ->
            Pid = spawn(fun open/0),
            try register(?MODULE, Pid) of
                true ->
                    Pid ! start,
                    Pid
            catch
                error:badarg ->
                    exit(Pid, kill),
                    server()
            end;
        Pid ->
            Pid
    end.

open() ->
    receive
        start -> ok
    end,
    {ok, Calls} = file:open(os:getenv("INTEROP_CALLS"), [write, raw]),
    {ok, Replies} = file:open(os:getenv("INTEROP_REPLIES"), [read, raw, binary]),
    request(Calls, Replies, "program_started\t0\n"),
    serve(Calls, Replies).

serve(Calls, Replies) ->
    receive
        {From, Ref, Call} ->
            From ! {Ref, request(Calls, Replies, Call)}
    end,
    serve(Calls, Replies).

request(Calls, Replies, Call) ->
    ok = file:write(Calls, Call),
    case binary:split(read_line(Replies, <<>>), <<"\t">>) of
        [<<"ok">>, Value] -> Value;
        [<<"ok">>] -> <<>>;
        [<<"done">> | _] -> halt(0);
        _ -> halt(1)
    end.

%% Erlang's line readers wait for a full buffer or the end of the file, so they would never return a reply.
read_line(Replies, Line) ->
    case file:read(Replies, 1) of
        {ok, <<"\n">>} -> Line;
        {ok, Byte} -> read_line(Replies, <<Line/binary, Byte/binary>>);
        _ -> Line
    end.
