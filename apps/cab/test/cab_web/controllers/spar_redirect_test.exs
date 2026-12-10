defmodule CabWeb.SparRedirectTest do
  @moduledoc "Old addresses lead to the event's pages under /events."
  use CabWeb.ConnCase, async: true

  import Cab.Fixtures

  test "the spar page and the head's console moved, keeping the query", %{conn: conn} do
    club = club_fixture(user_fixture(%{node_user_id: 9}), %{engine_organisation_id: 3})
    event = event_fixture(club, engine_event_id: 11)

    page = get(conn, ~p"/c/#{club.uuid}/s/#{event.uuid}")
    assert page.status == 301
    assert redirected_to(page, 301) == "/events/#{event.uuid}"

    run = get(conn, ~p"/c/#{club.uuid}/owner/s/#{event.uuid}?stage=rooms")
    assert redirected_to(run, 301) == "/events/#{event.uuid}/run?stage=rooms"
  end

  test "the lists and everything under /spars moved to /events, keeping the query", %{conn: conn} do
    assert redirected_to(get(conn, "/spars?status=open"), 301) == "/events?status=open"
    assert redirected_to(get(conn, "/tournaments"), 301) == "/events"
    assert redirected_to(get(conn, "/spars/new?club=abc"), 301) == "/events/new?club=abc"
    assert redirected_to(get(conn, "/spars/some-uuid/you"), 301) == "/events/some-uuid/you"

    assert redirected_to(get(conn, "/spars/some-uuid/run?stage=rooms"), 301) ==
             "/events/some-uuid/run?stage=rooms"
  end

  test "a form posted to an old address is sent on as a post", %{conn: conn} do
    conn = post(conn, "/spars/some-uuid/run/start")
    assert conn.status == 308
    assert redirected_to(conn, 308) == "/events/some-uuid/run/start"
  end
end
