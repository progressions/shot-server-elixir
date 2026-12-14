defmodule ShotElixir.Guardian do
  use Guardian, otp_app: :shot_elixir

  require Logger
  alias ShotElixir.Accounts

  def subject_for_token(user, _claims) do
    {:ok, to_string(user.id)}
  end

  # Handle Elixir-generated tokens with sub field (must match before legacy Rails clause)
  def resource_from_claims(%{"sub" => id, "jti" => jti})
      when is_binary(id) and is_binary(jti) do
    case Accounts.get_user_basic(id) do
      nil ->
        {:error, :user_not_found}

      user ->
        # Verify JTI matches for revocation support
        if not is_nil(user.jti) and user.jti == jti do
          {:ok, user}
        else
          {:error, :token_revoked}
        end
    end
  end

  # Handle legacy Rails JWT format with nested user data (tokens without "sub")
  def resource_from_claims(%{"jti" => jti, "user" => user_data} = _claims)
      when is_map(user_data) do
    email = user_data["email"] || user_data[:email]

    case Accounts.get_user_by_email(email) do
      nil ->
        Logger.debug("Guardian: user not found for email #{inspect(email)}")
        {:error, :user_not_found}

      user ->
        if is_nil(user.jti) or user.jti == jti do
          {:ok, user}
        else
          {:error, :token_revoked}
        end
    end
  end

  def resource_from_claims(_claims) do
    {:error, :invalid_claims}
  end

  def build_claims(claims, user, _opts) do
    claims =
      claims
      |> Map.put("jti", user.jti)
      |> Map.put("user", %{
        id: user.id,
        email: user.email,
        admin: user.admin,
        first_name: user.first_name,
        last_name: user.last_name,
        gamemaster: user.gamemaster,
        current_campaign: user.current_campaign_id,
        created_at: user.created_at,
        updated_at: user.updated_at
      })

    {:ok, claims}
  end
end
