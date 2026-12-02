defmodule CabWeb.SparRedirectTest do
  @moduledoc "The old club-scoped spar addresses lead to the spar's own pages."
  use CabWeb.ConnCase, async: true

  import Cab.Fixtures

  test "the spar page and the head's console moved, keeping the query", %{conn: conn} do
    club = club_fixture(user_fixture(%{node_user_id: 9}), %{engine_organisation_id: 3})
    session = session_fixture(club, engine_event_id: 11)

    page = get(conn, ~p"/c/#{club.uuid}/s/#{session.uuid}")
    assert page.status == 301
    assert redirected_to(page, 301) == "/spars/#{session.uuid}"

    run = get(conn, ~p"/c/#{club.uuid}/owner/s/#{session.uuid}?stage=rooms")
    assert redirected_to(run, 301) == "/spars/#{session.uuid}/run?stage=rooms"
  end
end
