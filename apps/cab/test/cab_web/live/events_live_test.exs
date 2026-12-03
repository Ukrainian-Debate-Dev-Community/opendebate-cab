defmodule CabWeb.EventsLiveTest do
  @moduledoc """
  /spars and /tournaments: every event of the kind the viewer may see,
  across clubs, in one list - running, coming (soonest first), finished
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

    spar = event_fixture(club, name: "Thursday spar", engine_event_id: 11)
    event_fixture(other, name: "Aussie night", format: "aus", engine_event_id: 17)
    event_fixture(club, name: "Winter Cup", kind: "tournament", engine_event_id: 12)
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

    Req.Test.stub(Core.Engine, fn conn ->
      data =
        case conn.request_path do
          "/api/users/schedule" -> %{"as_adjudicator" => [], "as_player" => []}
          _other -> []
        end

      Req.Test.json(conn, %{"status" => "success", "data" => data})
    end)

    %{head: head, club: club, other: other, spar: spar}
  end

  test "/spars: one list, running then coming then finished; members-only clubs hidden",
       %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/spars")

    for name <- ["Live night", "Thursday spar", "Aussie night", "Old night"],
        do: assert(has_element?(view, "#events", name))

    assert html =~ ~r/Live night.*Thursday spar.*Old night/s
    refute html =~ "Winter Cup"
    refute html =~ "Members night"
    refute html =~ ~s(id="events-running")
    assert has_element?(view, ~s(#sidenav a[href="/spars"]))
    assert has_element?(view, ~s(#sidenav a[href="/tournaments"]))
  end

  test "/tournaments shows tournaments only", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/tournaments")
    assert has_element?(view, "#events", "Winter Cup")
    refute html =~ "Thursday spar"
  end

  test "the search finds the event's or the club's name as one types, no reload",
       %{conn: conn, other: other} do
    {:ok, view, _html} = live(conn, ~p"/spars?status=open")

    view |> element("#events-filters") |> render_change(%{"q" => "aussie", "club" => ""})
    assert_patch(view, "/spars?q=aussie&status=open")
    assert has_element?(view, "#events", "Aussie night")
    refute has_element?(view, "#events", "Thursday spar")
    assert has_element?(view, ~s(#events-filter-q[value="aussie"]))

    # picking a club keeps the search and the status
    view
    |> element("#events-filters")
    |> render_change(%{"q" => "aussie", "club" => other.uuid})

    assert_patch(view, "/spars?club=#{other.uuid}&q=aussie&status=open")

    # a pill patches the same page
    view |> element(~s(#events-filter-format a[href*="format=aus"])) |> render_click()
    assert_patch(view, "/spars?club=#{other.uuid}&format=aus&q=aussie&status=open")

    {:ok, view, _html} = live(conn, ~p"/spars?q=other+club")
    assert has_element?(view, "#events", "Aussie night")
    refute has_element?(view, "#events", "Thursday spar")

    # LIKE's own characters are only text
    {:ok, view, _html} = live(conn, ~p"/spars?q=%25")
    refute has_element?(view, "#events", "Thursday spar")
    assert render(view) =~ "Nothing matches these filters."
  end

  test "the filters are links that keep each other, as on the public site",
       %{conn: conn, other: other} do
    {:ok, view, _html} = live(conn, ~p"/spars?club=#{other.uuid}")
    assert has_element?(view, "#events", "Aussie night")
    refute has_element?(view, "#events", "Thursday spar")
    # a status link keeps the club; All drops only the status
    assert has_element?(
             view,
             ~s(#events-filter-status a[href="/spars?club=#{other.uuid}&status=open"])
           )

    assert has_element?(view, ~s(#events-filter-status a.on[href="/spars?club=#{other.uuid}"]))

    {:ok, view, _html} = live(conn, ~p"/spars?format=aus")
    assert has_element?(view, "#events", "Aussie night")
    refute has_element?(view, "#events", "Thursday spar")

    {:ok, view, _html} = live(conn, ~p"/spars?status=finished")
    assert has_element?(view, "#events", "Old night")
    refute has_element?(view, "#events", "Thursday spar")
  end

  test "mine: only the events the person runs or attends", %{conn: conn, head: head} do
    stranger = user_fixture(%{node_user_id: 66})

    {:ok, _view, html} =
      conn |> init_test_session(%{user_id: stranger.id}) |> live(~p"/spars?mine=true")

    refute html =~ "Thursday spar"

    {:ok, _view, html} =
      conn |> init_test_session(%{user_id: head.id}) |> live(~p"/spars?mine=true")

    assert html =~ "Thursday spar"
  end

  test "anyone with an account sees Register, member or not; visitors do not",
       %{conn: conn, spar: spar} do
    stranger = user_fixture(%{node_user_id: 66})

    {:ok, view, _html} =
      conn |> init_test_session(%{user_id: stranger.id}) |> live(~p"/spars")

    assert has_element?(view, "#register-#{spar.uuid}")

    {:ok, view, _html} = live(conn, ~p"/spars")
    refute has_element?(view, "#register-#{spar.uuid}")
  end
end
