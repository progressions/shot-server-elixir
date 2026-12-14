defmodule ShotElixirWeb.Plugs.CacheBodyReader do
  @moduledoc """
  Custom Plug.Parsers body reader that caches the raw request body in
  `conn.assigns[:raw_body]` for webhook endpoints requiring HMAC signature
  verification, while avoiding memory overhead on standard API/upload routes.
  """

  def read_body(%Plug.Conn{request_path: "/api/v2/webhooks/" <> _} = conn, opts) do
    case Plug.Conn.read_body(conn, opts) do
      {:ok, body, conn} ->
        conn = update_in(conn.assigns[:raw_body], &((&1 || "") <> body))
        {:ok, body, conn}

      {:more, partial, conn} ->
        conn = update_in(conn.assigns[:raw_body], &((&1 || "") <> partial))
        {:more, partial, conn}

      other ->
        other
    end
  end

  def read_body(conn, opts) do
    Plug.Conn.read_body(conn, opts)
  end
end
