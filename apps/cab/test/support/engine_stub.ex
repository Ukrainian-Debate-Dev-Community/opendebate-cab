defmodule Cab.EngineStub do
  @moduledoc """
  Tests write their engine stubs against the engine's plain reads (an
  event, its rounds, its participants, a round's rooms; a user's history
  and schedule). cab itself reads an event's state in ONE call
  (`GET /api/events/:id/state`) and a person's places in one
  (`GET /api/users/events`). `stub/1` installs a stub that also answers
  those two, composed from the plain reads exactly as the engine composes
  them (the engine's own eventState test checks the state equals the four
  reads), so a test keeps describing the engine resource by resource.
  """

  @doc "Installs `fun` as the engine stub, answering the composite reads too."
  def stub(fun) when is_function(fun, 1), do: Req.Test.stub(Core.Engine, compose(fun))

  @doc "`fun`, answering GET /api/events/:id/state and GET /api/users/events as well."
  def compose(fun) when is_function(fun, 1) do
    fn conn ->
      case {conn.method, conn.path_info} do
        {"GET", ["api", "events", id, "state"]} -> state(conn, fun, id)
        {"GET", ["api", "users", "events"]} -> user_events(conn, fun)
        _other -> fun.(conn)
      end
    end
  end

  defp state(conn, fun, id) do
    conn = Plug.Conn.fetch_query_params(conn)
    sequence = String.to_integer(conn.query_params["round"] || "1")

    with {:ok, event} <- read(conn, fun, "/api/events/#{id}"),
         {:ok, rounds} <- read(conn, fun, "/api/events/#{id}/rounds"),
         {:round, %{"id" => round_id} = round} <-
           {:round, Enum.find(rounds, &(&1["sequence"] == sequence))},
         {:ok, participants} <- read(conn, fun, "/api/events/#{id}/participants"),
         {:ok, rooms} <- read(conn, fun, "/api/rounds/#{round_id}/rooms") do
      Req.Test.json(conn, %{
        "status" => "success",
        "data" => %{
          "event" => event,
          "round" => round,
          "participants" => participants,
          "rooms" => rooms
        }
      })
    else
      {:round, nil} ->
        conn
        |> Plug.Conn.put_status(404)
        |> Req.Test.json(%{"status" => "error", "message" => "Round not found."})

      {:error, sub} ->
        pass_on(conn, sub)
    end
  end

  # the old split reads: history for the past, schedule for what is coming
  defp user_events(conn, fun) do
    conn = Plug.Conn.fetch_query_params(conn)

    path =
      if conn.query_params["when"] == "past",
        do: "/api/users/history",
        else: "/api/users/schedule"

    case read(conn, fun, path) do
      {:ok, data} ->
        places =
          for {key, role} <- [{"as_adjudicator", "adjudicator"}, {"as_player", "speaker"}],
              event <- (data || %{})[key] || [],
              do: %{"role" => role, "event" => event}

        Req.Test.json(conn, %{"status" => "success", "data" => places})

      {:error, sub} ->
        pass_on(conn, sub)
    end
  end

  # one plain read through the test's own stub, as the same actor
  defp read(conn, fun, path) do
    sub =
      Plug.Test.conn(:get, path)
      |> Map.put(:req_headers, conn.req_headers)
      |> Plug.Conn.fetch_query_params()
      |> then(&%{&1 | body_params: %{}, params: &1.query_params})
      |> fun.()

    # a Plug.Test conn reports its response to the calling process (here a
    # LiveView, which would crash on it): take those two messages back
    flush_sent(sub)

    with true <- sub.status in 200..299,
         {:ok, %{"status" => "success"} = body} <- Jason.decode(sub.resp_body) do
      {:ok, body["data"]}
    else
      _failed -> {:error, sub}
    end
  end

  defp flush_sent(%Plug.Conn{adapter: {Plug.Adapters.Test.Conn, %{ref: ref}}}) do
    receive do
      {^ref, {_status, _headers, _body}} -> :ok
    after
      0 -> :ok
    end

    receive do
      {:plug_conn, :sent} -> :ok
    after
      0 -> :ok
    end
  end

  defp flush_sent(_conn), do: :ok

  defp pass_on(conn, sub) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(sub.status || 500, sub.resp_body || "")
  end
end
