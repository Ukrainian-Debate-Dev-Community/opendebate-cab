defmodule CabWeb.Router do
  use CabWeb, :router

  import CabWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {CabWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_user
    plug CabWeb.Locale
  end

  # the API reference: no event, the same for everyone
  pipeline :docs do
    plug :accepts, ["html", "json"]
    plug :put_secure_browser_headers
  end

  pipeline :sessions_deprecated do
    plug CabWeb.Api.SessionsDeprecated
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug :fetch_session
    plug :fetch_current_user
    plug CabWeb.RateLimit
  end

  # the API references: /api/<name>/docs beside each API's /api/<name>/v1
  scope "/api", CabWeb do
    pipe_through :docs

    get "/cab/docs", ApiDocsController, :show
    get "/cab/docs/openapi.json", ApiDocsController, :cab_spec
    get "/engine/docs", ApiDocsController, :show_engine
    get "/engine/docs/openapi.yml", ApiDocsController, :engine_spec
    get "/docs", ApiDocsController, :to_cab_docs
  end

  # the container health check: no pipeline, so no session or cookie
  scope "/", CabWeb do
    get "/healthz", HealthController, :show
    get "/icon.svg", IconController, :svg
    get "/icon-live.svg", IconController, :live
  end

  # Global pages. Navigation lives in the sidenav, every page's chrome
  # carries only that page's actions, status is written out as words.
  scope "/", CabWeb do
    pipe_through :browser

    # home, where people live: Now, invitations, open events
    # (a welcome and the public events for visitors)
    live_session :home, on_mount: [CabWeb.Locale, {CabWeb.LiveScope, :viewer}] do
      live "/", HomeLive, :index
      # every event the person may see, across clubs
      live "/events", EventsLive, :index
      # the clubs directory, each club with its next spar
      live "/clubs", ClubsLive, :index
      # the standings, RULE 0 - the engine's output; all clubs or one
      live "/standings", StandingsLive, :index
      live "/standings/:tab", StandingsLive, :show
    end

    # the ONLY auth entry; /auth/:provider is just the hop
    get "/signin", SigninController, :show
    post "/signin/separate", SigninController, :separate
    # an e-mailed invitation to head a club: sign in, become the head
    get "/head-invitations/:token", HeadInvitationController, :show

    # my page: a person's own record (figures, history, feedback, clubs)
    live_session :me, on_mount: [CabWeb.Locale, {CabWeb.LiveScope, :account}] do
      live "/me", MeLive, :show
    end

    # a head opens an event, picking the club (before /events/:event_uuid)
    get "/events/new", NewEventController, :new
    post "/events", NewEventController, :create

    # an event's own pages, whatever club runs it: the event (everyone),
    # You (a participant's seat, motion, ballot, feedback) and Run (the
    # club head's stages) - one place per event, sections by role
    live_session :spar, on_mount: [CabWeb.Locale, {CabWeb.LiveScope, :spar}] do
      live "/events/:event_uuid", EventLive, :show
      live "/events/:event_uuid/you", SeatLive, :show
      live "/events/:event_uuid/run", EventRunLive, :show
    end

    # the old addresses - the lists and everything under /spars - lead to
    # /events; links and QR codes already out keep working (to be retired)
    get "/spars", SparRedirectController, :events
    get "/tournaments", SparRedirectController, :events
    match :*, "/spars/*path", SparRedirectController, :spars

    # a member's saved answers for one club (My clubs -> Edit)
    get "/me/clubs/:club_uuid/answers", MeController, :edit_answers
    post "/me/clubs/:club_uuid/answers", MeController, :update_answers

    # the Policy (personal data) and the Terms, linked from the footer;
    # the old /privacy address keeps working
    get "/policy", PageController, :policy
    get "/terms", PageController, :terms
    get "/locale/:locale", LocaleController, :set
    get "/privacy", PageController, :privacy_moved

    # profile - entry only via the sidenav bottom
    get "/account", AccountController, :show
    post "/account", AccountController, :update
    # the once-only name question (the dialog over every page until answered)
    post "/account/name", AccountController, :confirm_name
    post "/account/name/keep", AccountController, :keep_name
    post "/account/claim", AccountController, :claim
    get "/account/link/:provider", AccountController, :link
    post "/account/unlink/:provider", AccountController, :unlink
    get "/account/merge", AccountController, :merge_form
    post "/account/merge", AccountController, :merge

    post "/invitations/:id/accept", InvitationController, :accept
    post "/invitations/:id/decline", InvitationController, :decline

    # platform admin (is_admin; 404 for everyone else). Club creation
    # is ADMIN-ONLY - users can only request membership.
    get "/admin", AdminController, :show
    post "/admin/clubs", AdminController, :create_club
    post "/admin/head", AdminController, :change_head
    post "/admin/merge", AdminController, :merge
    post "/admin/clubs/:uuid/archive", AdminController, :archive
    # a head asked for an event to be rated: the admin decides
    post "/admin/events/:uuid/rated/approve", AdminController, :approve_rated
    post "/admin/events/:uuid/rated/decline", AdminController, :decline_rated
    post "/admin/head-invitations/:id/resend", AdminController, :resend_head_invitation
    post "/admin/head-invitations/:id/cancel", AdminController, :cancel_head_invitation

    # per event (default: the latest finished platform-wide)
  end

  # Role-scoped HTML trees (tabbycat-style): the URL names the view,
  # CabWeb.ClubScope (plugged in each controller) enforces the right
  # to it. Forms POST to controller actions in the same tree.
  scope "/c/:club_uuid", CabWeb do
    pipe_through :browser

    # public tree: the club page (profile view), its old standings
    # addresses (now /standings?club=) + the join-request FORM
    # (required answers, never a bare button)
    get "/", ClubPublicController, :show
    get "/standings", ClubPublicController, :standings
    get "/standings/:tab", ClubPublicController, :standings
    get "/join", ClubPublicController, :join_form
    post "/join", ClubPublicController, :join
    # the club page's registration section (#register) posts here
    post "/register", ClubPublicController, :register

    # the spar page moved to /events/:uuid; old links and QR codes land there
    get "/s/:event_uuid", SparRedirectController, :spar

    # a room's page, the head's (anyone else goes to their You)
    live_session :club_public, on_mount: [CabWeb.Locale, {CabWeb.LiveScope, :club}] do
      live "/s/:event_uuid/rooms/:id", RoomLive, :show
    end

    post "/s/:event_uuid/signups/:participant_id/remove",
         EventPageController,
         :cancel_signup

    # ONE room URL for every viewer - identity picks the render and
    # gates the actions (chair/head set the motion, ballot below)
    post "/s/:event_uuid/rooms/:id/motion", EventPageController, :motion

    get "/s/:event_uuid/rooms/:id/ballot", EventPageController, :ballot
    post "/s/:event_uuid/rooms/:id/ballot", EventPageController, :submit_ballot

    # the old feedback page: a team gives feedback on its hub now
    get "/s/:event_uuid/rooms/:id/feedback", FeedbackController, :new

    # the roster - the only member-gated page (v3.1: the member tree
    # is gone; registration is a section of the club page, which is
    # also the events archive)
    get "/members", MemberController, :members

    # owner tree: /owner is the club page as an edit-in-place form
    # with the Club Events table and the open-event form; members
    # carries requests and removal; /owner/s/:sess runs an event.
    get "/owner", OwnerController, :club
    post "/owner/club", OwnerController, :update_club
    get "/owner/form", OwnerController, :guest_form
    get "/owner/form/preview", OwnerController, :preview_form
    post "/owner/form/fields", OwnerController, :add_field
    post "/owner/form/fields/:field_id", OwnerController, :update_field
    post "/owner/form/fields/:field_id/remove", OwnerController, :remove_field
    post "/owner/form/fields/:field_id/move/:direction", OwnerController, :move_field
    get "/owner/members", OwnerController, :members
    post "/owner/join-requests/:id/approve", OwnerController, :approve
    post "/owner/join-requests/:id/decline", OwnerController, :decline
    post "/owner/members/:user_id/remove", OwnerController, :remove_member

    # the head's spar console moved to /events/:uuid/run
    get "/owner/s/:event_uuid", SparRedirectController, :run
  end

  # the head's actions on an event, under its Run whatever club runs it
  # (CabWeb.ClubScope finds the club from the event)
  scope "/events/:event_uuid/run", CabWeb do
    pipe_through :browser

    post "/start", EventRunController, :start
    post "/close-signups", EventRunController, :close_signups
    post "/reopen-signups", EventRunController, :reopen_signups
    post "/schedule", EventRunController, :reschedule
    post "/reopen-registration", EventRunController, :reopen_registration
    post "/limit", EventRunController, :set_limit
    post "/guests", EventRunController, :set_guests
    post "/signups", EventRunController, :add_person
    post "/signups/:participant_id/remove", EventRunController, :remove_signup
    post "/rooms", EventRunController, :make_rooms
    post "/rooms/delete", EventRunController, :delete_rooms
    post "/finish", EventRunController, :finish
    post "/reopen", EventRunController, :reopen_event
    get "/delete", EventRunController, :confirm_delete
    post "/cancel", EventRunController, :cancel_event
    get "/responses", EventRunController, :responses
    get "/responses/csv", EventRunController, :responses_csv
  end

  # /l/:code is a guest's permanent personal link - the code IS the identity:
  # opening it signs the browser session in as the guest and lands
  # on the event's You (/events/:uuid/you), where their cancel/ballot/feedback
  # actions work by that identity.
  scope "/", CabWeb do
    pipe_through :browser

    # the guided tour: demo pages, nothing read or written
    get "/tour", TourController, :show
    get "/tour/frame/:frame", TourController, :frame
    get "/tour/:key", TourController, :redirect_old

    get "/l/:code", GuestLinkController, :show
    post "/l/:code/claim", GuestLinkController, :claim

    # the old hub: the guest's spar page now
    get "/l/:code/hub", GuestLinkController, :show
  end

  # JSON API over the same contexts (club creation is admin-only:
  # the /admin HTML form or the `mix cab.seed_club` task)
  scope "/api/cab/v1", CabWeb.Api do
    pipe_through :api

    get "/clubs", ClubController, :index
    get "/clubs/:uuid", ClubController, :show
    patch "/clubs/:uuid", ClubController, :update
    get "/clubs/:uuid/members", ClubController, :members
    get "/clubs/:uuid/registration-form", ClubController, :registration_form
    put "/clubs/:uuid/registration-form", ClubController, :replace_registration_form
    delete "/clubs/:uuid/members/:user_id", ClubController, :remove_member
    post "/clubs/:uuid/join-requests", JoinRequestController, :create
    patch "/join-requests/:id", JoinRequestController, :update

    get "/events", EventController, :index
    post "/clubs/:uuid/events", EventController, :create
    get "/events/:uuid", EventController, :show
    delete "/events/:uuid", EventController, :delete
    post "/events/:uuid/start", EventController, :start
    post "/events/:uuid/close-signups", EventController, :close_signups
    post "/events/:uuid/reopen-signups", EventController, :reopen_signups
    post "/events/:uuid/reopen-registration", EventController, :reopen_registration
    put "/events/:uuid/room-count", EventController, :room_count
    post "/events/:uuid/signups", SignupController, :create
    post "/events/:uuid/signups/remove", SignupController, :remove_many
    delete "/events/:uuid/signups/:participant_id", SignupController, :delete
    post "/events/:uuid/rooms", RoomController, :create
    delete "/events/:uuid/rooms", RoomController, :delete
    post "/events/:uuid/finish", EventController, :finish

    post "/rooms/:id/motion", RoomController, :motion
    post "/rooms/:id/ballot", RoomController, :ballot
    post "/rooms/:id/feedback", FeedbackController, :create
    get "/events/:uuid/feedback", FeedbackController, :index

    # guest links (head only): list, add a guest by hand. A guest
    # leaves through DELETE signups like everyone else. The public
    # shared URL has no API twin - it IS an HTML flow.
    get "/events/:uuid/people", PeopleController, :search
    post "/events/:uuid/invitations", PeopleController, :invite

    get "/events/:uuid/links", LinkController, :index
    get "/events/:uuid/responses", LinkController, :responses
    post "/events/:uuid/links", LinkController, :create
  end

  # the /sessions paths the API had until the /events ones (E4): the same
  # actions, answered with a Deprecation header and the successor's
  # Link; they go in the release after next
  scope "/api/cab/v1", CabWeb.Api do
    pipe_through [:api, :sessions_deprecated]

    post "/clubs/:uuid/sessions", EventController, :create
    get "/sessions/:uuid", EventController, :show
    delete "/sessions/:uuid", EventController, :delete
    post "/sessions/:uuid/start", EventController, :start
    post "/sessions/:uuid/close-signups", EventController, :close_signups
    post "/sessions/:uuid/reopen-signups", EventController, :reopen_signups
    post "/sessions/:uuid/reopen-registration", EventController, :reopen_registration
    put "/sessions/:uuid/room-count", EventController, :room_count
    post "/sessions/:uuid/signups", SignupController, :create
    post "/sessions/:uuid/signups/remove", SignupController, :remove_many
    delete "/sessions/:uuid/signups/:participant_id", SignupController, :delete
    post "/sessions/:uuid/rooms", RoomController, :create
    delete "/sessions/:uuid/rooms", RoomController, :delete
    post "/sessions/:uuid/finish", EventController, :finish
    get "/sessions/:uuid/feedback", FeedbackController, :index
    get "/sessions/:uuid/people", PeopleController, :search
    post "/sessions/:uuid/invitations", PeopleController, :invite
    get "/sessions/:uuid/links", LinkController, :index
    get "/sessions/:uuid/responses", LinkController, :responses
    post "/sessions/:uuid/links", LinkController, :create
  end

  scope "/auth", CabWeb do
    pipe_through :browser

    get "/logout", AuthController, :logout
    get "/:provider", AuthController, :request
    get "/:provider/callback", AuthController, :callback
  end

  # Enable LiveDashboard in development
  if Application.compile_env(:cab, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: CabWeb.Telemetry

      # e-mails the local adapter kept instead of sending
      forward "/mailbox", Plug.Swoosh.MailboxPreview

      # DEV ONLY: event user switcher (bypasses OAuth).
      get "/switch-user", CabWeb.DevSessionController, :switch
    end
  end

  # short links (<host>/<code>[/<room>]) come LAST: every
  # named route above wins, and a code always holds a digit
  scope "/", CabWeb do
    pipe_through :browser

    get "/:short", ShortLinkController, :event
    get "/:short/:room", ShortLinkController, :room
  end
end
