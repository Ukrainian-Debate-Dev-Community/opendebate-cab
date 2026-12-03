defmodule CabWeb.MeLiveTest do
  @moduledoc """
  My page is the participant's hub: where they sit now in a running
  event - the draw, their side and role, the motion and its prep -
  and, as the room's chair, the motion published right there.
  """
  # the engine stub answers the live process too
  use CabWeb.ConnCase, async: false

  import Cab.Fixtures
  import Phoenix.LiveViewTest

  setup do
    Req.Test.set_req_test_to_shared()
    on_exit(fn -> Req.Test.set_req_test_to_private() end)
    :ok
  end

  defp ok(conn, data), do: Req.Test.json(conn, %{"status" => "success", "data" => data})

  defp speaker(id, participant, name, user_id \\ nil),
    do: %{
      "id" => id,
      "EventParticipant" => %{"id" => participant, "display_name" => name, "user_id" => user_id}
    }

  # an Australs room: Anna (node user 55) speaks second for Opp; the
  # chair is node user 66
  defp room(motion, status \\ "pending") do
    %{
      "id" => 71,
      "status" => status,
      "Motion" => motion,
      "prep_until" => motion && "2026-10-09T18:15:00Z",
      "RoomAdjudicators" => [
        %{
          "role" => "chair",
          "EventParticipant" => %{"id" => 90, "display_name" => "Judy", "user_id" => 66}
        }
      ],
      "RoomTeams" => [
        %{
          "id" => 101,
          "position" => 1,
          "Team" => %{"id" => 1001},
          "RoomSpeakers" => [
            speaker(1, 11, "Gov One"),
            speaker(2, 12, "Gov Two"),
            speaker(3, 13, "Gov Three")
          ]
        },
        %{
          "id" => 102,
          "position" => 2,
          "Team" => %{"id" => 1002},
          # the engine lists slots in no set order; the ids give it
          "RoomSpeakers" => [
            speaker(6, 23, "Opp Three"),
            speaker(4, 21, "Opp One"),
            speaker(5, 22, "Anna")
          ]
        }
      ]
    }
  end

  defp stub_engine(test_pid, motion \\ nil) do
    {:ok, agent} = Agent.start_link(fn -> motion end)

    Req.Test.stub(Core.Engine, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/api/users/schedule"} ->
          ok(conn, %{"as_adjudicator" => [%{"id" => 11}], "as_player" => [%{"id" => 11}]})

        {"GET", "/api/users/history"} ->
          ok(conn, %{"as_adjudicator" => [], "as_player" => []})

        {"GET", "/api/users/" <> _stats} ->
          ok(conn, nil)

        {"GET", "/api/events/11"} ->
          ok(conn, %{"id" => 11, "name" => "Thursday", "status" => "in_progress"})

        {"GET", "/api/events/11/rounds"} ->
          ok(conn, [%{"id" => 21, "sequence" => 1}])

        {"GET", "/api/events/11/participants"} ->
          # the rooms read names speakers without their accounts: the
          # sign-ups say who is who
          ok(conn, [
            %{"id" => 90, "display_name" => "Judy", "user_id" => 66},
            %{"id" => 22, "display_name" => "Anna", "user_id" => 55}
          ])

        {"GET", "/api/rounds/21/rooms"} ->
          ok(conn, [room(Agent.get(agent, & &1))])

        {"POST", "/api/rooms/71/motion"} ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          params = Jason.decode!(body)
          Agent.update(agent, fn _ -> params end)
          send(test_pid, {:motion, params})
          ok(conn, %{"id" => 5})

        {"PATCH", "/api/rooms/71/prep"} ->
          send(test_pid, :prep)
          ok(conn, %{"id" => 71})

        {"POST", "/api/rooms/71/scores"} ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          send(test_pid, {:scores, Jason.decode!(body)})
          Req.Test.json(conn, %{"status" => "success", "message" => "ok"})

        {"PATCH", "/api/rooms/71/confirm"} ->
          send(test_pid, :confirmed)
          Req.Test.json(conn, %{"status" => "success", "message" => "ok"})
      end
    end)
  end

  # the ballot is in: Anna's team may send feedback on Judy
  defp stub_feedback_engine(test_pid) do
    {:ok, sent} = Agent.start_link(fn -> [] end)

    Req.Test.stub(Core.Engine, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/api/users/schedule"} ->
          ok(conn, %{"as_adjudicator" => [], "as_player" => [%{"id" => 11}]})

        {"GET", "/api/users/history"} ->
          ok(conn, %{"as_adjudicator" => [], "as_player" => []})

        {"GET", "/api/users/" <> _stats} ->
          ok(conn, nil)

        {"GET", "/api/events/11"} ->
          ok(conn, %{"id" => 11, "name" => "Thursday", "status" => "in_progress"})

        {"GET", "/api/events/11/rounds"} ->
          ok(conn, [%{"id" => 21, "sequence" => 1}])

        {"GET", "/api/events/11/participants"} ->
          ok(conn, [
            %{"id" => 90, "display_name" => "Judy", "user_id" => 66},
            %{"id" => 22, "display_name" => "Anna", "user_id" => 55}
          ])

        {"GET", "/api/rounds/21/rooms"} ->
          ok(conn, [room(%{"motion_text" => "THW ban homework"}, "completed")])

        {"GET", "/api/events/11/feedback-questions"} ->
          ok(conn, [%{"key" => "accuracy"}, %{"key" => "reasoning"}])

        {"GET", "/api/events/11/feedback"} ->
          ok(conn, Agent.get(sent, & &1))

        {"POST", "/api/rooms/71/feedback"} ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          params = Jason.decode!(body)
          send(test_pid, {:feedback, params})

          record = %{
            "id" => 1,
            "room_id" => 71,
            "adjudicator_id" => params["adjudicator_id"],
            "issuer_team_id" => params["issuer_team_id"],
            "comment" => params["comment"],
            "answers" => params["answers"]
          }

          Agent.update(sent, &[record | &1])
          ok(conn, record)
      end
    end)
  end

  defp running_event(club),
    do:
      event_fixture(club,
        engine_event_id: 11,
        format: "aus",
        name: "Thursday",
        started_at: ~U[2026-10-09 18:00:00Z]
      )

  test "a speaker sees their room, side and role, the motion once it is out (the spar's You)", %{
    conn: conn
  } do
    head = user_fixture(%{node_user_id: 9})
    club = club_fixture(head, %{engine_organisation_id: 3})
    event = running_event(club)
    anna = user_fixture(%{node_user_id: 55})
    stub_engine(self(), %{"motion_text" => "THW ban homework"})

    {:ok, _view, html} =
      conn |> init_test_session(%{user_id: anna.id}) |> live(~p"/spars/#{event.uuid}/you")

    assert html =~ "Now: R"
    assert html =~ "You speak for Opp: DLO."
    assert html =~ "your team"
    assert html =~ "Judy"
    assert html =~ "THW ban homework"
    assert html =~ ~s(phx-hook="PrepClock")
    # only the chair gets the form
    refute html =~ ~s(phx-submit="publish_motion")
    # the tab: nothing owed, the seat and the motion are news
    assert tab_dot(html) =~ ~s(data-due="false")
    assert tab_dot(html) =~ ~r/data-news="seat-[\w-]+-71 motion-71-\d+"/
  end

  test "the chair publishes the motion on the spar's You; prep starts", %{conn: conn} do
    head = user_fixture(%{node_user_id: 9})
    club = club_fixture(head, %{engine_organisation_id: 3})
    event = running_event(club)
    judy = user_fixture(%{node_user_id: 66})
    stub_engine(self())

    {:ok, view, html} =
      conn |> init_test_session(%{user_id: judy.id}) |> live(~p"/spars/#{event.uuid}/you")

    assert html =~ "You adjudicate this room."
    assert html =~ "Publish motion"
    # the tab dots until the ballot is in; the chair's own motion is no news
    assert tab_dot(html) =~ ~s(data-due="true")

    html =
      view
      |> form("#now-motion-71", %{motion_text: "THW ban homework", keyword: "school"})
      |> render_submit()

    assert_received {:motion, %{"motion_text" => "THW ban homework", "keyword" => "school"}}
    assert_received :prep
    assert html =~ "Motion published."
    assert html =~ "Update motion"
    assert tab_dot(html) =~ ~s(data-due="true")
    refute tab_dot(html) =~ "motion-71"
  end

  test "the chair fills the ballot on the spar's You; a tie comes back with the scores kept", %{
    conn: conn
  } do
    head = user_fixture(%{node_user_id: 9})
    club = club_fixture(head, %{engine_organisation_id: 3})
    event = running_event(club)
    judy = user_fixture(%{node_user_id: 66})
    stub_engine(self(), %{"motion_text" => "THW ban homework"})

    {:ok, view, html} =
      conn |> init_test_session(%{user_id: judy.id}) |> live(~p"/spars/#{event.uuid}/you")

    assert html =~ ~s(id="now-ballot-71")
    # the motion is out: its form folds into "Edit motion", the ballot leads
    assert html =~ "Edit motion"
    refute html =~ ~r/<details[^>]*id="now-motion-edit-71"[^>]*open/
    assert html =~ "Enter all 6 scores"

    ballot = fn gov, opp ->
      %{
        "gov" => %{
          "PM" => %{"speaker" => "11", "score" => gov},
          "DPM" => %{"speaker" => "12", "score" => gov},
          "GW" => %{"speaker" => "13", "score" => gov}
        },
        "opp" => %{
          "LO" => %{"speaker" => "21", "score" => opp},
          "DLO" => %{"speaker" => "22", "score" => opp},
          "OW" => %{"speaker" => "23", "score" => opp}
        }
      }
    end

    # tied totals: refused, the typed scores stay
    html = view |> form("#now-ballot-71", %{ballot: ballot.("75", "75")}) |> render_submit()
    assert html =~ "Teams can&#39;t tie"
    assert html =~ ~s(value="75")
    refute_received {:scores, _}

    view |> form("#now-ballot-71", %{ballot: ballot.("74", "76")}) |> render_submit()

    assert_received {:scores, %{"teamRankings" => rankings, "speakerScores" => scores}}
    assert [%{"rank" => 1, "room_team_id" => 102}, %{"rank" => 2}] = rankings
    assert length(scores) == 6
    assert_received :confirmed
  end

  test "a member registers on the home page, answering the club's question, then cancels",
       %{conn: conn} do
    head = user_fixture(%{node_user_id: 9})
    club = club_fixture(head, %{engine_organisation_id: 3})

    club =
      form_fields_fixture(club, [
        %{"label" => "University", "type" => "text", "required" => "yes", "scope" => "members"}
      ])

    uni = field_id(club, "University")
    anna = user_fixture(%{node_user_id: 55})
    membership_fixture(anna, club)
    event = event_fixture(club, engine_event_id: 12, name: "Friday")
    test_pid = self()
    {:ok, signed} = Agent.start_link(fn -> [] end)

    Req.Test.stub(Core.Engine, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/api/users/schedule"} ->
          played = if Agent.get(signed, & &1) == [], do: [], else: [%{"id" => 12}]
          ok(conn, %{"as_adjudicator" => [], "as_player" => played})

        {"GET", "/api/users/history"} ->
          ok(conn, %{"as_adjudicator" => [], "as_player" => []})

        {"GET", "/api/users/" <> _stats} ->
          ok(conn, nil)

        {"GET", "/api/events/12"} ->
          ok(conn, %{"id" => 12, "name" => "Friday", "status" => "scheduled"})

        {"GET", "/api/events/12/rounds"} ->
          ok(conn, [%{"id" => 22, "sequence" => 1}])

        {"GET", "/api/events/12/participants"} ->
          ok(conn, Agent.get(signed, & &1))

        {"GET", "/api/rounds/22/rooms"} ->
          ok(conn, [])

        {"POST", "/api/events/12/participants"} ->
          participant = %{
            "id" => 41,
            "user_id" => 55,
            "display_name" => "Anna",
            "role" => "speaker"
          }

          Agent.update(signed, fn _ -> [participant] end)
          send(test_pid, :signed_up)
          ok(conn, participant)

        {"PUT", "/api/events/12/participants/41"} ->
          ok(conn, %{"id" => 41})

        {"DELETE", "/api/events/12/participants/41"} ->
          Agent.update(signed, fn _ -> [] end)
          send(test_pid, :cancelled)
          ok(conn, %{})
      end
    end)

    {:ok, view, html} = conn |> init_test_session(%{user_id: anna.id}) |> live(~p"/")
    assert html =~ ~s(id="home-events")
    assert html =~ "Friday"

    # the club asks its members a question: the form opens inline
    html = view |> element(~s(button[phx-click="open_register"])) |> render_click()
    assert html =~ ~s(id="home-register-form")
    assert html =~ "University"
    refute_received :signed_up

    # an answer left empty is refused there, nothing signed up
    html = view |> form("#home-register-form", %{answers: %{uni => ""}}) |> render_submit()
    assert html =~ ~s(id="home-register-form")
    refute_received :signed_up

    html = view |> form("#home-register-form", %{answers: %{uni => "KPI"}}) |> render_submit()
    assert_received :signed_up
    assert html =~ "You are registered."
    assert html =~ "you are registered"
    refute html =~ "checked in"

    # the head checks her in on the night: home says so, live
    Agent.update(signed, fn [participant] -> [Map.put(participant, "checked_in", true)] end)
    Cab.Events.broadcast(event)
    assert render(view) =~ "checked in"

    view |> element(~s(button[phx-click="cancel_registration"])) |> render_click()
    assert_received :cancelled
    assert render(view) =~ "Registration cancelled."
    assert Cab.Events.get_by_uuid(event.uuid)
  end

  test "a speaker sends feedback on the spar's You once the ballot is in; a refused one keeps the text",
       %{conn: conn} do
    head = user_fixture(%{node_user_id: 9})
    club = club_fixture(head, %{engine_organisation_id: 3})
    event = running_event(club)
    anna = user_fixture(%{node_user_id: 55})
    stub_feedback_engine(self())

    {:ok, view, html} =
      conn |> init_test_session(%{user_id: anna.id}) |> live(~p"/spars/#{event.uuid}/you")

    assert html =~ ~s(id="now-feedback-71")
    assert html =~ "Feedback on Judy"
    assert tab_dot(html) =~ ~s(data-due="true")

    fields = fn accuracy ->
      %{"accuracy" => accuracy, "reasoning" => "7", "discussion" => "Clear call."}
    end

    html = view |> form("#now-feedback-71", fields.("")) |> render_submit()
    assert html =~ "Enter a whole number from 1 to 10."
    assert html =~ "Clear call."
    refute_received {:feedback, _}

    html = view |> form("#now-feedback-71", fields.("8")) |> render_submit()

    assert_received {:feedback,
                     %{
                       "adjudicator_id" => 90,
                       "issuer_team_id" => 1002,
                       "comment" => "Clear call."
                     }}

    assert html =~ "Feedback sent."
    assert html =~ "Your team sent feedback:"
    refute html =~ ~s(id="now-feedback-71")
    assert tab_dot(html) =~ ~s(data-due="false")
  end

  test "a guest chair's link page says the motion is owed; they publish it on the spar's You", %{
    conn: conn
  } do
    head = user_fixture(%{node_user_id: 9})
    club = club_fixture(head, %{engine_organisation_id: 3})
    event = running_event(club)
    guest = user_fixture(%{node_user_id: nil, name: "Judy", username: "guest-judy"})
    link = link_fixture(guest, event, participant_id: 90)
    stub_engine(self())

    {:ok, view, html} =
      conn |> init_test_session(%{user_id: guest.id}) |> live(~p"/l/#{link.code}/hub")

    assert html =~ "Personal link"
    refute html =~ ~s(id="me-stats")
    # the hub's Now: the motion is owed, on the spar's You
    assert html =~ "Publish the motion - R1"
    assert html =~ ~s(href="/spars/#{event.uuid}/you")
    refute html =~ ~s(phx-submit="publish_motion")
    _ = view

    {:ok, you, _html} =
      conn |> init_test_session(%{user_id: guest.id}) |> live(~p"/spars/#{event.uuid}/you")

    html =
      you
      |> form("#now-motion-71", %{motion_text: "THW trust guests"})
      |> render_submit()

    assert_received {:motion, %{"motion_text" => "THW trust guests"}}
    assert html =~ "Motion published."
  end

  test "a guest's link is not an account: My page sends them to sign in", %{conn: conn} do
    guest = user_fixture(%{node_user_id: 77})
    head = user_fixture(%{node_user_id: 9})
    club = club_fixture(head, %{engine_organisation_id: 3})
    event = running_event(club)
    link_fixture(guest, event, participant_id: 41)

    assert {:error, {:redirect, %{to: "/signin"}}} =
             conn |> init_test_session(%{user_id: guest.id}) |> live(~p"/me")
  end

  describe "the home page's Now" do
    test "a speaker's line says where they debate and leads to the spar's You", %{conn: conn} do
      head = user_fixture(%{node_user_id: 9})
      club = club_fixture(head, %{engine_organisation_id: 3})
      event = running_event(club)
      anna = user_fixture(%{node_user_id: 55})
      stub_engine(self(), %{"motion_text" => "THW ban homework"})

      {:ok, _view, html} = conn |> init_test_session(%{user_id: anna.id}) |> live(~p"/")

      assert html =~ ~s(id="home-now")
      assert html =~ "The motion is out - R1"
      assert html =~ ~s(href="/spars/#{event.uuid}/you")
      # the work is on the spar's You, not here
      refute html =~ ~s(id="now-draw-)
      assert tab_dot(html) =~ ~s(data-due="false")
    end

    test "a chair's motion is owed: the line and the tab's dot say so", %{conn: conn} do
      head = user_fixture(%{node_user_id: 9})
      club = club_fixture(head, %{engine_organisation_id: 3})
      event = running_event(club)
      judy = user_fixture(%{node_user_id: 66})
      stub_engine(self())

      {:ok, _view, html} = conn |> init_test_session(%{user_id: judy.id}) |> live(~p"/")

      assert html =~ "Publish the motion - R1"
      assert html =~ ~r/id="now-publish_motion-#{event.uuid}-71"[^>]*class="due"/
      refute html =~ ~s(phx-submit="publish_motion")
      assert tab_dot(html) =~ ~s(data-due="true")
    end

    test "the head's lines: the draw to make, what a running spar still owes", %{conn: conn} do
      head = user_fixture(%{node_user_id: 9})
      club = club_fixture(head, %{engine_organisation_id: 3})
      running = running_event(club)
      closed = closed_event_fixture(club, engine_event_id: 12, name: "Friday")
      stub_engine(self())

      {:ok, _view, html} = conn |> init_test_session(%{user_id: head.id}) |> live(~p"/")

      assert html =~ "Check people in and make the draw"
      assert html =~ ~s(href="/spars/#{closed.uuid}/run?stage=registration")
      assert html =~ "The spar is running: 1 ballot owed"
      assert html =~ ~s(href="/spars/#{running.uuid}/run?stage=debates")
      # the draw is the head's to make: the dot shows
      assert tab_dot(html) =~ ~s(data-due="true")
    end
  end

  describe "a spar's You" do
    test "a speaker sees their seat and the motion; the tabs show Spar and You", %{conn: conn} do
      head = user_fixture(%{node_user_id: 9})
      club = club_fixture(head, %{engine_organisation_id: 3})
      event = running_event(club)
      anna = user_fixture(%{node_user_id: 55})
      stub_engine(self(), %{"motion_text" => "THW ban homework"})

      {:ok, _view, html} =
        conn |> init_test_session(%{user_id: anna.id}) |> live(~p"/spars/#{event.uuid}/you")

      assert html =~ "You speak for Opp: DLO."
      assert html =~ "THW ban homework"
      assert html =~ ~s(phx-hook="PrepClock")
      assert html =~ ~s(id="spar-tab-you")

      assert html =~
               ~r/id="spar-tab-you"[^>]*aria-current="page"|aria-current="page"[^>]*id="spar-tab-you"/

      refute html =~ ~s(id="spar-tab-run")
      assert tab_dot(html) =~ ~s(data-due="false")
    end

    test "the chair publishes the motion on the spar's You", %{conn: conn} do
      head = user_fixture(%{node_user_id: 9})
      club = club_fixture(head, %{engine_organisation_id: 3})
      event = running_event(club)
      judy = user_fixture(%{node_user_id: 66})
      stub_engine(self())

      {:ok, view, html} =
        conn |> init_test_session(%{user_id: judy.id}) |> live(~p"/spars/#{event.uuid}/you")

      assert html =~ "You adjudicate this room."
      assert tab_dot(html) =~ ~s(data-due="true")

      html =
        view
        |> form("#now-motion-71", %{motion_text: "THW ban homework", keyword: "school"})
        |> render_submit()

      assert_received {:motion, %{"motion_text" => "THW ban homework"}}
      assert_received :prep
      assert html =~ "Motion published."
    end

    test "someone not in the spar is told so; anonymous signs in first", %{conn: conn} do
      head = user_fixture(%{node_user_id: 9})
      club = club_fixture(head, %{engine_organisation_id: 3})
      event = running_event(club)
      outsider = user_fixture(%{node_user_id: 77})
      stub_engine(self())

      {:ok, _view, html} =
        conn |> init_test_session(%{user_id: outsider.id}) |> live(~p"/spars/#{event.uuid}/you")

      assert html =~ ~s(id="you-not-registered")
      refute html =~ "Now: R"

      assert {:error, {:redirect, %{to: "/signin"}}} = live(conn, ~p"/spars/#{event.uuid}/you")
    end

    test "the spar page offers You to a participant and Run to the head only", %{conn: conn} do
      head = user_fixture(%{node_user_id: 9})
      club = club_fixture(head, %{engine_organisation_id: 3})
      event = running_event(club)
      anna = user_fixture(%{node_user_id: 55})
      stub_engine(self())

      {:ok, _view, anna_html} =
        conn |> init_test_session(%{user_id: anna.id}) |> live(~p"/spars/#{event.uuid}")

      assert anna_html =~ ~s(id="spar-tab-you")
      refute anna_html =~ ~s(id="spar-tab-run")

      {:ok, _view, head_html} =
        conn |> init_test_session(%{user_id: head.id}) |> live(~p"/spars/#{event.uuid}")

      assert head_html =~ ~s(id="spar-tab-run")
      refute head_html =~ ~s(id="spar-tab-you")

      # Run is the head's: a participant gets 403
      assert_raise CabWeb.ForbiddenError, fn ->
        conn |> init_test_session(%{user_id: anna.id}) |> live(~p"/spars/#{event.uuid}/run")
      end
    end
  end

  # My page's live tab dot element (the TabDot hook)
  defp tab_dot(html), do: ~r/<div id="tab-dot"[^>]*>/ |> Regex.run(html) |> hd()
end
