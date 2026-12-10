defmodule CabWeb.EventsLiveTest do
  @moduledoc """
  /events: every event the viewer may see, whatever it is, across clubs, in one list - running, coming (soonest first), finished
  (latest first); a search and filters by club, format, status and the
  person's own, in the URL; anyone with an account
  registers for an open one, member or not.
  """
  use CabWeb.ConnCase, async: false

  import Cab.Fixtures
  import Phoenix.LiveViewTest

  setup do
    head = user_fixture(%{node_user_id: 9})
    club = club_fixture(head, %{name: "Open Club", engine_organisation_id: 3})
    other = club_fixture(head, %{name: "Other Club", engine_organisation_id: 5})

    private =
      club_fixture(head, %{name: "Closed Club", is_private: true, engine_organisation_id: 4})

    spar = event_fixture(club, name: "Thursday event", engine_event_id: 11)
    event_fixture(other, name: "Aussie night", format: "aus", engine_event_id: 17)
    event_fixture(club, name: "Winter Cup", rated: "yes", engine_event_id: 12)
    event_fixture(private, name: "Members night", engine_event_id: 13)

    event_fixture(club,
      name: "Live night",
      started_at: DateTime.utc_now(:second),
      engine_event_id: 16
    )

    event_fixture(club,
      name: "Old night",
      started_at: ~U[2026-11-01 18:00:00Z],
      finished_at: ~U[2026-11-01 21:00:00Z],
      engine_event_id: 14
    )

    Cab.EngineStub.stub(fn conn ->
      data =
        case conn.request_path do
          "/api/users/schedule" -> %{"as_adjudicator" => [], "as_player" => []}
          _other -> []
        end

      Req.Test.json(conn, %{"status" => "success", "data" => data})
    end)

    %{head: head, club: club, other: other, spar: spar}
  end

  test "/events: one list, running then coming then finished; members-only clubs hidden",
       %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/events")

    for name <- ["Live night", "Thursday event", "Aussie night", "Winter Cup", "Old night"],
        do: assert(has_element?(view, "#events", name))

    assert html =~ ~r/Live night.*Thursday event.*Old night/s
    refute html =~ "Members night"
    refute html =~ ~s(id="events-running")
    assert has_element?(view, ~s(#sidenav a[href="/events"]))
    refute has_element?(view, ~s(#sidenav a[href="/tournaments"]))
  end

  test "rated and guests filter the list, in the URL", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/events?rated=yes")
    assert has_element?(view, "#events", "Winter Cup")
    refute has_element?(view, "#events", "Thursday event")
    assert has_element?(view, "#events", "rated")

    {:ok, view, _html} = live(conn, ~p"/events?guests=no")
    assert has_element?(view, "#events", "Winter Cup")
    refute has_element?(view, "#events", "Thursday event")

    {:ok, view, _html} = live(conn, ~p"/events?rated=no&guests=yes")
    assert has_element?(view, "#events", "Thursday event")
    refute has_element?(view, "#events", "Winter Cup")
  end

  test "the search finds the event's or the club's name as one types, no reload",
       %{conn: conn, other: other} do
    {:ok, view, _html} = live(conn, ~p"/events?status=upcoming")

    view |> element("#events-filters") |> render_change(%{"q" => "aussie", "club" => ""})
    assert_patch(view, "/events?q=aussie&status=upcoming")
    assert has_element?(view, "#events", "Aussie night")
    refute has_element?(view, "#events", "Thursday event")
    assert has_element?(view, ~s(#events-filter-q[value="aussie"]))

    # picking a club keeps the search and the status
    view
    |> element("#events-filters")
    |> render_change(%{"q" => "aussie", "club" => other.uuid})

    assert_patch(view, "/events?club=#{other.uuid}&q=aussie&status=upcoming")

    # a pill patches the same page
    view |> element(~s(#events-filter-format a[href*="format=aus"])) |> render_click()
    assert_patch(view, "/events?club=#{other.uuid}&format=aus&q=aussie&status=upcoming")

    {:ok, view, _html} = live(conn, ~p"/events?q=other+club")
    assert has_element?(view, "#events", "Aussie night")
    refute has_element?(view, "#events", "Thursday event")

    # LIKE's own characters are only text
    {:ok, view, _html} = live(conn, ~p"/events?q=%25")
    refute has_element?(view, "#events", "Thursday event")
    assert render(view) =~ "Nothing matches these filters."
  end

  test "the filters are links that keep each other, as on the public site",
       %{conn: conn, other: other} do
    {:ok, view, _html} = live(conn, ~p"/events?club=#{other.uuid}")
    assert has_element?(view, "#events", "Aussie night")
    refute has_element?(view, "#events", "Thursday event")
    # a status link keeps the club; All drops only the status
    assert has_element?(
             view,
             ~s(#events-filter-status a[href="/events?club=#{other.uuid}&status=upcoming"])
           )

    assert has_element?(view, ~s(#events-filter-status a.on[href="/events?club=#{other.uuid}"]))

    {:ok, view, _html} = live(conn, ~p"/events?format=aus")
    assert has_element?(view, "#events", "Aussie night")
    refute has_element?(view, "#events", "Thursday event")

    {:ok, view, _html} = live(conn, ~p"/events?status=finished")
    assert has_element?(view, "#events", "Old night")
    refute has_element?(view, "#events", "Thursday event")
  end

  test "mine: only the events the person runs or attends", %{conn: conn, head: head} do
    stranger = user_fixture(%{node_user_id: 66})

    {:ok, _view, html} =
      conn |> init_test_session(%{user_id: stranger.id}) |> live(~p"/events?mine=true")

    refute html =~ "Thursday event"

    {:ok, _view, html} =
      conn |> init_test_session(%{user_id: head.id}) |> live(~p"/events?mine=true")

    assert html =~ "Thursday event"
  end

  test "anyone with an account sees Register, member or not; visitors do not",
       %{conn: conn, spar: spar} do
    stranger = user_fixture(%{node_user_id: 66})

    {:ok, view, _html} =
      conn |> init_test_session(%{user_id: stranger.id}) |> live(~p"/events")

    assert has_element?(view, "#register-#{spar.uuid}")

    {:ok, view, _html} = live(conn, ~p"/events")
    refute has_element?(view, "#register-#{spar.uuid}")
  end
end
