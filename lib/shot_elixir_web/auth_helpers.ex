defmodule ShotElixirWeb.AuthHelpers do
  @moduledoc """
  Shared authentication helpers for generating JWT tokens and formatting user responses.
  Used by SessionsController, OtpController, and other authentication flows.
  """

  alias ShotElixir.Accounts
  alias ShotElixir.Guardian

  @doc """
  Generates a JWT token and user JSON response for authentication.
  Returns {token, user_json} tuple.
  """
  def generate_auth_response(user) do
    {:ok, user} = Accounts.ensure_jti(user)
    jti = claims_jti(user)
    image_url = get_image_url(user)
    now = System.system_time(:second)

    jwt_payload = %{
      "jti" => jti,
      "user" => %{
        "email" => user.email,
        "admin" => user.admin,
        "first_name" => user.first_name,
        "last_name" => user.last_name,
        "gamemaster" => user.gamemaster,
        "current_campaign" => user.current_campaign_id,
        "created_at" => format_datetime_rails(user.created_at),
        "updated_at" => format_datetime_rails(user.updated_at),
        "image_url" => image_url
      },
      "sub" => user.id,
      "scp" => "user",
      "aud" => nil,
      "iat" => now,
      # 7 days expiry like Rails
      "exp" => now + 7 * 24 * 60 * 60
    }

    {:ok, token, _claims} = Guardian.encode_and_sign(user, jwt_payload)

    user_json = render_user(user)

    {token, user_json}
  end

  @doc """
  Renders a user struct as a JSON-compatible map.
  """
  def render_user(user) do
    %{
      id: user.id,
      first_name: user.first_name,
      last_name: user.last_name,
      email: user.email,
      created_at: NaiveDateTime.to_iso8601(user.created_at),
      updated_at: NaiveDateTime.to_iso8601(user.updated_at),
      avatar_url: nil,
      admin: user.admin,
      gamemaster: user.gamemaster,
      current_campaign_id: user.current_campaign_id,
      name: user.name,
      active: user.active,
      pending_invitation_id: nil
    }
  end

  @doc """
  Returns the persisted JTI (JWT ID) for the given user.
  """
  def claims_jti(user) do
    user.jti || Ecto.UUID.generate()
  end

  @doc """
  Gets the image URL for a user.
  """
  def get_image_url(user) do
    Map.get(user, :image_url)
  end

  @doc """
  Formats a datetime to match Rails format: "2022-12-30 19:10:13 UTC"
  """
  def format_datetime_rails(datetime) do
    datetime
    |> NaiveDateTime.to_string()
    |> String.replace("T", " ")
    |> Kernel.<>(" UTC")
  end

  @doc """
  Gets the client IP address from the connection.
  Prefers trusted Fly-Client-IP header on Fly.io, then the rightmost proxy entry in
  X-Forwarded-For (ignoring client-spoofed leftmost entries), falling back to remote_ip.
  """
  def get_client_ip(conn) do
    case Plug.Conn.get_req_header(conn, "fly-client-ip") do
      [fly_ip | _] when fly_ip != "" ->
        String.trim(fly_ip)

      _ ->
        case Plug.Conn.get_req_header(conn, "x-forwarded-for") do
          [forwarded | _] when forwarded != "" ->
            forwarded
            |> String.split(",")
            |> List.last()
            |> String.trim()

          _ ->
            conn.remote_ip
            |> :inet.ntoa()
            |> to_string()
        end
    end
  end
end
