defmodule CabWeb.HomeLiveTest do
  @moduledoc """
  The home page, where people live: Open events - the events open for
  registration the viewer may see, all, spars or tournaments - each with
  their part and one action; My page keeps only the person's record.
  """
  use CabWeb.ConnCase, async: false

  import Cab.Fixtures
  import Phoenix.LiveViewTest

  setup do
    head = user_fixture(%{node_user_id: 9})
    club = club_fixture(head, %{name: "Open Club", engine_organisation_id: 3})

    private =
      club_fixture(head, %{name: "Closed Club", is_private: true, engine_organisation_id: 4})

    spar = event_fixture(club, name: "Thursday spar", engine_event_id: 11)
    cup = event_fixture(club, name: "Winter Cup", kind: "tournament", engine_event_id: 12)
    hidden = event_fixture(private, name: "Members night", engine_event_id: 13)

    done =
      event_fixture(club,
        name: "Old night",
        started_at: ~U[2026-11-01 18:00:00Z],
        finished_at: ~U[2026-11-01 21:00:00Z],
        engine_event_id: 14
      )

    # an engine with nobody signed up and no rooms
    Req.Test.stub(Core.Engine, fn conn ->
      data =
        case conn.request_path do
          "/api/users/schedule" -> %{"as_adjudicator" => [], "as_player" => []}
          "/api/users/history" -> %{"as_adjudicator" => [], "as_player" => []}
          "/api/users/" <> _stats -> nil
          "/api/events/" <> rest -> if String.ends_with?(rest, "/rounds"), do: [], else: []
          _other -> []
        end

      Req.Test.json(conn, %{"status" => "success", "data" => data})
    end)

    %{head: head, club: club, spar: spar, cup: cup, hidden: hidden, done: done}
  end

  test "visitors see the welcome and the open events; the filter shows spars or tournaments",
       %{conn: conn, spar: spar, cup: cup} do
    {:ok, view, html} = live(conn, ~p"/")

    assert html =~ ~s(id="welcome")
    assert has_element?(view, "#home-events", "Thursday spar")
    assert has_element?(view, "#home-events", "Winter Cup")
    assert has_element?(view, ~s(#home-show a.on[href="/"]))
    # finished events and members-only clubs stay off it
    refute html =~ "Old night"
    refute html =~ "Members night"
    assert html =~ ~s(href="/spars/#{spar.uuid}")
    assert html =~ ~s(href="/spars/#{cup.uuid}")

    assert has_element?(view, ~s(#home-show a[href="/?show=tournaments"]))

    {:ok, view, _html} = live(conn, ~p"/?show=tournaments")
    assert has_element?(view, ~s(#home-show a.on[href="/?show=tournaments"]))
    assert has_element?(view, "#home-events", "Winter Cup")
    refute has_element?(view, "#home-events", "Thursday spar")
    assert has_element?(view, ~s(#home-events a[href="/tournaments"]))

    {:ok, view, _html} = live(conn, ~p"/?show=spars")
    assert has_element?(view, "#home-events", "Thursday spar")
    refute has_element?(view, "#home-events", "Winter Cup")
  end

  test "only events open for registration show", %{conn: conn, club: club} do
    event_fixture(club,
      name: "Closed night",
      signups_closed_at: DateTime.utc_now(:second),
      engine_event_id: 15
    )

    event_fixture(club,
      name: "Live night",
      started_at: DateTime.utc_now(:second),
      engine_event_id: 16
    )

    {:ok, _view, html} = live(conn, ~p"/")
    assert html =~ "Thursday spar"
    refute html =~ "Closed night"
    refute html =~ "Live night"
  end

  test "a member sees Register; the head sees Run and that they run it",
       %{conn: conn, head: head, club: club, spar: spar} do
    member = user_fixture(%{node_user_id: 55})
    membership_fixture(member, club)

    {:ok, view, _html} = conn |> init_test_session(%{user_id: member.id}) |> live(~p"/")
    assert has_element?(view, "#register-#{spar.uuid}")

    {:ok, view, html} = conn |> init_test_session(%{user_id: head.id}) |> live(~p"/")
    assert html =~ "you run it"
    assert has_element?(view, ~s(#home-events a[href="/spars/#{spar.uuid}/run"]))
    # the head's members-only club shows on their home
    assert html =~ "Members night"
    refute html =~ ~s(id="welcome")
  end

  test "My page is the person's record: no Now, no registration, no invitations",
       %{conn: conn} do
    person = user_fixture(%{node_user_id: 77})
    {:ok, _view, html} = conn |> init_test_session(%{user_id: person.id}) |> live(~p"/me")

    assert html =~ ~s(href="/account")
    refute html =~ ~s(id="home-now")
    refute html =~ ~s(id="home-events")
    refute html =~ ~s(phx-click="open_register")
  end
end
