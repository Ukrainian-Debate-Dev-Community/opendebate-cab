defmodule CabWeb.EightPagesTest do
  @moduledoc """
  The core pages: P1 /signin, the spar page's stage variants and
  the club standings (rule-0 passthrough). The shell, /account,
  /admin and the global standings live in shell_pages_test; the
  owner surfaces in html_trees_test.
  """

  use CabWeb.ConnCase, async: true

  import Cab.Fixtures
  import Phoenix.LiveViewTest, only: [live: 2]

  defp log_in(conn, user) do
    conn
    |> init_test_session(%{user_id: user.id})
    |> Plug.Conn.put_private(:plug_skip_csrf_protection, true)
  end

  defp stub(fun) do
    Cab.EngineStub.stub(fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      params = if body == "", do: %{}, else: Jason.decode!(body)
      fun.(conn, params)
    end)
  end

  defp ok(conn, data), do: Req.Test.json(conn, %{"status" => "success", "data" => data})

  defp stub_stage(signups, rooms \\ [], event_status \\ "scheduled") do
    stub(fn conn, _params ->
      case conn.request_path do
        "/api/events/organisation/3" ->
          ok(conn, [%{"id" => 11, "name" => "Walk night", "status" => event_status}])

        "/api/events/11" ->
          ok(conn, %{"id" => 11, "name" => "Walk night", "status" => event_status})

        "/api/events/11/rounds" ->
          ok(conn, [%{"id" => 21, "sequence" => 1}])

        "/api/events/11/participants" ->
          ok(conn, signups)

        "/api/rounds/21/rooms" ->
          ok(conn, rooms)
      end
    end)
  end

  defp room(status, chair_user_id) do
    %{
      "id" => 71,
      "status" => status,
      "Motion" => %{"motion_text" => "THW show the draw"},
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
            "rank" => if(status in ["confirmed", "completed"], do: position),
            "Team" => %{"name" => "Team #{position}"},
            "RoomSpeakers" =>
              for n <- [1, 2] do
                %{
                  "id" => 200 + position * 2 - 2 + n,
                  "EventParticipant" => %{
                    "id" => 300 + position * 2 - 2 + n,
                    "display_name" => "Speaker #{position}.#{n}"
                  }
                }
              end
          }
        end
    }
  end

  # ---------------------------------------------------------------
  # P1 /signin
  # ---------------------------------------------------------------

  describe "P1 /signin" do
    test "renders the split page with the provider buttons", %{conn: conn} do
      html = conn |> get(~p"/signin") |> html_response(200)

      # the split page: brand side + the no-passwords card
      assert html =~ ~s(class="auth")
      assert html =~ ~r{<div class="brand-top">cab<span[^>]*class="beta-tag">beta</span></div>}
      assert html =~ "We don&#39;t use passwords"

      # GitHub and Google both live, guest note present
      assert html =~ ~s(id="signin-github")
      assert html =~ ~s(href="/auth/github")
      assert html =~ "Continue with GitHub"
      assert html =~ ~s(id="signin-google")
      assert html =~ ~s(href="/auth/google")
      assert html =~ "Continue with Google"
      assert html =~ "no account needed"
    end

    test "a signed-in user is sent home", %{conn: conn} do
      user = user_fixture()
      assert conn |> log_in(user) |> get(~p"/signin") |> redirected_to() == "/"
    end

    test "the owner tree's anonymous auth wall lands here", %{conn: conn} do
      club = club_fixture(user_fixture())
      assert conn |> get(~p"/c/#{club.uuid}/owner") |> redirected_to() == "/signin"
    end
  end

  # ---------------------------------------------------------------
  # P6 /c/:club/s/:event - stage variants
  # ---------------------------------------------------------------

  describe "P6 stage variants" do
    setup %{conn: conn} do
      head = user_fixture(%{node_user_id: 19})
      club = club_fixture(head, %{engine_organisation_id: 3})
      event = event_fixture(club, engine_event_id: 11)
      %{conn: conn, head: head, club: club, event: event}
    end

    test "signup: who's registered, public", %{conn: conn, club: _club, event: event} do
      stub_stage([
        %{"id" => 41, "user_id" => 144, "role" => "speaker", "display_name" => "Anna K"}
      ])

      html = conn |> get(~p"/events/#{event.uuid}") |> html_response(200)

      # the stage is written out as words in the crumb - no pill
      assert html =~ "registration open"
      refute html =~ "class=\"stage"
      assert html =~ ~s(id="event-signups")
      assert html =~ "Anna K"
      refute html =~ ~s(id="event-rooms")
    end

    test "running: rooms with side-colored cells and status words, my row tinted, judge sees you",
         %{conn: conn, club: _club, event: event} do
      viewer = user_fixture(%{node_user_id: 144})

      stub_stage(
        [
          %{"id" => 301, "user_id" => 144, "role" => "speaker", "display_name" => "Me"},
          %{"id" => 90, "user_id" => 199, "role" => "adjudicator", "display_name" => "Petro"}
        ],
        [room("judging", 199)]
      )

      html =
        conn
        |> log_in(viewer)
        |> get(~p"/events/#{event.uuid}")
        |> html_response(200)

      assert html =~ "running"
      assert html =~ ~s(id="event-rooms")
      # the room row carries its status in words
      assert html =~ "motion set"
      assert html =~ "waiting for the ballot"
      for side <- ~w(s-og s-oo s-cg s-co), do: assert(html =~ side)
      # the viewer speaks in R71 (participant 301) -> the row is tinted
      assert html =~ ~s(class="me")
      # the chair resolves to their display name for non-judges
      assert html =~ "Petro"

      # the judge's own view: <b>you</b>; the ballot is on My page
      judge = user_fixture(%{node_user_id: 199})

      judge_html =
        conn
        |> log_in(judge)
        |> get(~p"/events/#{event.uuid}")
        |> html_response(200)

      assert judge_html =~ ">you</b>"
      refute judge_html =~ "Fill ballot"
      refute judge_html =~ "/rooms/71/ballot"
      assert judge_html =~ ~s(href="/events/#{event.uuid}/you")
      assert judge_html =~ "Your seat, the motion, the ballot and feedback are under"
    end

    test "done: results, ranks, winner", %{conn: conn, club: _club, event: event} do
      stub_stage([], [room("confirmed", 199)], "completed")

      html = conn |> get(~p"/events/#{event.uuid}") |> html_response(200)

      assert html =~ "finished"
      # the winners are the people who played; team names stay internal
      assert html =~ "Winner: <b>Speaker 1.1 &amp; Speaker 1.2</b>"
      refute html =~ "Team 2"
      assert html =~ "THW show the draw"
      # place order, the winning side's row in bold; points per speaker
      assert html =~ "1st"
      assert html =~ "2nd"
      assert html =~ "4th"
      assert html =~ ~s(class="win")
      refute html =~ ">won<"
      # the results share like a room: picture and text, kind "results"
      assert html =~ ~s(phx-hook="ShareCard")

      [json] =
        Regex.run(~r/id="results-card-[^"]+"[^>]*data-card="([^"]*)"/, html,
          capture: :all_but_first
        )

      card = json |> String.replace("&quot;", "\"") |> Jason.decode!()
      assert card["kind"] == "results"

      assert [%{"rows" => [%{"place" => "1st", "winner" => true, "team_points" => 3} | _]}] =
               card["rooms"]

      # team points by the engine's rule (N - rank): 3/2/1/0
      assert html =~ "Speaker points"
      assert html =~ "Team points"
    end

    test "an unknown event is 404", %{conn: conn} do
      assert_error_sent 404, fn -> get(conn, ~p"/events/#{Ecto.UUID.generate()}") end
      assert_error_sent 404, fn -> get(conn, ~p"/events/not-a-uuid") end
    end
  end

  # ---------------------------------------------------------------
  # /standings?club= - one club's standings, rule-0 passthrough
  # ---------------------------------------------------------------

  defp stub_calculated do
    stub(fn conn, _params ->
      case conn.request_path do
        "/api/events/organisation/3" ->
          ok(conn, [%{"id" => 11, "name" => "Walk night", "status" => "completed"}])

        "/api/events/11" ->
          ok(conn, %{"id" => 11, "name" => "Walk night", "status" => "completed"})

        "/api/events/11/standings/calculated/teams" ->
          ok(conn, [%{"id" => 1, "name" => "Anna & Bohdan", "total_points" => 3}])

        "/api/events/11/standings/calculated/speakers" ->
          ok(conn, [
            %{
              "id" => 7,
              "name" => "Anna Kovalenko",
              "total_points" => 233,
              "average_score" => 77.67,
              "speeches" => 3
            }
          ])

        "/api/events/11/stats/adjudicators" ->
          ok(conn, [
            %{"id" => 90, "name" => "Petro", "rooms_adjudicated" => 2, "avg_feedback" => 8.5}
          ])

        # the club tabs for speakers and adjudicators: every finished
        # event at once, the engine's organisation figures
        "/api/organisations/3/standings/speakers" ->
          ok(conn, [
            %{
              "user_id" => 70,
              "name" => "Anna Kovalenko",
              "total_points" => 233,
              "average_score" => 77.67,
              "speeches" => 3
            }
          ])

        "/api/organisations/3/stats/adjudicators" ->
          ok(conn, [
            %{
              "user_id" => 90,
              "name" => "Petro",
              "rooms_adjudicated" => 2,
              "feedback_count" => 4,
              "avg_feedback" => 8.5
            }
          ])

        # the scope card's archive selector peeks at winners
        "/api/events/11/rounds" ->
          ok(conn, [%{"id" => 21, "sequence" => 1}])

        "/api/rounds/21/rooms" ->
          ok(conn, [])
      end
    end)
  end

  describe "club standings" do
    setup %{conn: conn} do
      head = user_fixture(%{node_user_id: 19})
      club = club_fixture(head, %{engine_organisation_id: 3})

      event =
        event_fixture(club,
          engine_event_id: 11,
          name: "Walk night",
          finished_at: ~U[2026-10-01 20:00:00Z]
        )

      %{conn: conn, club: club, event: event}
    end

    test "teams/speakers tabs show the engine calculated standings verbatim - no cab math",
         %{conn: conn, club: club} do
      stub_calculated()

      html = conn |> get(~p"/standings/speakers?club=#{club.uuid}") |> html_response(200)

      # three tabs at club scope - Clubs is global-only
      assert html =~ ~s(id="standings-tabs")

      for tab <- ~w(teams speakers adjudicators) do
        assert html =~ ~s(href="/standings/#{tab}?club=#{club.uuid}")
      end

      refute html =~ ~s(href="/standings/clubs?club=#{club.uuid}")

      # engine output verbatim: name, raw total, average and speeches
      assert html =~ ~s(id="standings-speakers")
      assert html =~ "Anna Kovalenko"
      assert html =~ ~r/>\s*233\s*</
      assert html =~ "77.67"
      assert html =~ ~r/>\s*3\s*</
      assert html =~ "Total points"
      assert html =~ "Avg points"
      # every finished event at once, no event stepper
      assert html =~ "All finished events of"
      refute html =~ ~s(class="stepper")

      # NO wins/winrate/played strings anywhere on standings pages
      refute html =~ "wins"
      refute html =~ "Wins"
      refute html =~ "winrate"
      refute html =~ "Win rate"
      refute html =~ "win_rate"
      refute html =~ "played"
      refute html =~ "Played"

      teams = conn |> get(~p"/standings/teams?club=#{club.uuid}") |> html_response(200)
      assert teams =~ "Anna &amp; Bohdan"
      assert teams =~ ~r/>\s*3\s*</

      # the club is picked live, the tabs keep it, All clubs drops it
      {:ok, view, _html} = live(conn, ~p"/standings/speakers")

      view
      |> Phoenix.LiveViewTest.element("#standings-filters")
      |> Phoenix.LiveViewTest.render_change(%{"club" => club.uuid})

      Phoenix.LiveViewTest.assert_patch(view, "/standings/speakers?club=#{club.uuid}")

      assert Phoenix.LiveViewTest.has_element?(
               view,
               ~s(#standings-tabs a[href="/standings/teams?club=#{club.uuid}"])
             )

      view
      |> Phoenix.LiveViewTest.element("#standings-filters")
      |> Phoenix.LiveViewTest.render_change(%{"club" => ""})

      Phoenix.LiveViewTest.assert_patch(view, "/standings/speakers")

      # the club's old standings address lands on the teams tab, club chosen
      assert conn |> get(~p"/c/#{club.uuid}/standings") |> redirected_to(301) ==
               "/standings/teams?club=#{club.uuid}"
    end

    test "judges tab is the engine's judge stats verbatim; clubs tab is global-only",
         %{conn: conn, club: club} do
      stub_calculated()

      judges = conn |> get(~p"/standings/adjudicators?club=#{club.uuid}") |> html_response(200)
      assert judges =~ ~s(id="standings-adjudicators")
      assert judges =~ "Petro"
      assert judges =~ "Rooms adjudicated"
      assert judges =~ "Avg feedback"
      assert judges =~ "8.5"
      assert judges =~ "Feedback"
      assert judges =~ ~r/>\s*4\s*</

      assert conn |> get(~p"/standings/clubs?club=#{club.uuid}") |> redirected_to() ==
               "/standings/teams?club=#{club.uuid}"
    end

    test "teams step through the finished events; other tabs do not",
         %{conn: conn, club: club, event: first_event} do
      # a second, newer finished event - the default scope lands on it
      _newer =
        event_fixture(club,
          engine_event_id: 10,
          name: "Newer night",
          finished_at: ~U[2026-10-08 20:00:00Z]
        )

      stub(fn conn, _params ->
        case conn.request_path do
          "/api/events/organisation/3" ->
            ok(conn, [
              %{"id" => 11, "name" => "Walk night", "status" => "completed"},
              %{"id" => 10, "name" => "Newer night", "status" => "completed"}
            ])

          "/api/events/11" ->
            ok(conn, %{"id" => 11, "name" => "Walk night", "status" => "completed"})

          "/api/events/10" ->
            ok(conn, %{"id" => 10, "name" => "Newer night", "status" => "completed"})

          "/api/events/10/standings/calculated/teams" ->
            ok(conn, [%{"id" => 8, "name" => "Newer Winner", "total_points" => 3}])

          "/api/events/11/standings/calculated/teams" ->
            ok(conn, [%{"id" => 7, "name" => "Anna Kovalenko", "total_points" => 2}])

          "/api/organisations/3/standings/speakers" ->
            ok(conn, [])

          "/api/events/10/standings/calculated/speakers" ->
            ok(conn, [%{"id" => 8, "name" => "Newer Winner", "total_points" => 99.0}])

          "/api/events/11/standings/calculated/speakers" ->
            ok(conn, [
              %{
                "id" => 7,
                "name" => "Anna Kovalenko",
                "total_points" => 233,
                "average_score" => 77.67,
                "speeches" => 3
              }
            ])

          "/api/events/" <> _rounds ->
            ok(conn, [%{"id" => 21, "sequence" => 1}])

          "/api/rounds/21/rooms" ->
            ok(conn, [])
        end
      end)

      # default: the latest finished; the stepper's < steps to the earlier
      # one, its > is off (nothing later)
      html = conn |> get(~p"/standings/teams?club=#{club.uuid}") |> html_response(200)
      assert html =~ "Newer Winner"
      assert html =~ ~s(class="stepper")
      assert html =~ ~s(href="/standings/teams?club=#{club.uuid}&amp;event=#{first_event.uuid}")
      assert html =~ ~r/<span[^>]*class="off"/

      # the selector shows exactly that event's engine rows
      old_html =
        conn
        |> get(~p"/standings/teams?club=#{club.uuid}&event=#{first_event.uuid}")
        |> html_response(200)

      assert old_html =~ "Anna Kovalenko"
      assert old_html =~ "Walk night"
      refute old_html =~ "Newer Winner"
      # from the earlier one, > steps back to the latest
      assert old_html =~
               ~r/<a[^>]*href="\/standings\/teams\?club=#{club.uuid}&amp;event=[^"]+"[^>]*aria-label="Later event"/

      # only teams go event by event
      speakers = conn |> get(~p"/standings/speakers?club=#{club.uuid}") |> html_response(200)
      refute speakers =~ ~s(class="stepper")
    end

    test "no finished event shows the empty notice; engine trouble degrades to empty rows",
         %{conn: conn, club: club} do
      fresh = club_fixture(user_fixture(%{node_user_id: 29}), %{engine_organisation_id: 5})
      _open = event_fixture(fresh, engine_event_id: 50)

      html = conn |> get(~p"/standings/teams?club=#{fresh.uuid}") |> html_response(200)
      assert html =~ "No finished event yet."

      stub(fn conn, _params -> Plug.Conn.send_resp(conn, 500, "boom") end)

      html = conn |> get(~p"/standings/teams?club=#{club.uuid}") |> html_response(200)
      assert html =~ "No results for this event yet."
    end

    test "an unknown tab is 404", %{conn: conn, club: club} do
      assert_error_sent 404, fn -> get(conn, "/standings/wins?club=#{club.uuid}") end
    end
  end
end
