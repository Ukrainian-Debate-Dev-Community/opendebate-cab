defmodule CabWeb.EventSettingsTest do
  @moduledoc """
  An event is an event: how it runs is its settings. Rated asks a
  platform admin (who approves - the engine's is_ranked follows - or
  declines); a rated event takes no guests; otherwise the head lets
  guests in or not, when opening it and later in Run.
  """

  use CabWeb.ConnCase, async: true

  import Cab.Fixtures
  import Ecto.Query, only: [from: 2]

  alias Cab.Repo
  alias Cab.Events.Event

  @secret "test-engine-secret"

  setup %{conn: conn} do
    head = user_fixture(%{node_user_id: 9})
    club = club_fixture(head, %{engine_organisation_id: 3})
    %{conn: conn, head: head, club: club}
  end

  defp log_in(conn, user) do
    conn
    |> init_test_session(%{user_id: user.id})
    |> Plug.Conn.put_private(:plug_skip_csrf_protection, true)
  end

  defp ok(conn, data), do: Req.Test.json(conn, %{"status" => "success", "data" => data})

  defp claims(conn) do
    ["Bearer " <> token] = Plug.Conn.get_req_header(conn, "authorization")
    {:ok, claims} = Joken.verify(token, Joken.Signer.create("HS256", @secret))
    claims
  end

  # opening an event: the engine event and its round; anything else
  # (the feedback form) answers empty. Each request is sent to the test.
  defp engine_for_open do
    test = self()

    Cab.EngineStub.stub(fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:engine, conn.method, conn.request_path, body})

      case {conn.method, conn.request_path} do
        {"POST", "/api/events/3"} -> ok(conn, %{"id" => 12, "name" => "Cup"})
        {"POST", "/api/events/12/rounds"} -> ok(conn, %{"id" => 22, "sequence" => 1})
        _other -> ok(conn, [])
      end
    end)
  end

  # event 11's state for Run, nobody signed up
  defp engine_state do
    Cab.EngineStub.stub(fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/api/events/11"} -> ok(conn, %{"id" => 11, "status" => "scheduled"})
        {"GET", "/api/events/11/rounds"} -> ok(conn, [%{"id" => 21, "sequence" => 1}])
        {"GET", "/api/events/11/participants"} -> ok(conn, [])
        {"GET", "/api/rounds/21/rooms"} -> ok(conn, [])
        _other -> ok(conn, [])
      end
    end)
  end

  defp open(conn, head, club, params) do
    engine_for_open()

    conn
    |> log_in(head)
    |> post(~p"/events", Map.merge(%{"club" => club.uuid, "name" => "Cup"}, params))
  end

  defp only_event(club), do: Repo.get_by!(Event, club_id: club.id)

  describe "opening an event" do
    test "the form offers rated or not, and guests as pills that rated locks",
         %{conn: conn, head: head, club: club} do
      html = conn |> log_in(head) |> get(~p"/events/new") |> html_response(200)

      assert html =~ ~s(data-switch="rated")
      assert html =~ ~s(name="rated" value="yes")
      # guests welcome by default; rated switches the pills off on sign-in only
      assert html =~ ~r/name="guests" value="yes" checked/
      assert html =~ ~s(data-off="yes")
      assert html =~ ~s(data-off-value="no")
      # one club headed: no club to choose, it is named instead
      refute html =~ ~s(<select name="club")
      assert html =~ ~s(name="club" value="#{club.uuid}")
      assert html =~ "In #{club.name}."
    end

    test "unrated with guests, or unrated without", %{conn: conn, head: head, club: club} do
      open(conn, head, club, %{"rated" => "no", "guests" => "yes"})
      assert %Event{rated: "no", guests: true} = only_event(club)

      Repo.delete_all(Event)
      open(conn, head, club, %{"rated" => "no"})
      assert %Event{rated: "no", guests: false} = only_event(club)
    end

    test "rated asks an admin: no guests, and the engine is not told yet",
         %{conn: conn, head: head, club: club} do
      open(conn, head, club, %{"rated" => "yes", "guests" => "yes"})

      assert %Event{rated: "requested", guests: false} = only_event(club)
      assert_received {:engine, "POST", "/api/events/3", body}
      refute Jason.decode!(body)["is_ranked"]
      refute_received {:engine, "PUT", _path, _body}
    end
  end

  describe "an admin decides a request" do
    setup %{club: club} do
      admin = user_fixture(%{node_user_id: 1})
      admin = admin |> Ecto.Changeset.change(is_admin: true) |> Repo.update!()
      event = event_fixture(club, name: "Winter Cup", rated: "requested")
      %{admin: admin, event: event}
    end

    test "the request is listed; approving rates it in the engine, as admin",
         %{conn: conn, admin: admin, event: event} do
      html = conn |> log_in(admin) |> get(~p"/admin") |> html_response(200)
      assert html =~ ~s(id="rated-requests")
      assert html =~ "Winter Cup"

      test = self()

      Cab.EngineStub.stub(fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {:rated, conn.method, conn.request_path, Jason.decode!(body), claims(conn)})
        ok(conn, %{"id" => 11, "is_ranked" => true})
      end)

      approved = conn |> log_in(admin) |> post(~p"/admin/events/#{event.uuid}/rated/approve")

      assert Phoenix.Flash.get(approved.assigns.flash, :info) =~ "is rated"
      assert_received {:rated, "PUT", "/api/events/11", %{"is_ranked" => true}, claims}
      assert %{"isAdmin" => true} = claims
      assert %Event{rated: "yes", guests: false} = Repo.get!(Event, event.id)

      # decided once: a second click changes nothing
      again = conn |> log_in(admin) |> post(~p"/admin/events/#{event.uuid}/rated/approve")
      assert Phoenix.Flash.get(again.assigns.flash, :error) =~ "no longer asks"
    end

    test "declining keeps it unrated; the engine is never told",
         %{conn: conn, admin: admin, event: event} do
      Cab.EngineStub.stub(fn _conn -> flunk("the engine is not called on a decline") end)

      conn |> log_in(admin) |> post(~p"/admin/events/#{event.uuid}/rated/decline")
      assert %Event{rated: "no", guests: false} = Repo.get!(Event, event.id)
    end

    test "nobody else decides", %{conn: conn, head: head, event: event} do
      assert conn
             |> log_in(head)
             |> post(~p"/admin/events/#{event.uuid}/rated/approve")
             |> response(404)

      assert Repo.get!(Event, event.id).rated == "requested"
    end
  end

  describe "the head in Run" do
    test "lets guests in or not", %{conn: conn, head: head, club: club} do
      event = event_fixture(club, guests: false)
      engine_state()
      conn = log_in(conn, head)

      page = conn |> get(~p"/events/#{event.uuid}/run") |> html_response(200)
      assert page =~ ~s(id="guests-form")

      saved = post(conn, ~p"/events/#{event.uuid}/run/guests", %{"guests" => "yes"})
      assert Phoenix.Flash.get(saved.assigns.flash, :info) == "Guests may register."
      assert Repo.get!(Event, event.id).guests

      post(conn, ~p"/events/#{event.uuid}/run/guests", %{"guests" => "no"})
      refute Repo.get!(Event, event.id).guests
    end

    test "a rated event takes no guests", %{conn: conn, head: head, club: club} do
      event = event_fixture(club, rated: "yes")
      engine_state()
      conn = log_in(conn, head)

      page = conn |> get(~p"/events/#{event.uuid}/run") |> html_response(200)
      # in sight, muted and locked on sign-in only
      assert page =~ ~s(id="guests-form")
      assert page =~ ~r/<fieldset class="f-set" disabled/
      assert page =~ "only people who sign in take part"

      refused = post(conn, ~p"/events/#{event.uuid}/run/guests", %{"guests" => "yes"})
      assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "only people who sign in"
      refute Repo.get!(Event, event.id).guests
    end
  end

  test "the database keeps a rated event free of guests", %{club: club} do
    event = event_fixture(club)

    assert_raise Postgrex.Error, ~r/guests_not_rated/, fn ->
      Repo.update_all(from(e in Event, where: e.id == ^event.id),
        set: [rated: "yes", guests: true]
      )
    end
  end
end
