defmodule CabWeb.NameDialogTest do
  @moduledoc """
  The once-only name question: over every page for an account that has
  not answered it (right after the first sign-in, and once for every
  account made before it); answered or kept, it is gone. The English
  name shows on pages in English; Account settings edit both names.
  """
  use CabWeb.ConnCase, async: true

  import Cab.Fixtures
  import Phoenix.LiveViewTest

  alias Cab.Accounts.User
  alias Cab.Repo

  defp log_in(conn, user), do: init_test_session(conn, %{user_id: user.id})

  # an engine where the person has no history yet
  setup do
    Req.Test.stub(Core.Engine, fn conn ->
      data =
        case conn.request_path do
          "/api/users/schedule" -> %{"as_adjudicator" => [], "as_player" => []}
          "/api/users/history" -> %{"as_adjudicator" => [], "as_player" => []}
          "/api/users/" <> _stats -> nil
          _other -> []
        end

      Req.Test.json(conn, %{"status" => "success", "data" => data})
    end)

    :ok
  end

  test "an account that has not answered sees it on every page, until it answers",
       %{conn: conn} do
    user = user_fixture(%{name: "olena-from-google", name_confirmed_at: nil})

    # a plain page and a live one
    assert conn |> log_in(user) |> get(~p"/clubs") |> html_response(200) =~ ~s(id="name-dialog")
    {:ok, _view, html} = conn |> log_in(user) |> live(~p"/spars")
    assert html =~ ~s(id="name-dialog")
    assert html =~ ~s(value="olena-from-google")

    # a name with nothing visible is refused; still asked
    refused =
      conn
      |> log_in(user)
      |> put_req_header("referer", "http://www.example.com/spars")
      |> post(~p"/account/name", %{name: " ", name_en: ""})

    assert redirected_to(refused) == "/spars"
    assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "Your name"
    assert Repo.get!(User, user.id).name_confirmed_at == nil

    # answered: back where it was asked, and not asked again
    answered =
      conn
      |> log_in(user)
      |> put_req_header("referer", "http://www.example.com/spars?status=open")
      |> post(~p"/account/name", %{name: "Olena Koval", name_en: "Olena Koval EN"})

    assert redirected_to(answered) == "/spars?status=open"
    saved = Repo.get!(User, user.id)
    assert {saved.name, saved.name_en} == {"Olena Koval", "Olena Koval EN"}
    assert %DateTime{} = saved.name_confirmed_at
    refute conn |> log_in(user) |> get(~p"/clubs") |> html_response(200) =~ ~s(id="name-dialog")
  end

  test "kept as it is, it is not asked again; another site's referer goes home",
       %{conn: conn} do
    user = user_fixture(%{name: "Petro", name_confirmed_at: nil})

    kept =
      conn
      |> log_in(user)
      |> put_req_header("referer", "https://elsewhere.example.org/phish")
      |> post(~p"/account/name/keep")

    assert redirected_to(kept) == "/"
    assert Repo.get!(User, user.id).name == "Petro"
    refute conn |> log_in(user) |> get(~p"/clubs") |> html_response(200) =~ ~s(id="name-dialog")
  end

  test "visitors and people who answered never see it", %{conn: conn} do
    refute conn |> get(~p"/clubs") |> html_response(200) =~ ~s(id="name-dialog")
    answered = user_fixture()

    refute conn |> log_in(answered) |> get(~p"/clubs") |> html_response(200) =~
             ~s(id="name-dialog")
  end

  test "English pages show the English name; Account settings edit both", %{conn: conn} do
    user = user_fixture(%{name: "O. Koval", name_en: "Olena Koval"})

    en =
      conn
      |> put_req_cookie(CabWeb.Locale.cookie(), "en")
      |> log_in(user)
      |> get(~p"/me")
      |> html_response(200)

    assert en =~ "Olena Koval"

    uk =
      conn
      |> put_req_cookie(CabWeb.Locale.cookie(), "uk")
      |> log_in(user)
      |> get(~p"/me")
      |> html_response(200)

    assert uk =~ "O. Koval"
    refute uk =~ "Olena Koval"

    page = conn |> log_in(user) |> get(~p"/account") |> html_response(200)
    assert page =~ ~s(name="name_en")

    conn
    |> log_in(user)
    |> post(~p"/account", %{name: "O. Koval", name_en: "Olena K."})

    assert Repo.get!(User, user.id).name_en == "Olena K."
  end
end
