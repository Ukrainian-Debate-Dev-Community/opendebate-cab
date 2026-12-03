defmodule CabWeb.Tour.Pages do
  @moduledoc """
  The pages a tour shows: each frame is one of cab's real page
  templates with the assigns its controller or LiveView would give it,
  built from `CabWeb.Tour.Demo` instead of the engine and the database.
  `frame/1` returns `{html module, template, assigns}`, or nil for an
  unknown frame.
  """
  use Gettext, backend: CabWeb.Gettext

  alias CabWeb.Tour.Demo

  @frames ~w(clubs club-visitor join me-pending home-register home-register-form
             home-registered home-now me-figures me-on-me guest-hub you-now you-chair
             you-ballot you-result you-feedback-sent owner-club new-spar owner-members owner-form
             owner-registration owner-rooms owner-debates owner-finished results)

  @doc "Every frame's key."
  def frames, do: @frames

  @doc "The frame's template and assigns."
  def frame(key) when key in @frames, do: build(key)
  def frame(_key), do: nil

  # ---------------------------------------------------------------
  # The club, as a visitor or a member sees it
  # ---------------------------------------------------------------

  defp build("clubs") do
    club = Demo.club()

    {CabWeb.PageHTML, :clubs,
     base(Demo.newcomer(), nil, :public, %{
       clubs: [club],
       all_clubs: [club],
       cities: [],
       filters: %{},
       member_counts: %{club.id => length(Demo.members())},
       tonight: %{club.id => {Demo.event(:signup), :signup, 0}},
       open_club: nil,
       page_title: gettext("Clubs")
     })}
  end

  # the club page as Mark sees it before he joins
  defp build("club-visitor") do
    user = Demo.newcomer()
    event = Demo.event(:signup)
    {_kind, fields, _values} = {:account, Cab.Clubs.member_fields(event.club), %{}}

    {CabWeb.ClubPublicHTML, :show,
     base(user, Demo.club(), :public, %{
       recent: archive(),
       mine: %{},
       members: Demo.members(),
       registration: registration(event, %{kind: :account, fields: fields}),
       page_title: Demo.club().name
     })}
  end

  defp build("join") do
    club = Demo.club()

    {CabWeb.ClubPublicHTML, :join,
     base(Demo.newcomer(), club, :public, %{
       fields: Cab.Clubs.member_fields(club),
       answers: %{},
       errors: %{},
       page_title: gettext("%{club} — Join", club: club.name)
     })}
  end

  # ---------------------------------------------------------------
  # My page
  # ---------------------------------------------------------------

  defp build("me-pending"),
    do: me(Demo.newcomer(), :signup, membership: "pending", newcomer: true)

  # the home page: Anna registers, then Now says where she debates
  defp build("home-register"), do: home(Demo.speaker(), :signup, registered: false)

  defp build("home-register-form"),
    do: home(Demo.speaker(), :signup, registered: false, registering: true)

  defp build("home-registered"), do: home(Demo.speaker(), :signup, registered: true)
  defp build("home-now"), do: home(Demo.speaker(), :running, room: :judging)
  defp build("me-figures"), do: me(Demo.speaker(), :none, figures: true)
  defp build("me-on-me"), do: me(Demo.chair(), :none, figures: true, on_me: true)
  defp build("guest-hub"), do: home(Demo.guest(), :running, room: :judging, guest: true)
  # the work is on the spar's You
  defp build("you-now"), do: you(Demo.speaker(), room: :judging)
  defp build("you-chair"), do: you(Demo.chair(), room: :pending)
  defp build("you-ballot"), do: you(Demo.chair(), room: :judging)
  defp build("you-result"), do: you(Demo.speaker(), room: :completed)
  defp build("you-feedback-sent"), do: you(Demo.speaker(), room: :completed, feedback_sent: true)

  # ---------------------------------------------------------------
  # The head's pages
  # ---------------------------------------------------------------

  defp build("owner-club") do
    club = Demo.club()

    {CabWeb.OwnerHTML, :club,
     base(Demo.head(), club, :owner, %{
       profile: club,
       profile_errors: %{},
       archive: archive(),
       live: Demo.event(:signup),
       formats: Cab.Format.all(),
       page_title: gettext("%{club} — Edit", club: club.name)
     })}
  end

  defp build("new-spar") do
    club = Demo.club()

    {CabWeb.NewEventHTML, :new,
     base(Demo.head(), nil, :public, %{
       clubs: [club],
       formats: Cab.Format.all(),
       values: %{"format" => "bp"},
       club: club.uuid,
       errors: %{},
       page_title: gettext("New spar")
     })}
  end

  defp build("owner-members") do
    club = Demo.club()

    {CabWeb.OwnerHTML, :members,
     base(Demo.head(), club, :owner, %{
       members: Demo.members(),
       join_requests: Demo.join_requests(),
       page_title: gettext("%{club} — Members", club: club.name)
     })}
  end

  defp build("owner-form") do
    club = Demo.club()

    {CabWeb.OwnerHTML, :guest_form,
     base(Demo.head(), club, :owner, %{
       definition: Cab.Clubs.guest_form(club),
       editing: nil,
       values: %{},
       errors: %{},
       page_title: gettext("%{club} - Registration form", club: club.name)
     })}
  end

  defp build("owner-registration"), do: owner(:signup, :registration)
  defp build("owner-rooms"), do: owner(:closed, :rooms)
  defp build("owner-debates"), do: owner(:running, :debates)
  defp build("owner-finished"), do: owner(:done, :finished)

  defp build("results") do
    event = Demo.event(:done)
    state = Demo.state(:done)

    {CabWeb.EventPageHTML, :show,
     base(nil, Demo.club(), :public, %{
       event: event,
       state: state,
       winners: Cab.Events.winners_by_room(state.rooms),
       on_me: [],
       my_average: nil,
       my_signup: nil,
       guest: false,
       my_room_id: nil,
       you: false,
       run: false,
       short_url: short_url(),
       page_title: "#{Demo.club().name} — #{state.engine_event["name"]}"
     })}
  end

  # ---------------------------------------------------------------
  # Builders
  # ---------------------------------------------------------------

  defp base(user, club, role, assigns) do
    Map.merge(
      %{
        flash: %{},
        current_user: user,
        club: club,
        club_role: role,
        nav_event: club && Demo.event(:signup)
      },
      assigns
    )
  end

  # what a short link looks like; the tour never makes one
  defp short_url, do: CabWeb.Endpoint.url() <> "/rvsd7k"

  defp archive do
    for event <- [Demo.event(:signup) | Demo.past_events()] do
      %{
        event_uuid: event.uuid,
        name: event.name,
        date: event.scheduled_at,
        status: if(event.finished_at, do: :finished, else: :open),
        winner: event.winner_name
      }
    end
  end

  defp registration(event, fields) do
    Map.merge(
      %{
        event: event,
        kind: nil,
        fields: [],
        values: %{},
        name: nil,
        errors: %{},
        signup: nil,
        done: nil,
        choices: [],
        notice: nil
      },
      fields
    )
  end

  # My page for `user` with tonight's event at `stage` (:none: no
  # event tonight)
  # My page: the person's record (figures, history, feedback, clubs)
  defp me(user, stage, opts) do
    event = if stage != :none, do: Demo.event(stage)
    format = Cab.Format.of(Demo.event(:signup))
    # a newcomer (Mark, before his first event) has no figures yet
    newcomer? = Keyword.get(opts, :newcomer, false)
    by_format = if newcomer?, do: [], else: [{format, Demo.stats()}]

    {CabWeb.MeHTML, :show,
     base(user, nil, :public, %{
       by_format: by_format,
       stats: if(by_format != [], do: Demo.stats()),
       stats_format: if(by_format != [], do: format),
       stats_formats: Enum.map(by_format, &elem(&1, 0)),
       memberships: [
         %{Demo.membership(user) | status: Keyword.get(opts, :membership, "approved")}
       ],
       tonight: %{-1 => event && {event, stage, 0}},
       history:
         if(newcomer?,
           do: [],
           else: Demo.history(if(user == Demo.chair(), do: "adjudicator", else: "speaker"))
         ),
       feedback_on_me: if(Keyword.get(opts, :on_me), do: on_me(), else: []),
       page_title: gettext("My page")
     })}
  end

  # the home page as CabWeb.HomeLive assigns it: Now from the seats alone
  # (the tour reads no database), the spar in the spars column
  defp home(user, stage, opts) do
    guest? = Keyword.get(opts, :guest, false)
    event = Demo.event(stage)
    state = Demo.state(stage, Keyword.get(opts, :room, :judging))
    registered? = stage != :signup or Keyword.get(opts, :registered, true)
    status = Cab.Events.status(event)

    seats =
      if stage == :running,
        do: seats(user, event, state, Keyword.get(opts, :feedback_sent, false)),
        else: []

    registering =
      if Keyword.get(opts, :registering) do
        %{
          event: event,
          kind: :member,
          fields: Cab.Clubs.member_fields(event.club),
          values: Core.Forms.answer_values(Demo.membership(user).answers),
          errors: %{}
        }
      end

    row = %{
      event: event,
      club: event.club,
      status: status,
      registered: registered?,
      checked_in: false,
      head: false,
      registerable: not registered? and status == :open,
      cancellable: registered? and status in [:open, :full]
    }

    {CabWeb.HomeHTML, :index,
     base(user, nil, :public, %{
       guest: guest?,
       seats: seats,
       inbox: Cab.Events.inbox(user, seats, heads?: false),
       invitations: [],
       registering: registering,
       events: [row],
       show: "all",
       feedback_on_me: [],
       page_title: if(guest?, do: gettext("Personal link"), else: gettext("Home"))
     })}
  end

  # a running spar's You tab for `user`, as CabWeb.SeatLive assigns it
  defp you(user, opts) do
    event = Demo.event(:running)
    state = Demo.state(:running, Keyword.get(opts, :room, :judging))

    {CabWeb.SeatHTML, :show,
     base(user, event.club, :member, %{
       event: event,
       state: state,
       my_signup: %{},
       checked_in: true,
       seats: seats(user, event, state, Keyword.get(opts, :feedback_sent, false)),
       run: false,
       ballot_drafts: %{},
       feedback_drafts: %{},
       page_title: "#{gettext("You")} - #{state.engine_event["name"]}"
     })}
  end

  # where `user` sits, as `Cab.Events.user_seats/1` and My page's
  # feedback read give it
  defp seats(user, event, state, sent?) do
    for room <- state.rooms,
        seat = seat_in(room, user),
        seat != nil do
      feedback =
        cond do
          seat.role != :speaker or room["status"] not in ["completed", "confirmed"] -> nil
          sent? -> {:sent, hd(Demo.feedback(:running))}
          true -> :open
        end

      Map.merge(
        %{event: event, club: event.club, state: state, room: room, feedback: feedback},
        seat
      )
    end
  end

  defp seat_in(room, user) do
    pid = participant_id(user)

    team =
      Enum.find(room["RoomTeams"], fn room_team ->
        Enum.any?(room_team["RoomSpeakers"], &(&1["EventParticipant"]["id"] == pid))
      end)

    chair? = Enum.any?(room["RoomAdjudicators"], &(&1["EventParticipant"]["id"] == pid))

    cond do
      chair? -> %{role: :chair, room_team: nil, participant_ids: [pid]}
      team -> %{role: :speaker, room_team: team, participant_ids: [pid]}
      true -> nil
    end
  end

  # the followed people's places; the guest sits on R1's chair for the tour
  defp participant_id(user) do
    cond do
      user == Demo.speaker() -> 201
      user == Demo.chair() -> 217
      Map.get(user, :guest) -> 217
      true -> nil
    end
  end

  defp on_me do
    event = Demo.event(:done)
    state = Demo.state(:done)

    [
      %{
        event: event,
        state: state,
        entries: Enum.map(Demo.feedback(:done), &Map.drop(&1, [:team, :team_id, :id])),
        average: 7.3
      }
    ]
  end

  # the head's event page at `stage`, showing `view`
  defp owner(stage, view) do
    club = Demo.club()
    event = Demo.event(stage)
    state = Demo.state(stage, :completed)
    feedback = if stage in [:running, :done], do: Demo.feedback(stage), else: []

    {CabWeb.OwnerHTML, :event,
     base(Demo.head(), club, :owner, %{
       current: event,
       state: state,
       view: view,
       club_events: [event | Demo.past_events()],
       short_url: short_url(),
       zone: "Europe/Kyiv",
       query: "",
       selected: MapSet.new(),
       confirm_remove: false,
       refused: [],
       draft: Cab.Events.draft(event, state.signups),
       links: [Demo.guest_link()],
       invitations: %{},
       members: Demo.members(),
       my_ballot_room: nil,
       feedback: feedback,
       feedback_progress: Cab.Feedback.progress(state, feedback),
       feedback_missing: Cab.Feedback.missing(state, feedback),
       suggestions: %{members: [], users: [], guest: nil},
       page_title: "#{club.name} — #{state.engine_event["name"]}"
     })}
  end
end
