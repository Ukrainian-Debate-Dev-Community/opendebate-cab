defmodule CabWeb.ApiEventsTest do
  @moduledoc """
  The /events API: the list across clubs (visibility and filters), the
  event's kind, and the old /sessions paths answering as deprecated
  twins.
  """
  use CabWeb.ConnCase, async: true

  import Cab.Fixtures

  setup do
    head = user_fixture(%{node_user_id: 9})
    public = club_fixture(head, %{name: "Open Club"})
    private = club_fixture(head, %{name: "Closed Club", is_private: true})

    open = event_fixture(public, name: "Open night", scheduled_at: ~U[2026-12-10 18:00:00Z])

    running =
      event_fixture(public,
        name: "Live night",
        started_at: ~U[2026-12-01 18:00:00Z],
        engine_event_id: 12
      )

    finished =
      event_fixture(public,
        name: "Old night",
        started_at: ~U[2026-11-01 18:00:00Z],
        finished_at: ~U[2026-11-01 21:00:00Z],
        winner_name: "Ann & Bo",
        engine_event_id: 13
      )

    full =
      event_fixture(public,
        name: "Full night",
        max_participants: 2,
        signups_count: 2,
        engine_event_id: 14
      )

    cup =
      event_fixture(public,
        name: "Winter Cup",
        rated: "yes",
        guests: false,
        format: "aus",
        engine_event_id: 15
      )

    hidden = event_fixture(private, name: "Members night", engine_event_id: 16)

    %{
      head: head,
      public: public,
      private: private,
      events: %{
        open: open,
        running: running,
        finished: finished,
        full: full,
        cup: cup,
        hidden: hidden
      }
    }
  end

  defp names(conn, query \\ %{}) do
    conn
    |> get(~p"/api/cab/v1/events?#{query}")
    |> json_response(200)
    |> Map.fetch!("events")
    |> Enum.map(& &1["name"])
    |> Enum.sort()
  end

  test "the public sees every public club's events, never a members-only club's", %{conn: conn} do
    assert names(conn) == ["Full night", "Live night", "Old night", "Open night", "Winter Cup"]

    member = user_fixture()
    assert "Members night" not in names(log_in(conn, member))
  end

  test "a members-only club's events are listed for its members", %{conn: conn, private: private} do
    member = user_fixture()
    membership_fixture(member, private)
    assert "Members night" in names(log_in(conn, member))
  end

  test "each event says its settings, club and status", %{conn: conn, public: public} do
    events = conn |> get(~p"/api/cab/v1/events") |> json_response(200) |> Map.fetch!("events")
    by_name = Map.new(events, &{&1["name"], &1})

    assert %{
             "rated" => "no",
             "guests" => true,
             "status" => "open",
             "club" => %{"uuid" => uuid}
           } =
             by_name["Open night"]

    assert uuid == public.uuid
    assert by_name["Live night"]["status"] == "running"
    assert by_name["Full night"]["status"] == "full"
    assert %{"status" => "finished", "winner" => "Ann & Bo"} = by_name["Old night"]
    assert %{"rated" => "yes", "guests" => false} = by_name["Winter Cup"]
  end

  test "filters narrow the list; a value they do not know is refused", %{
    conn: conn,
    public: public,
    private: private
  } do
    assert names(conn, %{rated: "yes"}) == ["Winter Cup"]
    assert names(conn, %{rated: "no", status: "open"}) == ["Open night"]
    assert names(conn, %{guests: "no"}) == ["Winter Cup"]
    assert names(conn, %{format: "aus"}) == ["Winter Cup"]
    assert names(conn, %{q: "winter"}) == ["Winter Cup"]
    assert names(conn, %{q: "%"}) == []
    assert names(conn, %{status: "full"}) == ["Full night"]
    assert names(conn, %{status: "running"}) == ["Live night"]
    assert names(conn, %{club: private.uuid}) == []
    assert length(names(conn, %{club: public.uuid, limit: 2})) == 2

    assert %{"error" => _} = conn |> get(~p"/api/cab/v1/events?rated=maybe") |> json_response(422)
    assert %{"error" => _} = conn |> get(~p"/api/cab/v1/events?guests=1") |> json_response(422)
    assert %{"error" => _} = conn |> get(~p"/api/cab/v1/events?status=soon") |> json_response(422)
    assert %{"error" => _} = conn |> get(~p"/api/cab/v1/events?format=wsdc") |> json_response(422)
    # a parameter it does not know is ignored, as query strings go
    assert names(conn, %{sort: "name"}) == names(conn)
  end

  test "mine: the events the caller attends or runs", %{conn: conn, head: head, events: events} do
    debater = user_fixture()

    Cab.Repo.insert!(%Cab.Registrations.Registration{
      event_id: events.open.id,
      user_id: debater.id
    })

    assert names(log_in(conn, debater), %{mine: true}) == ["Open night"]
    # the head runs every event of their clubs, members-only included
    assert "Members night" in names(log_in(conn, head), %{mine: true})
    assert names(conn, %{mine: true}) == []
  end

  test "an event's page carries its settings", %{conn: conn, events: events} do
    stub_engine_state()
    body = conn |> get(~p"/api/cab/v1/events/#{events.cup.uuid}") |> json_response(200)
    assert %{"rated" => "yes", "guests" => false} = body
  end

  test "the old /sessions paths answer as their /events twins, marked deprecated",
       %{conn: conn, events: events} do
    stub_engine_state()
    old = get(conn, ~p"/api/cab/v1/sessions/#{events.open.uuid}")
    new = get(conn, ~p"/api/cab/v1/events/#{events.open.uuid}")

    assert json_response(old, 200) == json_response(new, 200)
    assert get_resp_header(old, "deprecation") == ["true"]

    assert get_resp_header(old, "link") ==
             [~s(</api/cab/v1/events/#{events.open.uuid}>; rel="successor-version")]

    assert get_resp_header(new, "deprecation") == []
  end

  defp log_in(conn, user), do: init_test_session(conn, %{user_id: user.id})

  # an empty one-round event, enough for the event page
  defp stub_engine_state do
    Cab.EngineStub.stub(fn conn ->
      body =
        case conn.request_path do
          "/api/events/" <> rest ->
            cond do
              String.ends_with?(rest, "/rounds") -> [%{"id" => 21, "sequence" => 1}]
              String.ends_with?(rest, "/participants") -> []
              true -> %{"id" => 11, "name" => "Night", "status" => "scheduled"}
            end

          "/api/rounds/" <> _ ->
            []
        end

      Req.Test.json(conn, %{"status" => "success", "data" => body})
    end)
  end
end
