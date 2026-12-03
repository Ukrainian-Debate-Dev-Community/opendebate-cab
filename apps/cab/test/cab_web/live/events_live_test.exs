defmodule CabWeb.EventsLiveTest do
  @moduledoc """
  /spars and /tournaments: every event of the kind the viewer may see,
  across clubs, in Live now, Coming up and Past; filtered by club,
  format and the person's own in the URL; anyone with an account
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

  test "/spars: live, coming up and past, spars only, members-only clubs hidden", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/spars")

    assert has_element?(view, "#events-running", "Live night")
    assert has_element?(view, "#events-coming", "Thursday spar")
    assert has_element?(view, "#events-coming", "Aussie night")
    assert has_element?(view, "#events-past", "Old night")
    refute html =~ "Winter Cup"
    refute html =~ "Members night"
    assert has_element?(view, ~s(#sidenav a[href="/spars"]))
    assert has_element?(view, ~s(#sidenav a[href="/tournaments"]))
  end

  test "/tournaments shows tournaments only", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/tournaments")
    assert has_element?(view, "#events-coming", "Winter Cup")
    refute html =~ "Thursday spar"
    refute html =~ ~s(id="events-running")
  end

  test "filters by club and format, kept in the URL", %{conn: conn, other: other} do
    {:ok, view, _html} = live(conn, ~p"/spars")

    view |> element("#events-filter") |> render_change(%{"club" => other.uuid, "format" => ""})
    assert_patch(view, "/spars?club=#{other.uuid}")
    assert has_element?(view, "#events-coming", "Aussie night")
    refute has_element?(view, "#events-coming", "Thursday spar")

    {:ok, view, _html} = live(conn, ~p"/spars?format=aus")
    assert has_element?(view, "#events-coming", "Aussie night")
    refute has_element?(view, "#events-coming", "Thursday spar")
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
