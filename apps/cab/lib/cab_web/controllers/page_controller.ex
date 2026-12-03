defmodule CabWeb.PageController do
  use CabWeb, :controller

  alias Cab.{Clubs, Events}

  # GET /clubs - the clubs directory with each club's next event, the
  # same for everyone, with the public site's filters (city, format,
  # language, audience); signed in, a banner points at an event open in
  # one of my clubs
  def clubs(conn, params) do
    all = Clubs.list_clubs()
    clubs = Clubs.filter(all, params)
    next = Events.next_by_club(clubs)

    open_club =
      case conn.assigns.current_user do
        nil -> nil
        user -> find_open_club(Clubs.list_user_memberships(user), next)
      end

    render(conn, :clubs,
      clubs: clubs,
      all_clubs: all,
      cities: all |> Clubs.city_counts() |> Map.keys() |> Enum.sort(),
      filters: Map.take(params, ~w(city format language audience)),
      member_counts: Clubs.member_counts(Enum.map(clubs, & &1.id)),
      tonight: next,
      open_club: open_club,
      page_title: gettext("Clubs")
    )
  end

  # GET /policy - how cab handles personal data
  def policy(conn, _params), do: legal(conn, "policy", gettext("Policy"))

  # GET /terms - the terms of use
  def terms(conn, _params), do: legal(conn, "terms", gettext("Terms"))

  # GET /privacy - the policy's old address
  def privacy_moved(conn, _params), do: redirect(conn, to: ~p"/policy")

  # The first of my clubs with an event open right now (registration
  # or running), for the banner above the directory.
  defp find_open_club(memberships, next) do
    Enum.find_value(memberships, fn membership ->
      case membership.status == "approved" && next[membership.club_id] do
        {_session, stage, _rooms} when stage in [:signup, :running] -> membership.club
        _ -> nil
      end
    end)
  end

  # Policy and Terms are the deployment's documents, not cab's: one
  # Markdown file per language in the configured legal_dir, read on each
  # request so an edit shows without a release; a language without its
  # own copy gets English, and a deployment without them answers 404.
  defp legal(conn, doc, title) do
    dir = Application.get_env(:cab, :legal_dir)

    markdown =
      dir &&
        [Gettext.get_locale(CabWeb.Gettext), "en"]
        |> Enum.map(&Path.join([dir, &1, doc <> ".md"]))
        |> Enum.find_value(&(File.exists?(&1) && File.read!(&1)))

    if markdown,
      do:
        render(conn, :legal,
          doc: doc,
          body: Phoenix.HTML.raw(legal_html(markdown)),
          page_title: title
        ),
      else: raise(CabWeb.NotFoundError)
  end

  # MDEx drops raw HTML. The title and the line under it become the
  # document header, and [[...]] marks a detail still to be filled in.
  defp legal_html(markdown) do
    markdown
    |> MDEx.to_html!()
    |> String.replace(
      ~r{\A\s*<h1>(.*?)</h1>\s*<p>(.*?)</p>}s,
      ~s(<header><h1>\\1</h1><p class="doc-meta">\\2</p></header>)
    )
    |> String.replace(~r/\[\[(.+?)\]\]/, ~s(<mark class="todo">[\\1]</mark>))
  end
end
