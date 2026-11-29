defmodule PublicWeb.IconTest do
  @moduledoc """
  The site's tab icon: the tenant name's monogram at /icon.svg, or the
  tenant's own static/icon.svg when it has one.
  """
  use PublicWeb.ConnCase

  test "GET /icon.svg is the tenant name's first two letters", %{conn: conn} do
    conn = get(conn, "/icon.svg")
    initials = Ui.Monogram.initials(Public.Tenant.get(:name))
    assert String.length(initials) == 2
    assert response(conn, 200) == Ui.Monogram.svg(initials)
    assert response_content_type(conn, :svg) =~ "image/svg+xml"
    assert get_resp_header(conn, "set-cookie") == []
  end

  test "pages link the monogram, or the tenant's own icon", %{conn: conn} do
    previous = Application.get_env(:ui, :tenant_dir)
    tenant = Path.join(System.tmp_dir!(), "public-icon-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(tenant, "static"))
    Application.put_env(:ui, :tenant_dir, tenant)

    on_exit(fn ->
      Application.put_env(:ui, :tenant_dir, previous)
      File.rm_rf!(tenant)
    end)

    assert conn |> get("/") |> html_response(200) =~
             ~s(<link rel="icon" type="image/svg+xml" href="/icon.svg">)

    File.write!(Path.join(tenant, "static/icon.svg"), "<svg/>")

    assert build_conn() |> get("/") |> html_response(200) =~
             ~r{<link rel="icon" type="image/svg\+xml" href="/tenant/icon\.svg\?v=\d+">}
  end
end
