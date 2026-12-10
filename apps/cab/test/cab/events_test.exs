defmodule Cab.EventsTest do
  use Cab.DataCase, async: true

  import Cab.Fixtures

  alias Cab.{Events, Repo}
  alias Cab.Events.Event

  defp stub(fun) do
    Cab.EngineStub.stub(fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      params = if body == "", do: %{}, else: Jason.decode!(body)
      fun.(conn, params)
    end)
  end

  defp ok(conn, data), do: Req.Test.json(conn, %{"status" => "success", "data" => data})

  # the standard state read (event + round + participants + rooms)
  # that every gated lifecycle call now makes first; returns nil for
  # anything else so callers can chain their own stubs with ||
  defp state_stub(conn, participants, rooms \\ []) do
    case {conn.method, conn.request_path} do
      {"GET", "/api/events/11"} -> ok(conn, %{"id" => 11, "status" => "scheduled"})
      {"GET", "/api/events/11/rounds"} -> ok(conn, [%{"id" => 21, "sequence" => 1}])
      {"GET", "/api/events/11/participants"} -> ok(conn, participants)
      {"GET", "/api/rounds/21/rooms"} -> ok(conn, rooms)
      _ -> nil
    end
  end

  defp claims(conn) do
    ["Bearer " <> token] = Plug.Conn.get_req_header(conn, "authorization")
    signer = Joken.Signer.create("HS256", "test-engine-secret")
    {:ok, claims} = Joken.verify(token, signer)
    claims
  end

  setup do
    head = user_fixture(%{node_user_id: 9})
    club = club_fixture(head, %{engine_organisation_id: 3})
    %{head: head, club: club}
  end

  test "an admin's owner action reaches the engine as the club's head", %{club: club} do
    admin =
      user_fixture(%{node_user_id: 70})
      |> Ecto.Changeset.change(is_admin: true)
      |> Cab.Repo.update!()

    test_pid = self()

    stub(fn conn, _params ->
      case {conn.method, conn.request_path} do
        {"POST", "/api/events/3"} ->
          send(test_pid, {:as, claims(conn)["id"]})
          ok(conn, %{"id" => 11, "name" => "Admin night", "status" => "scheduled"})

        {"GET", "/api/events/11/feedback-questions"} ->
          Req.Test.json(conn, %{"status" => "success", "data" => []})

        {"POST", "/api/events/11/feedback-questions"} ->
          Req.Test.json(conn, %{"status" => "success", "data" => %{"id" => 1}})

        {"POST", "/api/events/11/rounds"} ->
          ok(conn, %{"id" => 21, "sequence" => 1})
      end
    end)

    assert {:ok, _event} = Events.open(admin, club, "Admin night")
    # the head (engine user 9), never the admin (70), whom the engine does not know as owner
    assert_received {:as, 9}
  end

  test "an event is unrated with guests unless it says otherwise; an unknown rating is refused",
       %{club: club} do
    assert %Event{rated: "no", guests: true} = event_fixture(club, engine_event_id: 11)

    refused =
      %Event{club_id: club.id, engine_event_id: 12}
      |> Ecto.Changeset.change(rated: "maybe")
      |> Event.changeset()

    refute refused.valid?
    assert {"is invalid", _} = refused.errors[:rated]

    # asking to be rated turns guests off
    asked = %Event{club_id: club.id, engine_event_id: 12, rated: "requested"} |> Event.changeset()
    assert Ecto.Changeset.get_field(asked, :guests) == false

    # the database refuses an unknown rating too, whatever the changeset says
    assert_raise Ecto.ConstraintError, ~r/rated_known/, fn ->
      Repo.insert!(%Event{
        club_id: club.id,
        engine_event_id: 13,
        uuid: Ecto.UUID.generate(),
        rated: "maybe",
        guests: false
      })
    end
  end

  test "open/3 creates event + one round + the gateway row", %{head: head, club: club} do
    stub(fn conn, params ->
      case {conn.method, conn.request_path} do
        {"POST", "/api/events/3"} ->
          assert params["name"] == "Tuesday night"
          ok(conn, %{"id" => 11, "name" => "Tuesday night", "status" => "scheduled"})

        {"GET", "/api/events/11/feedback-questions"} ->
          Req.Test.json(conn, %{"status" => "success", "data" => []})

        {"POST", "/api/events/11/feedback-questions"} ->
          Req.Test.json(conn, %{"status" => "success", "data" => %{"id" => 1}})

        {"POST", "/api/events/11/rounds"} ->
          assert params == %{"name" => "Club round", "sequence" => 1}
          ok(conn, %{"id" => 21, "sequence" => 1})
      end
    end)

    assert {:ok, event} = Events.open(head, club, "Tuesday night")
    assert event.engine_event_id == 11
    # the round id is stamped so later reads skip the rounds lookup
    assert event.engine_round_id == 21
    assert event.opened_by_user_id == head.id
    assert Events.get_for_club(club, event.uuid).id == event.id

    # its short link exists from the start, and asking again gives the same
    assert %Cab.ShortLinks.ShortLink{code: code} =
             Cab.Repo.get_by(Cab.ShortLinks.ShortLink, event_id: event.id)

    assert Events.short_url(event) == CabWeb.Endpoint.url() <> "/" <> code
    assert Events.short_url(event, 3) == CabWeb.Endpoint.url() <> "/" <> code <> "/3"
    assert Cab.Repo.aggregate(Cab.ShortLinks.ShortLink, :count) == 1
  end

  test "state with a stamped round id fans the reads out and skips no data",
       %{club: club} do
    event = event_fixture(club, engine_event_id: 11, engine_round_id: 21)

    stub(fn conn, _params ->
      case {conn.method, conn.request_path} do
        {"GET", "/api/events/11"} ->
          ok(conn, %{"id" => 11, "name" => "Night", "status" => "scheduled"})

        {"GET", "/api/events/11/rounds"} ->
          ok(conn, [%{"id" => 21, "sequence" => 1}])

        {"GET", "/api/events/11/participants"} ->
          ok(conn, [%{"id" => 41, "role" => "speaker", "display_name" => "Ann"}])

        {"GET", "/api/rounds/21/rooms"} ->
          ok(conn, [%{"id" => 71, "status" => "pending"}])
      end
    end)

    assert {:ok, state} = Events.state(%{event | club: club})
    assert state.round["id"] == 21
    assert [%{"id" => 41}] = state.signups
    # rooms are numbered inside the event; the engine id stays the address
    assert [%{"id" => 71, "no" => 1}] = state.rooms
    assert state.stage == :running
  end

  test "signup registers self without a role choice while :signup", %{club: club} do
    user = user_fixture(%{node_user_id: 44, name: "Ann B"})
    event = event_fixture(club, engine_event_id: 11)

    stub(fn conn, params ->
      state_stub(conn, []) ||
        case {conn.method, conn.request_path} do
          {"POST", "/api/events/11/participants"} ->
            assert params == %{
                     "display_name" => "Ann B",
                     "role" => "speaker",
                     "user_id" => 44
                   }

            ok(conn, %{"id" => 41, "role" => "speaker"})
        end
    end)

    assert {:ok, %{"id" => 41}} = Events.signup(user, event)
  end

  test "signup is 409-gated once sign-ups close", %{club: club} do
    user = user_fixture(%{node_user_id: 44})
    closed = closed_event_fixture(club, engine_event_id: 11)

    stub(fn conn, _params -> state_stub(conn, []) end)

    assert {:error, :conflict, message} = Events.signup(user, closed)
    assert message =~ "Registration is not open."
  end

  test "successful writes announce the event; refused ones stay silent", %{club: club} do
    event = event_fixture(club, engine_event_id: 11)
    uuid = event.uuid
    Events.subscribe(event)

    stub(fn conn, _params -> state_stub(conn, []) end)

    assert {:ok, closed} = Events.close_signups(event)
    # the change notice carries the state the writer read once
    assert_receive {:event_state, ^uuid, %{stage: _}}

    # a refused write (409 gate) broadcasts nothing
    assert {:error, :conflict, _} = Events.close_signups(%{closed | club: club})
    refute_receive {:event_state, _, _}, 50
  end

  test "simultaneous changes share their state reads", %{club: club} do
    event = event_fixture(club, engine_event_id: 11)
    uuid = event.uuid
    Events.subscribe(event)
    {:ok, reads} = Agent.start_link(fn -> 0 end)

    stub(fn conn, _params ->
      if conn.request_path == "/api/events/11" do
        Agent.update(reads, &(&1 + 1))
        Process.sleep(30)
      end

      state_stub(conn, [])
    end)

    1..20
    |> Enum.map(fn _ -> Task.async(fn -> Events.broadcast(event) end) end)
    |> Enum.each(&Task.await/1)

    assert_receive {:event_state, ^uuid, _}
    # twenty changes, a handful of reads at most
    assert Agent.get(reads, & &1) <= 3
  end

  describe "allocator draft" do
    setup %{club: club} do
      event = event_fixture(club, engine_event_id: 11)

      signups =
        [%{"id" => 90, "role" => "adjudicator", "display_name" => "Judge"}] ++
          for(i <- 1..8, do: %{"id" => i, "role" => "speaker", "display_name" => "S#{i}"})

      stub(fn conn, _params -> state_stub(conn, signups) end)
      %{event: event, signups: signups}
    end

    test "simultaneous drags from several tabs all land", %{event: event, signups: signups} do
      slots = ["1:judge" | for(side <- ~w(og oo cg co), n <- [1, 2], do: "1:#{side}:#{n}")]
      pids = [90 | Enum.to_list(1..8)]

      Enum.zip(pids, slots)
      |> Enum.map(fn {pid, slot} -> Task.async(fn -> Events.place(event, pid, slot) end) end)
      |> Enum.each(&({:ok, _} = Task.await(&1)))

      draft = Events.draft(Cab.Events.get_by_uuid(event.uuid), signups)
      assert map_size(draft) == 9
      assert draft["1:judge"] == 90
    end

    test "place, swap on an occupied slot, unplace", %{event: event, signups: signups} do
      {:ok, event} = Events.place(event, 1, "1:og:1")
      {:ok, event} = Events.place(event, 2, "1:oo:1")
      assert Events.draft(event, signups) == %{"1:og:1" => 1, "1:oo:1" => 2}

      # dropping 1 onto 2's slot swaps them
      {:ok, event} = Events.place(event, 1, "1:oo:1")
      assert Events.draft(event, signups) == %{"1:oo:1" => 1, "1:og:1" => 2}

      {:ok, event} = Events.unplace(event, 1)
      assert Events.draft(event, signups) == %{"1:og:1" => 2}
    end

    test "anyone fits any slot; slots must exist", %{event: event} do
      assert {:ok, _} = Events.place(event, 90, "1:og:1")
      assert {:ok, _} = Events.place(event, 1, "1:judge")
      assert {:error, "That seat doesn't exist."} = Events.place(event, 1, "3:og:1")
    end

    test "people who left the signups drop out of the draft", %{event: event} do
      {:ok, event} = Events.place(event, 1, "1:og:1")
      assert Events.draft(event, [%{"id" => 2, "role" => "speaker"}]) == %{}
    end

    test "the head sets the room count by hand and back to automatic",
         %{event: event, signups: signups} do
      # nine people: one room automatically
      assert Events.rooms_for(event, signups) == 1
      assert {:error, "That seat doesn't exist."} = Events.place(event, 1, "3:og:1")

      # three rooms by hand (digits from a form work too); room 3 exists now
      assert {:ok, event} = Events.set_draft_rooms(event, "3")
      assert event.draft_rooms == 3
      assert Events.rooms_for(event, signups) == 3
      {:ok, _} = Events.place(event, 1, "1:og:1")
      {:ok, event} = Events.place(event, 2, "3:og:1")
      assert Events.draft(event, signups) == %{"1:og:1" => 1, "3:og:1" => 2}

      # the choice survives a reload
      assert Events.get_by_uuid(event.uuid).draft_rooms == 3

      # fewer rooms: whoever sat past the new count goes back to the tray
      assert {:ok, event} = Events.set_draft_rooms(event, 2)
      assert event.draft_allocation == %{"1:og:1" => 1}

      # automatic again: the count follows the sign-ups
      assert {:ok, event} = Events.set_draft_rooms(event, "automatic")
      assert event.draft_rooms == nil
      assert Events.rooms_for(event, signups) == 1
      assert Events.draft(event, signups) == %{"1:og:1" => 1}

      # sensible bounds: 1 to 20
      for bad <- [0, 21, -1, "x", "2.5", 1.5] do
        assert {:error, %{rooms: "The number of rooms is 1 to 20, or automatic."}} =
                 Events.set_draft_rooms(event, bad)
      end

      assert {:ok, %{draft_rooms: 20}} = Events.set_draft_rooms(event, 20)
      assert {:ok, %{draft_rooms: 1}} = Events.set_draft_rooms(event, 1)
    end

    test "start makes exactly the rooms of a count set by hand",
         %{head: head, event: event, signups: signups} do
      test_pid = self()

      stub(fn conn, params ->
        state_stub(conn, signups) ||
          case {conn.method, conn.request_path} do
            {"PUT", "/api/events/11/participants/" <> _pid} ->
              ok(conn, %{})

            {"POST", "/api/rounds/21/rooms"} ->
              send(test_pid, {:room, params})
              ok(conn, %{"id" => 71})
          end
      end)

      # nine people would be one room anyway; the head says one, and
      # a second automatic room never appears
      {:ok, event} = Events.set_draft_rooms(event, 1)
      slots = ["1:judge" | for(side <- ~w(og oo cg co), n <- [1, 2], do: "1:#{side}:#{n}")]

      for {pid, slot} <- Enum.zip([90 | Enum.to_list(1..8)], slots),
          do: {:ok, _} = Events.place(event, pid, slot)

      {:ok, event} = Events.set_draft_rooms(event, 2)

      # an empty second room is refused, nothing is created
      assert {:error, %{rooms: "Every room needs an adjudicator."}} =
               Events.start_from_draft(head, event)

      refute_received {:room, _}
      # the refused start leaves registration open
      assert Events.get_by_uuid(event.uuid).signups_closed_at == nil

      {:ok, event} = Events.set_draft_rooms(event, 1)
      assert {:ok, 1} = Events.start_from_draft(head, event)
      assert_received {:room, %{"teams" => [_, _, _, _]}}
      refute_received {:room, _}
    end

    test "the room count is fixed once the rooms are made", %{club: club} do
      event = event_fixture(club, engine_event_id: 11)
      stub(fn conn, _params -> state_stub(conn, [], [%{"id" => 71, "status" => "pending"}]) end)

      assert {:error, :conflict, "The rooms are fixed once the event runs."} =
               Events.set_draft_rooms(event, 2)
    end
  end

  test "room_count is the only automatic part: ceil(people / 9), at least one" do
    people = fn n -> for i <- 1..n, do: %{"id" => i, "role" => "speaker"} end

    assert Events.room_count([]) == 1
    assert Events.room_count(people.(9)) == 1
    assert Events.room_count(people.(10)) == 2
    # 13 speakers and a judge
    assert Events.room_count(people.(14)) == 2
    assert Events.room_count(people.(19)) == 3
  end

  test "an Australs room seats seven: six speakers and a judge" do
    people = fn n -> for i <- 1..n, do: %{"id" => i, "role" => "speaker"} end
    aus = Cab.Format.get("aus")

    assert Events.room_count(people.(7), aus) == 1
    assert Events.room_count(people.(8), aus) == 2
    assert Events.room_count(people.(14), aus) == 2
    assert Events.rooms_for(%Cab.Events.Event{format: "aus"}, people.(15)) == 3
  end

  test "close_signups / reopen_signups flip the registration window", %{club: club} do
    event = event_fixture(club, engine_event_id: 11)

    stub(fn conn, _params -> state_stub(conn, []) end)

    assert {:ok, closed} = Events.close_signups(event)
    assert %DateTime{} = closed.signups_closed_at

    # already closed -> conflict
    assert {:error, :conflict, message} = Events.close_signups(%{closed | club: club})
    assert message =~ "only be closed while it is open"

    assert {:ok, reopened} = Events.reopen_signups(%{closed | club: club})
    assert reopened.signups_closed_at == nil

    # reopen only while closed
    assert {:error, :conflict, message} = Events.reopen_signups(%{reopened | club: club})
    assert message =~ "only reopen while it is closed"

    # rooms made -> neither close nor reopen
    stub(fn conn, _params -> state_stub(conn, [], [%{"id" => 71, "status" => "pending"}]) end)

    assert {:error, :conflict, _} = Events.close_signups(%{reopened | club: club})
  end

  test "state/1 derives the stage from engine data + the registration window", %{club: club} do
    open_event = event_fixture(club, engine_event_id: 11)
    closed_event = closed_event_fixture(club, engine_event_id: 11)

    for {event, event_status, rooms, expected} <- [
          {open_event, "scheduled", [], :signup},
          {closed_event, "scheduled", [], :closed},
          {open_event, "scheduled", [%{"id" => 71, "status" => "pending"}], :running},
          {closed_event, "scheduled", [%{"id" => 71, "status" => "pending"}], :running},
          {closed_event, "completed", [%{"id" => 71, "status" => "confirmed"}], :done}
        ] do
      stub(fn conn, _params ->
        case conn.request_path do
          "/api/events/11" -> ok(conn, %{"id" => 11, "status" => event_status})
          "/api/events/11/rounds" -> ok(conn, [%{"id" => 21, "sequence" => 1}])
          "/api/events/11/participants" -> ok(conn, [%{"id" => 41, "role" => "speaker"}])
          "/api/rounds/21/rooms" -> ok(conn, rooms)
        end
      end)

      assert {:ok, state} = Events.state(event)
      assert state.stage == expected
      assert state.signups == [%{"id" => 41, "role" => "speaker"}]
    end
  end

  defp signup_cast do
    speakers =
      for id <- 1..8 do
        %{
          "id" => id,
          "role" => "speaker",
          "display_name" => "Speaker #{id}",
          "user_id" => 400 + id
        }
      end

    judges = [
      %{"id" => 99, "role" => "adjudicator", "display_name" => "Judge", "user_id" => 499}
    ]

    {speakers, judges}
  end

  test "make_rooms/3 creates rooms exactly as composed, irons included",
       %{head: head, club: club} do
    event = closed_event_fixture(club, engine_event_id: 11)
    {speakers, judges} = signup_cast()
    test_pid = self()

    stub(fn conn, params ->
      state_stub(conn, speakers ++ judges) ||
        case {conn.method, conn.request_path} do
          {"POST", "/api/rounds/21/rooms"} ->
            send(test_pid, {:room, params})
            ok(conn, %{"id" => 71})
        end
    end)

    composition = [
      %{
        "adjudicator_participant_id" => 99,
        "teams" => [[8, 1], [2, 7], [3, 6], [4, 5]]
      }
    ]

    assert {:ok, 1} = Events.make_rooms(head, event, composition)
    assert_received {:room, room_params}
    assert [%{"participant_id" => 99, "role" => "chair"}] = room_params["adjudicators"]

    assert [
             %{"participant_ids" => [8, 1], "position" => 1},
             %{"participant_ids" => [2, 7], "position" => 2},
             %{"participant_ids" => [3, 6], "position" => 3},
             %{"participant_ids" => [4, 5], "position" => 4}
           ] = room_params["teams"]

    # a 1-speaker team is a declared iron - valid composition, the
    # single speaker goes in alone (speakers 4 and 5 sit out)
    iron_composition = [
      %{
        "adjudicator_participant_id" => 99,
        "teams" => [[8, 1], [2, 7], [3, 6], [5]]
      }
    ]

    assert {:ok, 1} = Events.make_rooms(head, event, iron_composition)
    assert_received {:room, room_params}

    assert [
             %{"participant_ids" => [8, 1], "position" => 1},
             %{"participant_ids" => [2, 7], "position" => 2},
             %{"participant_ids" => [3, 6], "position" => 3},
             %{"participant_ids" => [5], "position" => 4}
           ] = room_params["teams"]

    # the start is recorded on cab's row - lists read it, not the engine
    recorded = Events.get_by_uuid(event.uuid)
    assert %DateTime{} = recorded.started_at
    assert recorded.rooms_count == 1
    assert Events.stage_of(recorded) == :running
  end

  test "make_rooms/3 re-roles people to where the head dragged them",
       %{head: head, club: club} do
    event = closed_event_fixture(club, engine_event_id: 11)
    {speakers, judges} = signup_cast()
    test_pid = self()

    stub(fn conn, params ->
      state_stub(conn, speakers ++ judges) ||
        case {conn.method, conn.request_path} do
          {"PUT", "/api/events/11/participants/" <> id} ->
            send(test_pid, {:role, String.to_integer(id), params["role"]})
            ok(conn, %{"id" => id})

          {"POST", "/api/rounds/21/rooms"} ->
            ok(conn, %{"id" => 71})
        end
    end)

    # speaker 8 chairs, the signed-up judge 99 speaks in an iron
    composition = [
      %{"adjudicator_participant_id" => 8, "teams" => [[1, 2], [3, 4], [5, 6], [99]]}
    ]

    assert {:ok, 1} = Events.make_rooms(head, event, composition)
    assert_received {:role, 8, "adjudicator"}
    assert_received {:role, 99, "speaker"}
    # people already in the right role are not rewritten
    refute_received {:role, 1, _}
  end

  test "make_rooms/3 is gated on :closed", %{head: head, club: club} do
    event = event_fixture(club, engine_event_id: 11)
    {speakers, judges} = signup_cast()

    stub(fn conn, _params -> state_stub(conn, speakers ++ judges) end)

    composition = [
      %{"adjudicator_participant_id" => 99, "teams" => [[1, 2], [3, 4], [5, 6], [7, 8]]}
    ]

    assert {:error, :conflict, message} = Events.make_rooms(head, event, composition)
    assert message =~ "Rooms are made after registration closes"
  end

  test "make_rooms/3 validates the composition against the signups",
       %{head: head, club: club} do
    event = closed_event_fixture(club, engine_event_id: 11)
    {speakers, judges} = signup_cast()

    stub(fn conn, _params -> state_stub(conn, speakers ++ judges) end)

    compose = fn judge, teams ->
      [%{"adjudicator_participant_id" => judge, "teams" => teams}]
    end

    full = [[1, 2], [3, 4], [5, 6], [7, 8]]

    # a stranger cannot sit anywhere; nobody twice, chair included
    assert {:error, %{rooms: message}} = Events.make_rooms(head, event, compose.(1, full))
    assert message =~ "placed in two seats"

    assert {:error, %{rooms: message}} =
             Events.make_rooms(head, event, compose.(99, [[1, 2], [3, 4], [5, 6], [7, 999]]))

    assert message =~ "isn't in this event"

    assert {:error, %{rooms: message}} =
             Events.make_rooms(head, event, compose.(99, [[1, 2], [3, 4], [5, 6], [7, 1]]))

    assert message =~ "placed in two seats"

    # shape: 4 teams of 1-2 (irons allowed, empties not), adjudicator
    # required, non-empty list
    assert {:error, %{rooms: message}} =
             Events.make_rooms(head, event, compose.(99, [[1, 2], [3, 4], [5, 6]]))

    assert message =~ "teams of one to 2 speakers"

    assert {:error, %{rooms: message}} =
             Events.make_rooms(head, event, compose.(99, [[1, 2], [3, 4], [5, 6], []]))

    assert message =~ "teams of one to 2 speakers"

    assert {:error, %{rooms: message}} =
             Events.make_rooms(
               head,
               event,
               compose.(99, [[1, 2], [3, 4], [5, 6], [7, 8, 1]])
             )

    assert message =~ "teams of one to 2 speakers"

    assert {:error, %{rooms: message}} =
             Events.make_rooms(head, event, [%{"teams" => full}])

    assert message =~ "Every room needs an adjudicator."

    assert {:error, %{rooms: _}} = Events.make_rooms(head, event, [])
    assert {:error, %{rooms: _}} = Events.make_rooms(head, event, "nope")

    # integer-strings (the HTML compose form) parse fine - but then
    # the engine call runs, so stub the room POST too
    stub(fn conn, _params ->
      state_stub(conn, speakers ++ judges) ||
        case {conn.method, conn.request_path} do
          {"POST", "/api/rounds/21/rooms"} -> ok(conn, %{"id" => 71})
        end
    end)

    strings =
      compose.("99", [["1", "2"], ["3", "4"], ["5", "6"], ["7", "8"]])

    assert {:ok, 1} = Events.make_rooms(head, event, strings)
  end

  test "signup_for signs an approved member up on the head's behalf",
       %{head: head, club: club} do
    member = user_fixture(%{node_user_id: 44, name: "Ann B"})
    membership_fixture(member, club)
    outsider = user_fixture(%{node_user_id: 55})
    event = event_fixture(club, engine_event_id: 11)
    test_pid = self()

    stub(fn conn, params ->
      state_stub(conn, []) ||
        case {conn.method, conn.request_path} do
          {"POST", "/api/events/11/participants"} ->
            send(test_pid, {:added, claims(conn), params})
            ok(conn, %{"id" => 41, "role" => params["role"]})
        end
    end)

    assert {:ok, %{"id" => 41}} = Events.signup_for(head, event, member.username)

    # registered AS the head, FOR the member's engine user
    assert_received {:added, %{"id" => 9}, params}

    assert params == %{
             "display_name" => "Ann B",
             "role" => "speaker",
             "user_id" => 44
           }

    # only approved members
    assert {:error, message} = Events.signup_for(head, event, outsider.username)
    assert message =~ "is not a member of this club"
    assert {:error, message} = Events.signup_for(head, event, "who-dis")
    assert message =~ "is not a member of this club"
  end

  test "remove_signup: the head removes anyone, a member only themselves",
       %{head: head, club: club} do
    member = user_fixture(%{node_user_id: 44})
    membership_fixture(member, club)
    other = user_fixture(%{node_user_id: 55})
    membership_fixture(other, club)
    event = event_fixture(club, engine_event_id: 11)
    test_pid = self()

    participants = [
      %{"id" => 41, "user_id" => 44, "role" => "speaker", "display_name" => "m"},
      %{"id" => 42, "user_id" => 55, "role" => "speaker", "display_name" => "o"}
    ]

    stub(fn conn, params ->
      state_stub(conn, participants) ||
        case {conn.method, conn.request_path} do
          {"PUT", "/api/events/11/participants/" <> pid} ->
            send(test_pid, {:renamed, pid, params["display_name"]})
            ok(conn, %{"id" => pid})

          {"DELETE", "/api/events/11/participants/" <> pid} ->
            send(test_pid, {:deleted, pid, claims(conn)})
            Req.Test.json(conn, %{"status" => "success", "message" => "Participant archived."})
        end
    end)

    # a member cannot remove someone else's signup
    assert {:error, :forbidden} = Events.remove_signup(member, event, 42)
    refute_received {:deleted, _pid, _claims}

    # self-removal - the engine call still runs as the club head
    # (participant deletion is owner-only in the engine); the name is
    # overwritten first, so the archived row keeps nothing personal
    assert :ok = Events.remove_signup(member, event, 41)
    assert_received {:renamed, "41", "removed"}
    assert_received {:deleted, "41", %{"id" => 9}}

    # the head removes anyone
    assert :ok = Events.remove_signup(head, event, 42)
    assert_received {:deleted, "42", %{"id" => 9}}

    assert {:error, "That person isn't in this event."} =
             Events.remove_signup(head, event, 77)
  end

  test "remove_signup: once rooms exist only the waitlist can go", %{head: head, club: club} do
    event = event_fixture(club, engine_event_id: 11)
    test_pid = self()

    participants = [
      %{"id" => 41, "user_id" => 44, "role" => "speaker", "display_name" => "Seated"},
      %{"id" => 42, "user_id" => 55, "role" => "speaker", "display_name" => "Waiting"},
      %{"id" => 43, "user_id" => 66, "role" => "adjudicator", "display_name" => "Chair"}
    ]

    rooms = [
      %{
        "id" => 71,
        "status" => "pending",
        "RoomTeams" => [%{"RoomSpeakers" => [%{"EventParticipant" => %{"id" => 41}}]}],
        "RoomAdjudicators" => [%{"role" => "chair", "EventParticipant" => %{"id" => 43}}]
      }
    ]

    stub(fn conn, _params ->
      state_stub(conn, participants, rooms) ||
        case {conn.method, conn.request_path} do
          {"PUT", "/api/events/11/participants/" <> _pid} ->
            ok(conn, %{})

          {"DELETE", "/api/events/11/participants/" <> pid} ->
            send(test_pid, {:deleted, pid})
            Req.Test.json(conn, %{"status" => "success"})
        end
    end)

    assert {:error, :conflict, message} = Events.remove_signup(head, event, 41)
    assert message =~ "Seated is seated in a room"
    assert {:error, :conflict, _} = Events.remove_signup(head, event, 43)
    refute_received {:deleted, _}

    assert :ok = Events.remove_signup(head, event, 42)
    assert_received {:deleted, "42"}
  end

  test "remove_signups: each id by the single removal's rules; refusals carry the reason",
       %{head: head, club: club} do
    member = user_fixture(%{node_user_id: 44})
    membership_fixture(member, club)
    event = event_fixture(club, engine_event_id: 11)
    test_pid = self()

    participants = [
      %{"id" => 41, "user_id" => 44, "role" => "speaker", "display_name" => "Own"},
      %{"id" => 42, "user_id" => 55, "role" => "speaker", "display_name" => "Seated"},
      %{"id" => 43, "user_id" => 66, "role" => "speaker", "display_name" => "Waiting"}
    ]

    rooms = [
      %{
        "id" => 71,
        "status" => "pending",
        "RoomTeams" => [%{"RoomSpeakers" => [%{"EventParticipant" => %{"id" => 42}}]}],
        "RoomAdjudicators" => []
      }
    ]

    stub(fn conn, _params ->
      state_stub(conn, participants, rooms) ||
        case {conn.method, conn.request_path} do
          {"PUT", "/api/events/11/participants/" <> _pid} ->
            ok(conn, %{})

          {"DELETE", "/api/events/11/participants/" <> pid} ->
            send(test_pid, {:deleted, pid})
            Req.Test.json(conn, %{"status" => "success"})
        end
    end)

    # a member: only their own signup goes
    assert %{removed: [41], refused: [{43, refused}]} =
             Events.remove_signups(member, event, [41, 43])

    assert refused == "Only the club head can remove other people."
    assert_received {:deleted, "41"}
    refute_received {:deleted, "43"}

    # the head: everyone not seated, duplicates once, order kept
    assert %{removed: [43], refused: [{42, seated}, {77, missing}]} =
             Events.remove_signups(head, event, [42, 43, 43, 77])

    assert seated =~ "Seated is seated in a room"
    assert missing == "That person isn't in this event."
    assert_received {:deleted, "43"}
    refute_received {:deleted, _}
  end

  test "delete_rooms removes pending rooms only", %{head: head, club: club} do
    event = event_fixture(club, engine_event_id: 11)
    test_pid = self()

    rooms_stub = fn rooms ->
      stub(fn conn, _params ->
        case {conn.method, conn.request_path} do
          {"GET", "/api/events/11/rounds"} ->
            ok(conn, [%{"id" => 21, "sequence" => 1}])

          {"GET", "/api/rounds/21/rooms"} ->
            ok(conn, rooms)

          {"DELETE", "/api/rooms/" <> id} ->
            send(test_pid, {:deleted_room, id})
            Req.Test.json(conn, %{"status" => "success", "message" => "Room archived."})
        end
      end)
    end

    event
    |> Ecto.Changeset.change(started_at: DateTime.utc_now(:second), rooms_count: 2)
    |> Cab.Repo.update!()

    rooms_stub.([%{"id" => 71, "status" => "pending"}, %{"id" => 72, "status" => "pending"}])
    assert {:ok, 2} = Events.delete_rooms(head, event)
    assert_received {:deleted_room, "71"}
    assert_received {:deleted_room, "72"}

    # the recorded start is cleared with the rooms
    recorded = Events.get_by_uuid(event.uuid)
    assert {recorded.started_at, recorded.rooms_count} == {nil, 0}

    rooms_stub.([%{"id" => 71, "status" => "pending"}, %{"id" => 72, "status" => "judging"}])
    assert {:error, "Rooms can only be deleted" <> _} = Events.delete_rooms(head, event)
    refute_received {:deleted_room, _id}

    rooms_stub.([])
    assert {:error, "This event has no rooms to delete."} = Events.delete_rooms(head, event)
  end

  test "editing a confirmed ballot: head only, unconfirm + replace + reconfirm, never wiped",
       %{head: head, club: club} do
    judge = user_fixture(%{node_user_id: 77})
    event = event_fixture(club, engine_event_id: 11)
    test_pid = self()
    confirmed = %{engine_room() | "status" => "confirmed"}

    stub(fn conn, params ->
      case {conn.method, conn.request_path} do
        {"GET", "/api/events/11/rounds"} ->
          ok(conn, [%{"id" => 21, "sequence" => 1}])

        {"GET", "/api/rounds/21/rooms"} ->
          ok(conn, [confirmed])

        {"PATCH", "/api/rooms/71/unconfirm"} ->
          send(test_pid, {:unconfirmed, claims(conn)})
          Req.Test.json(conn, %{"status" => "success", "message" => "ok"})

        {"POST", "/api/rooms/71/scores"} ->
          send(test_pid, {:scores, params})
          Req.Test.json(conn, %{"status" => "success", "message" => "ok"})

        {"PATCH", "/api/rooms/71/confirm"} ->
          send(test_pid, :confirmed)
          Req.Test.json(conn, %{"status" => "success", "message" => "ok"})
      end
    end)

    scores = ballot_scores([{1, 151}, {2, 157}, {3, 149}, {4, 147}])

    # the chair cannot edit once confirmed - the ballot is the head's
    assert {:error, :forbidden} = Events.submit_ballot(judge, event, 71, scores)
    refute_received {:unconfirmed, _}

    # the head edits: cab unconfirms as the head, the resubmission
    # replaces the ballot atomically and it re-confirms right after
    assert :ok = Events.submit_ballot(head, event, 71, scores)
    assert_received {:unconfirmed, %{"id" => 9}}
    assert_received {:scores, %{"teamRankings" => [_ | _]}}
    assert_received :confirmed
  end

  test "cancel archives the engine event and removes the gateway row",
       %{head: head, club: club} do
    event = event_fixture(club, engine_event_id: 11)
    test_pid = self()

    stub(fn conn, _params ->
      state_stub(conn, []) ||
        case {conn.method, conn.request_path} do
          {"DELETE", "/api/events/11"} ->
            send(test_pid, :event_deleted)
            Req.Test.json(conn, %{"status" => "success", "message" => "Event archived."})
        end
    end)

    assert {:ok, _deleted} = Events.cancel(head, event)
    assert_received :event_deleted
    assert Events.get_by_uuid(event.uuid) == nil
  end

  test "only an event nobody signed up for can be deleted", %{head: head, club: club} do
    event = event_fixture(club, engine_event_id: 11)
    test_pid = self()
    {:ok, world} = Agent.start_link(fn -> {[], []} end)

    stub(fn conn, _params ->
      {signups, rooms} = Agent.get(world, & &1)

      state_stub(conn, signups, rooms) ||
        case {conn.method, conn.request_path} do
          {"DELETE", "/api/events/11"} ->
            send(test_pid, :event_deleted)
            Req.Test.json(conn, %{"status" => "success", "message" => "Event archived."})
        end
    end)

    signup = %{"id" => 41, "role" => "speaker", "display_name" => "Ann"}

    # one sign-up is enough to keep it
    Agent.update(world, fn _ -> {[signup], []} end)
    assert {:error, :conflict, message} = Events.cancel(head, event)
    assert message =~ "People signed up for this event"

    # rooms (and with them any ballot) keep it too
    Agent.update(world, fn _ -> {[signup], [%{"id" => 71, "status" => "confirmed"}]} end)
    assert {:error, :conflict, message} = Events.cancel(head, event)
    assert message =~ "This event has rooms"

    refute_received :event_deleted
    assert Events.get_by_uuid(event.uuid)

    # once everyone is gone again, it can go
    Agent.update(world, fn _ -> {[], []} end)
    assert {:ok, _deleted} = Events.cancel(head, event)
    assert_received :event_deleted
  end

  # Engine room: chair user 77, 4 teams at positions 1..4; team at
  # position p is room_team 100+p with room_speakers 200+2p-1/200+2p
  # spoken by participants 300+2p-1/300+2p.
  defp engine_room(chair_user_id \\ 77) do
    %{
      "id" => 71,
      "status" => "judging",
      "Motion" => %{"motion_text" => "THW test", "created_at" => "2026-10-09T18:00:00Z"},
      "RoomAdjudicators" => [
        %{
          "id" => 1,
          "role" => "chair",
          "EventParticipant" => %{"id" => 90, "user_id" => chair_user_id}
        }
      ],
      "RoomTeams" =>
        for position <- 1..4 do
          %{
            "id" => 100 + position,
            "position" => position,
            "Team" => %{"name" => "Team #{position}"},
            "RoomSpeakers" =>
              for n <- [1, 2] do
                %{
                  "id" => 200 + position * 2 - 2 + n,
                  "EventParticipant" => %{"id" => 300 + position * 2 - 2 + n}
                }
              end
          }
        end
    }
  end

  # two entries per position; score = totals[position] split 60/40
  defp ballot_scores(totals) do
    Enum.flat_map(totals, fn {position, total} ->
      [
        %{
          "position" => position,
          "speaker_participant_id" => 300 + position * 2 - 1,
          "iron" => false,
          "score" => total - 75.0
        },
        %{
          "position" => position,
          "speaker_participant_id" => 300 + position * 2,
          "iron" => false,
          "score" => 75.0
        }
      ]
    end)
  end

  defp stub_ballot_room(room, test_pid) do
    stub(fn conn, params ->
      case {conn.method, conn.request_path} do
        {"GET", "/api/events/11/rounds"} ->
          ok(conn, [%{"id" => 21, "sequence" => 1}])

        {"GET", "/api/rounds/21/rooms"} ->
          ok(conn, [room])

        {"POST", "/api/rooms/71/scores"} ->
          send(test_pid, {:scores, claims(conn), params})
          Req.Test.json(conn, %{"status" => "success", "message" => "ok"})

        {"PATCH", "/api/rooms/71/confirm"} ->
          send(test_pid, {:confirmed, claims(conn)})
          Req.Test.json(conn, %{"status" => "success", "message" => "ok"})
      end
    end)
  end

  test "submit_ballot derives ranks from totals, submits as the judge and confirms as the head",
       %{club: club} do
    judge = user_fixture(%{node_user_id: 77})
    event = event_fixture(club, engine_event_id: 11)
    stub_ballot_room(engine_room(), self())

    # totals: p2 157 > p1 151 > p3 149 > p4 147
    scores =
      ballot_scores([{1, 151}, {2, 157}, {3, 149}, {4, 147}])

    assert :ok = Events.submit_ballot(judge, event, 71, scores)

    # the ballot goes in as the judge (engine chair guard applies)
    assert_received {:scores, %{"id" => 77}, params}

    assert params["teamRankings"] == [
             %{"room_team_id" => 102, "rank" => 1},
             %{"room_team_id" => 101, "rank" => 2},
             %{"room_team_id" => 103, "rank" => 3},
             %{"room_team_id" => 104, "rank" => 4}
           ]

    speaks = Map.new(params["speakerScores"], &{&1["room_speaker_id"], &1["score"]})
    assert map_size(speaks) == 8
    assert speaks[203] == 82.0 and speaks[204] == 75.0
    assert speaks[201] == 76.0 and speaks[202] == 75.0

    # confirm is owner-only in the engine -> runs as the club head
    assert_received {:confirmed, %{"id" => 9}}
  end

  # an Australs room: Government v Opposition, three speakers each
  defp australs_room do
    %{
      engine_room()
      | "RoomTeams" =>
          for position <- 1..2 do
            %{
              "id" => 100 + position,
              "position" => position,
              "Team" => %{"name" => "Team #{position}"},
              "RoomSpeakers" =>
                for n <- 1..3 do
                  %{
                    "id" => 200 + position * 3 - 3 + n,
                    "EventParticipant" => %{"id" => 300 + position * 3 - 3 + n}
                  }
                end
            }
          end
    }
  end

  test "an Australs ballot: six scores, the higher total wins", %{club: club} do
    judge = user_fixture(%{node_user_id: 77})
    event = event_fixture(club, engine_event_id: 11, format: "aus")
    stub_ballot_room(australs_room(), self())

    scores =
      for position <- 1..2, n <- 1..3 do
        %{
          "position" => position,
          "speaker_participant_id" => 300 + position * 3 - 3 + n,
          "iron" => false,
          "score" => if(position == 2, do: 76.0, else: 74.0)
        }
      end

    assert :ok = Events.submit_ballot(judge, event, 71, scores)
    assert_received {:scores, %{"id" => 77}, params}

    assert params["teamRankings"] == [
             %{"room_team_id" => 102, "rank" => 1},
             %{"room_team_id" => 101, "rank" => 2}
           ]

    assert length(params["speakerScores"]) == 6

    # a BP-shaped ballot doesn't fit an Australs room
    assert {:error, %{scores: message}} =
             Events.submit_ballot(
               judge,
               event,
               71,
               ballot_scores([{1, 151}, {2, 157}, {3, 149}, {4, 147}])
             )

    assert message =~ "Position must be 1 to 2"
  end

  test "submit_ballot maps an iron speech onto the teammate's slot", %{club: club} do
    judge = user_fixture(%{node_user_id: 77})
    event = event_fixture(club, engine_event_id: 11)
    stub_ballot_room(engine_room(), self())

    # participant 301 speaks both OG speeches (iron) - second score
    # lands on room_speaker 202, the teammate's slot
    scores =
      ballot_scores([{2, 157}, {3, 149}, {4, 147}]) ++
        [
          %{"position" => 1, "speaker_participant_id" => 301, "iron" => false, "score" => 76},
          %{"position" => 1, "speaker_participant_id" => 301, "iron" => true, "score" => 75.0}
        ]

    assert :ok = Events.submit_ballot(judge, event, 71, scores)
    assert_received {:scores, _claims, params}

    speaks = Map.new(params["speakerScores"], &{&1["room_speaker_id"], &1["score"]})
    assert speaks[201] == 76.0 and speaks[202] == 75.0
    # not an iron in the draw, so no speech is marked for the engine
    refute Enum.any?(params["speakerScores"], &Map.has_key?(&1, "is_iron"))
    # the teammate's seat carries who actually spoke
    moved = Enum.find(params["speakerScores"], &(&1["room_speaker_id"] == 202))
    assert moved["participant_id"] == 301

    refute Map.has_key?(
             Enum.find(params["speakerScores"], &(&1["room_speaker_id"] == 201)),
             "participant_id"
           )
  end

  test "an iron team's marked speech goes to the engine as is_iron", %{club: club} do
    judge = user_fixture(%{node_user_id: 77})
    event = event_fixture(club, engine_event_id: 11)

    # the draw's OG is an iron: participant 301 holds both slots
    iron_room =
      update_in(engine_room(), ["RoomTeams"], fn teams ->
        Enum.map(teams, fn
          %{"position" => 1} = team ->
            update_in(team, ["RoomSpeakers"], fn slots ->
              Enum.map(slots, &put_in(&1, ["EventParticipant", "id"], 301))
            end)

          team ->
            team
        end)
      end)

    stub_ballot_room(iron_room, self())

    scores =
      ballot_scores([{2, 157}, {3, 149}, {4, 147}]) ++
        [
          %{"position" => 1, "speaker_participant_id" => 301, "iron" => false, "score" => 76},
          %{"position" => 1, "speaker_participant_id" => 301, "iron" => true, "score" => 75.0}
        ]

    assert :ok = Events.submit_ballot(judge, event, 71, scores)
    assert_received {:scores, _claims, params}

    irons = for %{"is_iron" => true} = s <- params["speakerScores"], do: s
    assert [%{"room_speaker_id" => 202, "score" => 75.0}] = irons
  end

  test "submit_ballot rejects tied team totals naming the total", %{club: club} do
    judge = user_fixture(%{node_user_id: 77})
    event = event_fixture(club, engine_event_id: 11)
    stub_ballot_room(engine_room(), self())

    scores = ballot_scores([{1, 151}, {2, 151}, {3, 149}, {4, 147}])

    assert {:error, %{scores: message}} = Events.submit_ballot(judge, event, 71, scores)
    assert message =~ "151"
    assert message =~ "Teams can't tie"
    refute_received {:scores, _claims, _params}
  end

  test "submit_ballot validates score bounds and whole points", %{club: club} do
    judge = user_fixture(%{node_user_id: 77})
    event = event_fixture(club, engine_event_id: 11)

    for bad <- [49, 101, 75.5, nil, "76"] do
      scores =
        ballot_scores([{2, 157}, {3, 149}, {4, 147}]) ++
          [
            %{"position" => 1, "speaker_participant_id" => 301, "score" => bad},
            %{"position" => 1, "speaker_participant_id" => 302, "score" => 75.0}
          ]

      assert {:error, %{scores: message}} = Events.submit_ballot(judge, event, 71, scores)
      assert message =~ "whole points from 50 to 100"
    end

    # not two entries per team
    assert {:error, %{scores: message}} =
             Events.submit_ballot(judge, event, 71, ballot_scores([{1, 151}, {2, 157}]))

    assert message =~ "8 scores"
  end

  test "submit_ballot is judge-or-head only", %{club: club, head: head} do
    event = event_fixture(club, engine_event_id: 11)
    scores = ballot_scores([{1, 151}, {2, 157}, {3, 149}, {4, 147}])

    # a member who is neither the room's chair nor the head -> forbidden
    outsider = user_fixture(%{node_user_id: 55})
    membership_fixture(outsider, club)
    stub_ballot_room(engine_room(77), self())

    assert {:error, :forbidden} = Events.submit_ballot(outsider, event, 71, scores)
    refute_received {:scores, _claims, _params}

    # the head is not the chair but submits under full control
    assert :ok = Events.submit_ballot(head, event, 71, scores)
    assert_received {:scores, %{"id" => 9}, _params}
    assert_received {:confirmed, %{"id" => 9}}
  end

  test "set_prep_until moves the end of prep in the engine, or clears it", %{club: club} do
    event = event_fixture(club, engine_event_id: 11)
    ends = DateTime.add(DateTime.utc_now(:second), 900, :second)
    test_pid = self()

    stub(fn conn, params ->
      case {conn.method, conn.request_path} do
        {"PATCH", "/api/rooms/71/prep"} ->
          send(test_pid, {:prep, params["prep_ends_at"]})
          ok(conn, %{"room_id" => 71, "prep_ends_at" => params["prep_ends_at"]})
      end
    end)

    assert {:ok, _} = Events.set_prep_until(event, 71, ends)
    assert_received {:prep, sent}
    assert {:ok, ^ends, _} = DateTime.from_iso8601(sent)

    assert {:ok, _} = Events.set_prep_until(event, 71, nil)
    assert_received {:prep, nil}
  end

  test "every room's winner counts, in room order" do
    room = fn no, status, winner ->
      %{
        "id" => 70 + no,
        "no" => no,
        "status" => status,
        "RoomTeams" => [
          %{"rank" => 2, "Team" => %{"name" => "Runner #{no}"}},
          %{"rank" => 1, "Team" => %{"name" => winner}}
        ]
      }
    end

    rooms = [room.(2, "confirmed", "Taras & Yurii"), room.(1, "completed", "Olena & Sofiia")]

    assert [{%{"no" => 1}, "Olena & Sofiia"}, {%{"no" => 2}, "Taras & Yurii"}] =
             Events.winners_by_room(rooms)

    assert Events.winner_from_rooms(rooms) == "Olena & Sofiia (R1), Taras & Yurii (R2)"

    # one room: just the team; a room still debating has no winner yet
    assert Events.winner_from_rooms([room.(1, "completed", "Olena & Sofiia")]) ==
             "Olena & Sofiia"

    assert Events.winner_from_rooms([room.(1, "judging", "Olena & Sofiia")]) == nil
  end

  test "submit_ballot waits for the room's motion", %{club: club, head: head} do
    event = event_fixture(club, engine_event_id: 11)
    scores = ballot_scores([{1, 151}, {2, 157}, {3, 149}, {4, 147}])
    stub_ballot_room(Map.delete(engine_room(77), "Motion"), self())

    assert {:error, "Publish the room's motion first."} =
             Events.submit_ballot(head, event, 71, scores)

    refute_received {:scores, _claims, _params}
  end

  test "submit_ballot rejects foreign speakers and foreign rooms", %{club: club} do
    judge = user_fixture(%{node_user_id: 77})
    event = event_fixture(club, engine_event_id: 11)
    stub_ballot_room(engine_room(), self())

    scores =
      ballot_scores([{2, 157}, {3, 149}, {4, 147}]) ++
        [
          %{"position" => 1, "speaker_participant_id" => 999, "score" => 76},
          %{"position" => 1, "speaker_participant_id" => 302, "score" => 75.0}
        ]

    assert {:error, %{scores: message}} = Events.submit_ballot(judge, event, 71, scores)
    assert message =~ "doesn't match the room's draw"

    assert {:error, "That room is not part of this event."} =
             Events.submit_ballot(
               judge,
               event,
               72,
               ballot_scores([{1, 151}, {2, 157}, {3, 149}, {4, 147}])
             )
  end

  test "user_history is ONE engine call mapped onto cab's recorded events",
       %{club: club} do
    speaker = user_fixture(%{node_user_id: 44})
    judge = user_fixture(%{node_user_id: 77})

    event =
      event_fixture(club,
        engine_event_id: 11,
        finished_at: ~U[2026-10-08 20:00:00Z],
        winner_user_ids: [44]
      )

    test_pid = self()

    stub(fn conn, _params ->
      case conn.request_path do
        "/api/users/history" ->
          send(test_pid, {:history_for, claims(conn)["id"]})

          # 99 is an event cab does not know - dropped
          case claims(conn)["id"] do
            44 ->
              ok(conn, %{"as_adjudicator" => [], "as_player" => [%{"id" => 11}, %{"id" => 99}]})

            77 ->
              ok(conn, %{"as_adjudicator" => [%{"id" => 11}], "as_player" => []})
          end
      end
    end)

    assert [row] = Events.user_history(speaker)
    assert_received {:history_for, 44}

    assert {row.club, row.role, row.won, row.event_uuid} ==
             {club.name, "speaker", true, event.uuid}

    assert row.date == event.finished_at

    # the judge participated but never competes for the win
    assert [%{role: "adjudicator", won: false}] = Events.user_history(judge)

    # a user without an engine counterpart never participated
    assert Events.user_history(user_fixture(%{node_user_id: nil})) == []
  end

  test "reopen_event runs a finished event's event again and forgets the winner",
       %{head: head, club: club} do
    event =
      event_fixture(club,
        engine_event_id: 11,
        engine_round_id: 21,
        started_at: ~U[2026-10-09 18:00:00Z],
        finished_at: ~U[2026-10-09 21:00:00Z],
        winner_name: "Winners",
        winner_user_ids: [444]
      )

    test_pid = self()

    stub(fn conn, params ->
      case {conn.method, conn.request_path} do
        {"GET", "/api/events/11"} ->
          ok(conn, %{
            "id" => 11,
            "name" => "Night",
            "status" => "completed"
          })

        {"GET", "/api/events/11/rounds"} ->
          ok(conn, [%{"id" => 21, "sequence" => 1, "status" => "completed"}])

        {"GET", "/api/events/11/participants"} ->
          ok(conn, [])

        {"GET", "/api/rounds/21/rooms"} ->
          ok(conn, [%{"id" => 71, "status" => "confirmed", "RoomTeams" => []}])

        {"PUT", "/api/events/11"} ->
          send(test_pid, {:engine_event, params})
          ok(conn, %{"id" => 11})
      end
    end)

    assert :ok = Events.reopen_event(head, event)
    assert_received {:engine_event, %{"status" => "in_progress"}}

    reopened = Events.get_by_uuid(event.uuid)

    assert {reopened.finished_at, reopened.winner_name, reopened.winner_user_ids} ==
             {nil, nil, []}

    assert Events.stage_of(reopened) == :running

    # only a finished event reopens: the engine's event runs again
    stub(fn conn, _params ->
      case {conn.method, conn.request_path} do
        {"GET", "/api/events/11"} -> ok(conn, %{"id" => 11, "status" => "in_progress"})
        {"GET", "/api/events/11/rounds"} -> ok(conn, [%{"id" => 21, "sequence" => 1}])
        {"GET", "/api/events/11/participants"} -> ok(conn, [])
        {"GET", "/api/rounds/21/rooms"} -> ok(conn, [%{"id" => 71, "status" => "confirmed"}])
      end
    end)

    assert {:error, :conflict, message} = Events.reopen_event(head, reopened)
    assert message =~ "Only a finished event"
  end

  test "finish completes round and event and records the winner verbatim",
       %{head: head, club: club} do
    event = event_fixture(club, engine_event_id: 11, engine_round_id: 21)
    test_pid = self()

    stub(fn conn, params ->
      case {conn.method, conn.request_path} do
        {"GET", "/api/events/11"} ->
          ok(conn, %{"id" => 11, "name" => "Night", "status" => "scheduled"})

        {"GET", "/api/events/11/rounds"} ->
          ok(conn, [%{"id" => 21, "sequence" => 1}])

        {"GET", "/api/events/11/participants"} ->
          ok(conn, [
            %{"id" => 41, "user_id" => 444, "role" => "speaker"},
            %{"id" => 42, "user_id" => 445, "role" => "speaker"}
          ])

        {"GET", "/api/rounds/21/rooms"} ->
          ok(conn, [
            %{
              "id" => 71,
              "status" => "confirmed",
              "RoomTeams" => [
                %{
                  "rank" => 1,
                  "Team" => %{"name" => "Winners"},
                  "RoomSpeakers" => [%{"EventParticipant" => %{"id" => 41}}]
                },
                %{
                  "rank" => 2,
                  "Team" => %{"name" => "Others"},
                  "RoomSpeakers" => [%{"EventParticipant" => %{"id" => 42}}]
                }
              ]
            }
          ])

        {"PUT", "/api/rounds/21"} ->
          send(test_pid, {:round, params})
          ok(conn, %{"id" => 21, "status" => "completed"})

        {"PUT", "/api/events/11"} ->
          send(test_pid, {:engine_event, params})
          ok(conn, %{"id" => 11, "status" => "completed"})
      end
    end)

    assert :ok = Events.finish(head, event)
    assert_received {:round, %{"status" => "completed"}}
    assert_received {:engine_event, %{"status" => "completed"}}

    recorded = Events.get_by_uuid(event.uuid)
    assert %DateTime{} = recorded.finished_at
    assert recorded.winner_name == "Winners"
    assert recorded.winner_user_ids == [444]
    assert Events.stage_of(recorded) == :done
  end

  test "a reopened event finishes again: its round stays completed, untouched",
       %{head: head, club: club} do
    event =
      event_fixture(club,
        engine_event_id: 11,
        engine_round_id: 21,
        started_at: ~U[2026-10-09 18:00:00Z]
      )

    test_pid = self()

    stub(fn conn, params ->
      case {conn.method, conn.request_path} do
        {"GET", "/api/events/11"} ->
          ok(conn, %{"id" => 11, "name" => "Night", "status" => "in_progress"})

        # reopen_event leaves the engine's round completed
        {"GET", "/api/events/11/rounds"} ->
          ok(conn, [%{"id" => 21, "sequence" => 1, "status" => "completed"}])

        {"GET", "/api/events/11/participants"} ->
          ok(conn, [])

        {"GET", "/api/rounds/21/rooms"} ->
          ok(conn, [%{"id" => 71, "status" => "confirmed", "RoomTeams" => []}])

        {"PUT", "/api/rounds/21"} ->
          send(test_pid, :round_touched)

          conn
          |> Plug.Conn.put_status(400)
          |> Req.Test.json(%{
            "status" => "error",
            "message" => "Cannot modify a round that has already been completed"
          })

        {"PUT", "/api/events/11"} ->
          send(test_pid, {:engine_event, params})
          ok(conn, %{"id" => 11, "status" => "completed"})
      end
    end)

    assert :ok = Events.finish(head, event)
    refute_received :round_touched
    assert_received {:engine_event, %{"status" => "completed"}}
    assert %DateTime{} = Events.get_by_uuid(event.uuid).finished_at
  end

  describe "the club's current event" do
    test "a running event first, else the nearest scheduled date", %{club: club} do
      _far = event_fixture(club, scheduled_at: ~U[2026-12-01 18:00:00Z])
      near = event_fixture(club, scheduled_at: ~U[2026-11-01 18:00:00Z])
      _unscheduled = event_fixture(club)
      assert Events.current_for_club(club).id == near.id

      running = event_fixture(club, started_at: ~U[2026-10-20 18:00:00Z])
      assert Events.current_for_club(club).id == running.id
      assert Events.focus_for_club(club).id == running.id
    end

    test "unscheduled events come after scheduled ones, newest first", %{club: club} do
      _older = event_fixture(club)
      newer = event_fixture(club)
      assert Events.current_for_club(club).id == newer.id

      dated = event_fixture(club, scheduled_at: ~U[2027-01-01 18:00:00Z])
      assert Events.current_for_club(club).id == dated.id
    end

    test "with nothing unfinished, the event finished last", %{club: club} do
      assert Events.focus_for_club(club) == nil

      _first = event_fixture(club, finished_at: ~U[2026-10-01 20:00:00Z])
      last = event_fixture(club, finished_at: ~U[2026-10-08 20:00:00Z])
      assert Events.current_for_club(club) == nil
      assert Events.focus_for_club(club).id == last.id
    end

    test "lists events by date, latest first", %{club: club} do
      a = event_fixture(club, scheduled_at: ~U[2026-10-01 18:00:00Z])
      c = event_fixture(club, scheduled_at: ~U[2026-11-01 18:00:00Z])
      b = event_fixture(club, scheduled_at: ~U[2026-10-15 18:00:00Z])
      assert Enum.map(Events.list_for_club(club), & &1.id) == [c.id, b.id, a.id]
    end
  end
end
