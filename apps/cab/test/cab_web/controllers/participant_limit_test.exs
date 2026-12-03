defmodule CabWeb.ParticipantLimitTest do
  @moduledoc """
  The participant limit on the pages: places left and "full" in the
  club page's registration section, the register action refused, the
  Club Spars table and the clubs directory, and the head's forms.
  """

  use CabWeb.ConnCase, async: true

  import Cab.Fixtures

  alias Cab.Repo
  alias Cab.Events.Event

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

  defp anon(conn), do: Plug.Conn.put_private(conn, :plug_skip_csrf_protection, true)

  defp ok(conn, data), do: Req.Test.json(conn, %{"status" => "success", "data" => data})

  # event 11 with `count` people signed up; a sign-up the test did not
  # expect fails it
  defp engine(count) do
    signups = for i <- 1..count//1, do: %{"id" => i, "display_name" => "P#{i}"}

    Req.Test.stub(Core.Engine, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/api/events/11"} -> ok(conn, %{"id" => 11, "status" => "scheduled"})
        {"GET", "/api/events/11/rounds"} -> ok(conn, [%{"id" => 21, "sequence" => 1}])
        {"GET", "/api/events/11/participants"} -> ok(conn, signups)
        {"GET", "/api/rounds/21/rooms"} -> ok(conn, [])
      end
    end)
  end

  defp guest(event),
    do: %{
      "event" => event.uuid,
      "name" => "Greta Guest",
      "answers" => %{"email" => "greta@example.com"}
    }

  describe "the club page" do
    test "shows the places left above the form", %{conn: conn, club: club} do
      event_fixture(club, max_participants: 10, signups_count: 7)
      engine(7)

      html = conn |> get(~p"/c/#{club.uuid}") |> html_response(200)

      assert html =~ "3 places left"
      assert html =~ ~s(id="guest-register-form")
    end

    test "no limit, no count", %{conn: conn, club: club} do
      event_fixture(club, signups_count: 7)
      engine(7)

      html = conn |> get(~p"/c/#{club.uuid}") |> html_response(200)

      refute html =~ "places left"
      assert html =~ "registration open"
    end

    test "a full event says so instead of the form", %{conn: conn, club: club} do
      member = user_fixture(%{node_user_id: 44})
      membership_fixture(member, club)
      event_fixture(club, max_participants: 2, signups_count: 2)
      engine(2)

      for conn <- [conn, log_in(conn, member)] do
        html = conn |> get(~p"/c/#{club.uuid}") |> html_response(200)

        assert html =~ "Registration is full."
        refute html =~ ~s(id="guest-register-form")
        refute html =~ ~s(id="register-form")
        # the Club Spars table
        assert html =~ "registration full"
        refute html =~ "registration open"
      end
    end

    test "the register action refuses past the limit", %{conn: conn, club: club} do
      # cab's record is behind: the engine's count, read under the lock, decides
      event = event_fixture(club, max_participants: 2, signups_count: 1)
      engine(2)

      conn = conn |> anon() |> post(~p"/c/#{club.uuid}/register", guest(event))

      assert redirected_to(conn) == "/c/#{club.uuid}"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Registration is full."
      assert Repo.all(Cab.Links.Link) == []
      assert Repo.get!(Event, event.id).signups_count == 2
    end
  end

  test "the spars list shows a full event; home, open for registration only, does not",
       %{conn: conn, club: club} do
    event_fixture(club, name: "Packed night", max_participants: 2, signups_count: 2)

    html = conn |> get(~p"/spars") |> html_response(200)
    assert html =~ "registration full"
    refute html =~ "#register"

    refute conn |> get(~p"/") |> html_response(200) =~ "Packed night"
  end

  describe "the head" do
    test "sets and clears the limit on the spar page", %{conn: conn, head: head, club: club} do
      event = event_fixture(club)
      engine(4)
      conn = log_in(conn, head)

      page = conn |> get(~p"/spars/#{event.uuid}/run") |> html_response(200)
      assert page =~ ~s(id="participant-limit-form")

      saved =
        post(conn, ~p"/c/#{club.uuid}/owner/sessions/#{event.uuid}/limit", %{
          "max_participants" => "12"
        })

      assert Phoenix.Flash.get(saved.assigns.flash, :info) == "Participant limit saved."
      assert %{max_participants: 12, signups_count: 4} = Repo.get!(Event, event.id)

      refused =
        post(conn, ~p"/c/#{club.uuid}/owner/sessions/#{event.uuid}/limit", %{
          "max_participants" => "0"
        })

      assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "whole number above zero"
      assert Repo.get!(Event, event.id).max_participants == 12

      post(conn, ~p"/c/#{club.uuid}/owner/sessions/#{event.uuid}/limit", %{
        "max_participants" => ""
      })

      assert Repo.get!(Event, event.id).max_participants == nil
    end

    test "the open-event form refuses a bad limit before the engine",
         %{conn: conn, head: head, club: club} do
      html = conn |> log_in(head) |> get(~p"/c/#{club.uuid}/owner") |> html_response(200)
      assert html =~ ~s(name="max_participants")

      conn =
        conn
        |> log_in(head)
        |> post(~p"/c/#{club.uuid}/owner/sessions", %{
          "name" => "Night",
          "max_participants" => "x"
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "whole number above zero"
      assert Repo.all(Event) == []
    end
  end
end
