defmodule PublicWeb.Site do
  @moduledoc """
  The site's pieces, ported from the design board: the
  header and footer every page shares, the ribbon under /manage, news
  cards, event rows, the month grid and the maps. The generic pieces
  (page heads, tags, sections, the switches, ...) are apps/ui's.
  """
  use Phoenix.Component
  use Gettext, backend: PublicWeb.Gettext

  use Phoenix.VerifiedRoutes,
    endpoint: PublicWeb.Endpoint,
    router: PublicWeb.Router,
    statics: PublicWeb.static_paths()

  import Ui.Components, only: [beta: 1, media_card: 1, switches: 1, tag: 1]

  alias Public.{Geo, Tenant}

  @doc "Where cab lives; the Cabinet, Policy, Terms and club links point there."
  def cab_url(path \\ ""), do: Application.fetch_env!(:public, :cab_url) <> path

  # ---------------------------------------------------------------
  # frame
  # ---------------------------------------------------------------

  attr :class, :string, default: nil

  @doc "The tenant's name with its beta tag, linking home; the one copy every page uses."
  def wordmark(assigns) do
    assigns = assign(assigns, :name, Tenant.get(:name))

    ~H"""
    <a class={["wordmark", @class]} href={~p"/"}>{@name}<.beta /></a>
    """
  end

  attr :active, :atom, default: nil

  def site_header(assigns) do
    assigns =
      assign(assigns, :items, [
        {:home, ~p"/", gettext("Home")},
        {:news, ~p"/news", gettext("News")},
        {:calendar, ~p"/calendar", gettext("Calendar")},
        {:clubs, ~p"/clubs", gettext("Clubs")}
        | for({slug, title} <- Tenant.nav_pages(), do: {{:page, slug}, ~p"/#{slug}", title})
      ])

    ~H"""
    <header class="site-head">
      <div class="site-head-in">
        <.wordmark class="site-brand" />
        <button
          type="button"
          class="site-menu-btn btn-quiet btn-sm"
          data-nav-toggle
          aria-controls="site-links"
          aria-expanded="false"
        >
          {gettext("Menu")}
        </button>
        <div class="site-links" id="site-links">
          <nav class="site-nav" aria-label={gettext("Main")}>
            <a
              :for={{key, href, label} <- @items}
              aria-current={key == @active && "page"}
              href={href}
            >
              {label}
            </a>
          </nav>
          <div class="site-tools">
            <.switches
              locale={Gettext.get_locale(PublicWeb.Gettext)}
              locales={PublicWeb.Locale.names()}
              theme_key="public-theme"
            />
            <a class="btn-quiet btn-sm" href={cab_url()}>{gettext("Cabinet")}</a>
          </div>
        </div>
      </div>
    </header>
    """
  end

  attr :access, :atom, required: true
  attr :manager, :map, required: true
  attr :active, :atom, default: nil

  def ribbon(assigns) do
    items = [
      {:dash, ~p"/manage", gettext("Overview")},
      {:news, ~p"/manage/news", gettext("News")},
      {:calendar, ~p"/manage/calendar", gettext("Calendar")},
      {:requests, ~p"/manage/requests", gettext("Requests")},
      {:tags, ~p"/manage/tags", gettext("Tags")}
    ]

    items =
      if assigns.access == :admin,
        do: items ++ [{:people, ~p"/manage/people", gettext("People")}],
        else: items

    assigns = assign(assigns, :items, items)

    ~H"""
    <div class="cm-bar">
      <span class="cm-role">
        {if @access == :admin, do: gettext("Admin"), else: gettext("Content manager")}
      </span>
      <a :for={{key, href, label} <- @items} class={key == @active && "on"} href={href}>{label}</a>
      <span class="cm-me">
        <span class="av">{initials(@manager)}</span>{display_name(@manager)}
      </span>
      <a class="cm-link" href={~p"/"}>{gettext("View site")}</a>
      <a class="cm-link" href={cab_url("/auth/logout")}>{gettext("Sign out")}</a>
    </div>
    """
  end

  def site_footer(assigns) do
    assigns = assign(assigns, :contacts, Tenant.get(:contacts))

    ~H"""
    <footer class="site-foot">
      <div class="site-foot-in">
        <div>
          <.wordmark class="site-foot-mark" />
          <p>{Tenant.text(:org)}</p>
          <p>{Tenant.text(:since)}</p>
        </div>
        <div>
          <b>{gettext("Site")}</b>
          <a href={~p"/news"}>{gettext("News")}</a>
          <a href={~p"/calendar"}>{gettext("Calendar")}</a>
          <a href={~p"/clubs"}>{gettext("Clubs")}</a>
          <a :for={{slug, title} <- Tenant.nav_pages()} href={~p"/#{slug}"}>{title}</a>
        </div>
        <div>
          <b>{gettext("Platform")}</b>
          <a href={cab_url()}>{gettext("Cabinet (cab)")}</a>
          <a href={cab_url("/policy")}>{gettext("Privacy policy")}</a>
          <a href={cab_url("/terms")}>{gettext("Terms of use")}</a>
        </div>
        <div>
          <b>{gettext("Contact")}</b>
          <a :for={contact <- @contacts} href={contact["href"]}>{contact["text"]}</a>
        </div>
      </div>
    </footer>
    """
  end

  # ---------------------------------------------------------------
  # page pieces
  # ---------------------------------------------------------------

  attr :post, :map, required: true
  attr :featured, :boolean, default: false, doc: "the lead story at the head of the list"

  @doc "A post as a card: its cover with the rubric, the title, an excerpt, the date and reading time."
  def news_card(assigns) do
    ~H"""
    <.media_card
      href={~p"/news/#{@post.slug}"}
      title={@post.title}
      text={excerpt(@post)}
      featured={@featured}
      class="news-card"
    >
      <:media>
        <.cover post={@post}>
          <.tag kind="cover">{rubric_label(@post.rubric)}</.tag>
        </.cover>
      </:media>
      <:meta><.news_meta post={@post} /></:meta>
    </.media_card>
    """
  end

  attr :post, :map, required: true

  @doc "A post's date and reading time, and its language when not the page's."
  def news_meta(assigns) do
    ~H"""
    <span class="newsmeta">
      <span :if={elsewhere?(@post)} class="lang-tag" lang={@post.lang}>
        {PublicWeb.Locale.short(@post.lang)}
      </span>
      <span :if={elsewhere?(@post)} class="dot" aria-hidden="true"></span>
      <time :if={@post.published_at} datetime={DateTime.to_iso8601(@post.published_at)}>
        {long_date(@post.published_at)}
      </time>
      <span :if={@post.published_at} class="dot" aria-hidden="true"></span>
      <span>{reading_time(@post.body)}</span>
    </span>
    """
  end

  @doc "Whether a post is shown in a language other than the page's (it has no translation)."
  def elsewhere?(post), do: post.lang != Gettext.get_locale(PublicWeb.Gettext)

  attr :post, :map, required: true
  attr :class, :string, default: nil
  slot :inner_block

  @drawings ~w(stage.svg podium.svg seats.svg)

  @doc "A post's cover: its image when it has one, else one of three drawings, the same for a post every time."
  def cover(assigns) do
    assigns = assign(assigns, :drawing, Enum.at(@drawings, rem(assigns.post.id, 3)))

    ~H"""
    <div class={["post-cover", @class]}>
      <img
        :if={@post.image}
        src={Public.Uploads.url(@post.image)}
        alt={@post.image_alt || ""}
        loading="lazy"
      />
      <img :if={!@post.image} src={~p"/images/covers/#{@drawing}"} alt="" loading="lazy" />
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :event, :map, required: true
  attr :href, :string, required: true, doc: "the event's page"

  attr :id, :string,
    default: nil,
    doc: "an anchor (the phone grid's days point at their first event)"

  slot :inner_block

  @doc """
  An event in a list. The whole row opens the event's page: the title's
  link stretches over it, and the row's own controls sit above that link.
  """
  def event_row(assigns) do
    assigns = assign(assigns, phase: event_phase(assigns.event, Date.utc_today()))

    ~H"""
    <div
      id={@id}
      class={[
        "event",
        @event.visibility == "private" && "event--priv",
        @phase == :past && "event--past",
        @phase == :today && "event--today"
      ]}
    >
      <.date_badge date={@event.starts_on} />
      <div class="event-body">
        <h4><a class="event-link" href={@href}>{@event.title}</a></h4>
        <div class="fineprint">{event_meta(@event)}</div>
      </div>
      <%= if @event.visibility == "private" do %>
        <.tag kind="priv">{gettext("Private")}</.tag>
      <% else %>
        <.tag kind={if @event.kind == "tournament", do: "ok", else: "info"}>
          {kind_label(@event.kind)}
        </.tag>
      <% end %>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :date, Date, required: true

  def date_badge(assigns) do
    ~H"""
    <span class="date-box"><b>{pad(@date.day)}</b><span>{short_month(@date.month)}</span></span>
    """
  end

  @doc "The list's anchor for the events starting on `date` (the phone grid links to it)."
  def day_anchor(%Date{} = date), do: "day-" <> Date.to_iso8601(date)

  # a day's link on the phone grid: the list's anchor of its first event
  defp day_target(events, day) do
    case Enum.find(events, &on_day?(&1, day)) do
      nil -> nil
      event -> "#" <> day_anchor(event.starts_on)
    end
  end

  attr :first, Date, required: true
  attr :events, :list, required: true
  attr :href, :any, required: true, doc: "a function from an event to its page"

  def month_grid(assigns) do
    first = assigns.first
    start = Date.beginning_of_week(first)
    stop = Date.end_of_week(Date.end_of_month(first))
    weeks = Date.range(start, stop) |> Enum.chunk_every(7)

    assigns =
      assign(assigns,
        weeks: weeks,
        today: Date.utc_today(),
        heads: [
          gettext("Mon"),
          gettext("Tue"),
          gettext("Wed"),
          gettext("Thu"),
          gettext("Fri"),
          gettext("Sat"),
          gettext("Sun")
        ]
      )

    ~H"""
    <div class="cal">
      <div class="cal-h"><span :for={h <- @heads}>{h}</span></div>
      <div :for={week <- @weeks} class="cal-w">
        <div
          :for={day <- week}
          class={["cal-day", day.month != @first.month && "out", day == @today && "today"]}
        >
          <span class="n">{day.day}</span>
          <%!-- phones: the day itself, to its events in the list below --%>
          <a
            :if={day_target(@events, day)}
            class="cal-day-link"
            href={day_target(@events, day)}
            aria-label={long_date(day)}
          ></a>
          <a
            :for={e <- Enum.filter(@events, &on_day?(&1, day))}
            class={[
              "cal-ev",
              "cal-ev--#{e.kind}",
              e.visibility == "private" && "cal-ev--priv",
              event_phase(e, @today) == :past && "cal-ev--past"
            ]}
            href={@href.(e)}
          >
            {e.title}
          </a>
        </div>
      </div>
    </div>
    """
  end

  # an event is past once its last day is over, and on today while it runs
  defp event_phase(event, today) do
    cond do
      Date.compare(event.ends_on || event.starts_on, today) == :lt -> :past
      Date.compare(event.starts_on, today) != :gt -> :today
      true -> :upcoming
    end
  end

  defp on_day?(event, day),
    do:
      Date.compare(event.starts_on, day) != :gt and
        Date.compare(event.ends_on || event.starts_on, day) != :lt

  @doc "The club map: a dot per city with clubs, sized by their number; a dot filters the list."
  attr :counts, :map, required: true
  attr :selected, :string, default: nil
  attr :labels, :boolean, default: true

  def club_map(assigns) do
    dots =
      for {city, n} <- assigns.counts, point = Geo.point(city), point != nil do
        {city, n, point, 7 + 3 * (min(n, 6) - 1)}
      end

    assigns = assign(assigns, dots: dots, outline: Geo.outline(), view_box: Geo.view_box())

    ~H"""
    <svg class="map" viewBox={@view_box} role="img" aria-label={Tenant.text([:labels, :map])}>
      <polygon class="land" points={@outline} />
      <a
        :for={{city, n, {x, y}, r} <- @dots}
        class={["city", city == @selected && "on"]}
        href={~p"/clubs?#{[city: city]}"}
      >
        <circle cx={x} cy={y} r={r} />
        <text :if={@labels} x={x + r + 5} y={y + 4}>{city_label(city)}{if n > 1, do: " #{n}"}</text>
      </a>
    </svg>
    """
  end

  @doc "The map of the active branches; a city opens Clubs filtered to it."
  def branch_map(assigns) do
    assigns =
      assign(assigns, branches: Geo.branches(), outline: Geo.outline(), view_box: Geo.view_box())

    ~H"""
    <svg
      class="map map--branches"
      viewBox={@view_box}
      role="img"
      aria-label={Tenant.text([:labels, :branches_map])}
    >
      <polygon class="land" points={@outline} />
      <a :for={{city, {x, y}} <- @branches} class="branch" href={~p"/clubs?#{[city: city]}"}>
        <circle cx={x} cy={y} r="5" />
        <text {branch_label(city, x, y)}>{city_label(city)}</text>
      </a>
    </svg>
    """
  end

  # a label sits right of its dot unless the tenant's map moves it
  defp branch_label(city, x, y) do
    case Geo.label_side(city) do
      :left -> %{x: x - 9, y: y + 5, "text-anchor": "end"}
      :below -> %{x: x + 9, y: y + 17}
      :right -> %{x: x + 9, y: y + 5}
    end
  end

  # ---------------------------------------------------------------
  # words
  # ---------------------------------------------------------------

  @doc """
  A city's name in the page language when the tenant's map names it;
  any other name is shown as the club wrote it in cab.
  """
  def city_label(city), do: Geo.name(city)

  def rubric_label("announcements"), do: gettext("Announcements")
  def rubric_label("results"), do: gettext("Results")
  def rubric_label("interviews"), do: gettext("Interviews")
  def rubric_label("tips"), do: gettext("Tips")
  def rubric_label(_), do: gettext("Community")

  def kind_label("tournament"), do: gettext("Tournament")
  def kind_label("training"), do: gettext("Training")
  def kind_label("club"), do: gettext("Club event")
  def kind_label(_), do: gettext("Event")

  def kinds_label("tournament"), do: gettext("Tournaments")
  def kinds_label("training"), do: gettext("Trainings")
  def kinds_label("club"), do: gettext("Club events")
  def kinds_label(_), do: gettext("Other events")

  # cab's format names (Cab.Format), so the site and cab say the same
  def format_label("other"), do: gettext("Other format")
  def format_label(key), do: CabWeb.EventFormat.format_name(key)

  @doc "A club's format or language, with the club's own words for other."
  def format_label("other", text) when is_binary(text) and text != "", do: text
  def format_label(value, _text), do: format_label(value)
  def language_label("other", text) when is_binary(text) and text != "", do: text
  def language_label(value, _text), do: language_label(value)

  def language_label("uk"), do: gettext("Ukrainian")
  def language_label("en"), do: gettext("English")
  def language_label(_), do: gettext("Other language")

  def audience_label("school"), do: gettext("School students")
  def audience_label("university"), do: gettext("University students")
  def audience_label(_), do: gettext("Open to all")

  @doc "An event's language: its name from the list, or the name given for other."
  def event_language(%{language: "other", language_other: name}) when name not in [nil, ""],
    do: name

  def event_language(%{language: nil}), do: nil
  def event_language(%{language: code}), do: language_label(code)

  def event_meta(event) do
    [kind_label(event.kind), event.city, event.format, event_language(event)]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(", ")
  end

  def month_name(n) do
    Enum.at(
      [
        gettext("January"),
        gettext("February"),
        gettext("March"),
        gettext("April"),
        pgettext("short month", "May"),
        gettext("June"),
        gettext("July"),
        gettext("August"),
        gettext("September"),
        gettext("October"),
        gettext("November"),
        gettext("December")
      ],
      n - 1
    )
  end

  def short_month(n) do
    Enum.at(
      [
        pgettext("short month", "Jan"),
        pgettext("short month", "Feb"),
        pgettext("short month", "Mar"),
        pgettext("short month", "Apr"),
        pgettext("short month", "May"),
        pgettext("short month", "Jun"),
        pgettext("short month", "Jul"),
        pgettext("short month", "Aug"),
        pgettext("short month", "Sep"),
        pgettext("short month", "Oct"),
        pgettext("short month", "Nov"),
        pgettext("short month", "Dec")
      ],
      n - 1
    )
  end

  @doc "An event's day, or its first and last day when it runs longer."
  def event_dates(%{starts_on: first, ends_on: last}) do
    if last && Date.compare(last, first) == :gt,
      do: "#{long_date(first)} - #{long_date(last)}",
      else: long_date(first)
  end

  def long_date(nil), do: gettext("Draft")
  def long_date(%DateTime{} = at), do: long_date(DateTime.to_date(at))
  def long_date(%Date{} = d), do: "#{d.day} #{date_month(d.month)} #{d.year}"

  # the month as it reads inside a date (in some languages a different
  # form from the month's own name)
  defp date_month(n) do
    Enum.at(
      [
        pgettext("in a date", "January"),
        pgettext("in a date", "February"),
        pgettext("in a date", "March"),
        pgettext("in a date", "April"),
        pgettext("in a date", "May"),
        pgettext("in a date", "June"),
        pgettext("in a date", "July"),
        pgettext("in a date", "August"),
        pgettext("in a date", "September"),
        pgettext("in a date", "October"),
        pgettext("in a date", "November"),
        pgettext("in a date", "December")
      ],
      n - 1
    )
  end

  @words_per_minute 200

  @doc "Minutes to read an HTML body at #{@words_per_minute} words a minute, rounded up; at least one."
  def read_minutes(body) do
    words = length(String.split(Public.News.Html.text(body)))
    max(1, div(words + @words_per_minute - 1, @words_per_minute))
  end

  def reading_time(body) do
    n = read_minutes(body)
    ngettext("%{count} min read", "%{count} min read", n)
  end

  @doc """
  A post's excerpt for its card: its summary, else its body's first
  paragraph as plain text, cut at a word.
  """
  def excerpt(%{summary: summary}) when is_binary(summary) and summary != "", do: summary
  def excerpt(%{body: body}), do: body |> Public.News.Html.first_paragraph() |> cut(220)

  defp cut(text, max) do
    if String.length(text) <= max do
      text
    else
      text |> String.slice(0, max) |> String.replace(~r/\s+\S*$/, "") |> Kernel.<>("...")
    end
  end

  def display_name(user),
    do: Cab.Accounts.User.display_name(user, Gettext.get_locale(PublicWeb.Gettext))

  def initials(user) do
    user
    |> display_name()
    |> String.split()
    |> Enum.take(2)
    |> Enum.map_join(&String.first/1)
    |> String.upcase()
  end

  defp pad(n) when n < 10, do: "0#{n}"
  defp pad(n), do: "#{n}"
end
