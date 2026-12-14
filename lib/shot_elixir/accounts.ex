defmodule ShotElixir.Accounts do
  @moduledoc """
  The Accounts context.
  """

  import Ecto.Query, warn: false
  alias ShotElixir.Repo
  alias ShotElixir.Accounts.User
  alias ShotElixir.ImageLoader
  alias ShotElixir.Slug

  def list_users do
    User
    |> Repo.all()
    |> Repo.preload([:image_positions])
  end

  def list_campaign_users(params \\ %{}, _current_user \\ nil) do
    # Get pagination parameters - handle both string and integer params, clamped safely
    per_page = parse_positive_int(params["per_page"], 15, 100)
    page = parse_positive_int(params["page"], 1, 10_000)

    offset = (page - 1) * per_page

    # Base query
    query =
      from(u in User)

    # Apply basic filters
    query =
      if params["id"] do
        from u in query, where: u.id == ^params["id"]
      else
        query
      end

    query =
      if params["ids"] do
        ids = parse_ids(params["ids"])
        from u in query, where: u.id in ^ids
      else
        query
      end

    query =
      if params["search"] do
        search_term = "%#{params["search"]}%"

        from u in query,
          where: ilike(u.first_name, ^search_term) or ilike(u.last_name, ^search_term)
      else
        query
      end

    query =
      if params["email"] do
        email_term = "%#{params["email"]}%"
        from u in query, where: ilike(u.email, ^email_term)
      else
        query
      end

    # Visibility filtering
    query = apply_visibility_filter(query, params)
    query = apply_at_a_glance_filter(query, params)

    # Character filtering
    query =
      if params["character_id"] && params["character_id"] != "" do
        character_id = params["character_id"]

        from u in query,
          join: c in "characters",
          on: c.user_id == u.id,
          where: c.id == type(^character_id, :binary_id)
      else
        query
      end

    # Campaign filtering - include both members and owner
    query =
      if params["campaign_id"] && params["campaign_id"] != "" do
        campaign_id = params["campaign_id"]

        from u in query,
          left_join: cm in "campaign_memberships",
          on: cm.user_id == u.id,
          left_join: camp in "campaigns",
          on: camp.user_id == u.id,
          where:
            cm.campaign_id == type(^campaign_id, :binary_id) or
              camp.id == type(^campaign_id, :binary_id),
          distinct: u.id
      else
        query
      end

    # Apply sorting
    query = apply_sorting(query, params)

    # Get total count for pagination (separate query to avoid DISTINCT/ORDER BY issues)
    count_query = from(u in User)

    # Apply same filters to count query
    count_query =
      if params["id"] do
        from u in count_query, where: u.id == ^params["id"]
      else
        count_query
      end

    count_query =
      if params["ids"] do
        ids = parse_ids(params["ids"])
        from u in count_query, where: u.id in ^ids
      else
        count_query
      end

    count_query =
      if params["search"] do
        search_term = "%#{params["search"]}%"

        from u in count_query,
          where: ilike(u.first_name, ^search_term) or ilike(u.last_name, ^search_term)
      else
        count_query
      end

    count_query =
      if params["email"] do
        email_term = "%#{params["email"]}%"
        from u in count_query, where: ilike(u.email, ^email_term)
      else
        count_query
      end

    count_query = apply_visibility_filter(count_query, params)
    count_query = apply_at_a_glance_filter(count_query, params)

    count_query =
      if params["character_id"] && params["character_id"] != "" do
        character_id = params["character_id"]

        from u in count_query,
          join: c in "characters",
          on: c.user_id == u.id,
          where: c.id == type(^character_id, :binary_id)
      else
        count_query
      end

    count_query =
      if params["campaign_id"] && params["campaign_id"] != "" do
        campaign_id = params["campaign_id"]

        from u in count_query,
          left_join: cm in "campaign_memberships",
          on: cm.user_id == u.id,
          left_join: camp in "campaigns",
          on: camp.user_id == u.id,
          where:
            cm.campaign_id == type(^campaign_id, :binary_id) or
              camp.id == type(^campaign_id, :binary_id),
          distinct: u.id
      else
        count_query
      end

    total_count = Repo.aggregate(count_query, :count, :id)

    # Apply pagination
    users =
      query
      |> limit(^per_page)
      |> offset(^offset)
      |> Repo.all()
      |> Repo.preload([:image_positions])

    # Load image URLs for all users efficiently
    users_with_images = ImageLoader.load_image_urls(users, "User")

    # Return users with pagination metadata
    %{
      users: users_with_images,
      meta: %{
        current_page: page,
        per_page: per_page,
        total_count: total_count,
        total_pages: div(total_count + per_page - 1, per_page)
      },
      is_autocomplete: params["autocomplete"] == "true" || params["autocomplete"] == true
    }
  end

  defp apply_visibility_filter(query, params) do
    case params["visibility"] do
      "hidden" ->
        from u in query, where: u.active == false

      "all" ->
        query

      _ ->
        # Default to visible (active) only
        from u in query, where: u.active == true
    end
  end

  defp apply_at_a_glance_filter(query, params) do
    case at_a_glance_param(params) do
      "true" ->
        from u in query, where: u.at_a_glance == true

      true ->
        from u in query, where: u.at_a_glance == true

      _ ->
        query
    end
  end

  defp at_a_glance_param(params) do
    Map.get(params, "at_a_glance")
  end

  defp parse_ids(ids_param) when is_binary(ids_param) do
    ids_param
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp parse_ids(ids_param) when is_list(ids_param), do: ids_param
  defp parse_ids(_), do: []

  defp apply_sorting(query, params) do
    sort = params["sort"] || "created_at"
    order = if String.downcase(params["order"] || "") == "asc", do: :asc, else: :desc

    case sort do
      "name" ->
        order_by(query, [u], [
          {^order, fragment("LOWER(?)", u.last_name)},
          {^order, fragment("LOWER(?)", u.first_name)},
          {:asc, u.id}
        ])

      "first_name" ->
        order_by(query, [u], [
          {^order, fragment("LOWER(?)", u.first_name)},
          {^order, fragment("LOWER(?)", u.last_name)},
          {:asc, u.id}
        ])

      "last_name" ->
        order_by(query, [u], [
          {^order, fragment("LOWER(?)", u.last_name)},
          {^order, fragment("LOWER(?)", u.first_name)},
          {:asc, u.id}
        ])

      "email" ->
        order_by(query, [u], [
          {^order, fragment("LOWER(?)", u.email)},
          {:asc, u.id}
        ])

      "created_at" ->
        order_by(query, [u], [{^order, u.created_at}, {:asc, u.id}])

      "updated_at" ->
        order_by(query, [u], [{^order, u.updated_at}, {:asc, u.id}])

      _ ->
        order_by(query, [u], desc: u.created_at, asc: u.id)
    end
  end

  def get_user!(id) do
    id = Slug.extract_uuid(id)

    Repo.get!(User, id)
    |> Repo.preload([:image_positions])
    |> ImageLoader.load_image_url("User")
  end

  def get_user(id) do
    id = Slug.extract_uuid(id)

    case Repo.get(User, id) do
      nil ->
        nil

      user ->
        user
        |> Repo.preload([:image_positions])
        |> ImageLoader.load_image_url("User")
    end
  end

  @doc """
  Lightweight user lookup without preloading image_positions or ActiveStorage image URLs.
  Intended for authentication pipelines (Guardian, WebSocket connect) where only user fields
  and credentials/campaign context are needed.
  """
  def get_user_basic(id) do
    id = Slug.extract_uuid(id)
    Repo.get(User, id)
  end

  def get_user_by_email(email) when is_binary(email) do
    Repo.get_by(User, email: email)
  end

  def get_user_by_jti(jti) when is_binary(jti) do
    Repo.get_by(User, jti: jti)
  end

  def get_user_by_confirmation_token(token) when is_binary(token) do
    Repo.get_by(User, confirmation_token: token)
  end

  def confirm_user(%User{} = user) do
    user
    |> User.confirmation_changeset(%{
      confirmation_token: nil,
      confirmation_sent_at: nil,
      confirmed_at: NaiveDateTime.utc_now()
    })
    |> Repo.update()
  end

  def create_user(attrs \\ %{}) do
    %User{}
    |> User.registration_changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Creates a user from public registration parameters (disallowing :admin and :current_campaign_id).
  """
  def register_user(attrs \\ %{}) do
    %User{}
    |> User.public_registration_changeset(attrs)
    |> Repo.insert()
  end

  def ensure_jti(%User{jti: jti} = user) when is_binary(jti) and jti != "" do
    {:ok, user}
  end

  def ensure_jti(%User{} = user) do
    revoke_user_tokens(user)
  end

  def revoke_user_tokens(%User{} = user) do
    new_jti = :crypto.strong_rand_bytes(32) |> Base.url_encode64()

    user
    |> Ecto.Changeset.change(jti: new_jti)
    |> Repo.update()
  end

  def update_user(%User{} = user, attrs, opts \\ []) do
    admin? = Keyword.get(opts, :admin, false)
    actor = Keyword.get(opts, :actor, user)

    base_changeset =
      if admin? do
        User.admin_update_changeset(user, attrs)
      else
        User.update_changeset(user, attrs)
      end

    enforce_campaign_access? = Keyword.has_key?(opts, :actor) and not admin?

    changeset =
      validate_campaign_access_change(base_changeset, user, not enforce_campaign_access?)

    case Repo.update(changeset) do
      {:ok, updated_user} ->
        # Sync character ownership if character_ids is provided
        character_ids = Map.get(attrs, "character_ids", Map.get(attrs, :character_ids, :not_set))

        if character_ids != :not_set do
          sync_user_characters(updated_user, character_ids, admin?: admin?, actor: actor)
        end

        # Broadcast user updates and return the preloaded user
        preloaded_user = broadcast_user_update(updated_user)
        {:ok, preloaded_user}

      error ->
        error
    end
  end

  defp validate_campaign_access_change(changeset, _user, true), do: changeset

  defp validate_campaign_access_change(changeset, user, false) do
    case Ecto.Changeset.get_change(changeset, :current_campaign_id) do
      nil ->
        changeset

      campaign_id ->
        if user_can_access_campaign?(user.id, campaign_id) do
          changeset
        else
          Ecto.Changeset.add_error(changeset, :current_campaign_id, "is not accessible")
        end
    end
  end

  defp user_can_access_campaign?(user_id, campaign_id) do
    alias ShotElixir.Campaigns.{Campaign, CampaignMembership}

    with {:ok, campaign_uuid} <- Ecto.UUID.cast(campaign_id) do
      owns_campaign? =
        Repo.exists?(from c in Campaign, where: c.id == ^campaign_uuid and c.user_id == ^user_id)

      owns_campaign? or
        Repo.exists?(
          from cm in CampaignMembership,
            where: cm.campaign_id == ^campaign_uuid and cm.user_id == ^user_id
        )
    else
      _ -> false
    end
  end

  # Syncs user character ownership to match the provided character_ids list.
  # Only modifies characters within campaigns accessible to the user, and prevents
  # non-admin/non-GM users from claiming characters owned by another user.
  defp sync_user_characters(user, character_ids, opts) when is_list(character_ids) do
    alias ShotElixir.Campaigns.{Campaign, CampaignMembership}
    alias ShotElixir.Characters.Character

    admin? = Keyword.get(opts, :admin?, false)
    actor = Keyword.get(opts, :actor, user)

    # Get current character_ids owned by this user
    current_character_ids =
      from(c in Character, where: c.user_id == ^user.id, select: c.id)
      |> Repo.all()
      |> Enum.map(&to_string/1)

    # Normalize incoming valid UUID character_ids to strings
    new_character_ids =
      character_ids
      |> Enum.map(&to_string/1)
      |> Enum.filter(&match?({:ok, _}, Ecto.UUID.cast(&1)))

    to_add = new_character_ids -- current_character_ids
    to_remove = current_character_ids -- new_character_ids

    if Enum.any?(to_remove) do
      from(c in Character, where: c.id in ^to_remove and c.user_id == ^user.id)
      |> Repo.update_all(set: [user_id: nil])
    end

    if Enum.any?(to_add) do
      accessible_campaign_ids =
        from(c in Campaign,
          left_join: cm in CampaignMembership,
          on: cm.campaign_id == c.id and cm.user_id == ^user.id,
          where: c.user_id == ^user.id or cm.user_id == ^user.id,
          select: c.id
        )
        |> Repo.all()
        |> Enum.uniq()

      add_query =
        if admin? do
          from(c in Character,
            where: c.id in ^to_add and c.campaign_id in ^accessible_campaign_ids
          )
        else
          actor_owned_campaign_ids =
            from(c in Campaign, where: c.user_id == ^actor.id, select: c.id)
            |> Repo.all()

          from(c in Character,
            where:
              c.id in ^to_add and
                c.campaign_id in ^accessible_campaign_ids and
                (is_nil(c.user_id) or c.user_id == ^user.id or
                   c.campaign_id in ^actor_owned_campaign_ids)
          )
        end

      Repo.update_all(add_query, set: [user_id: user.id])
    end

    user
  end

  defp sync_user_characters(user, _, _opts), do: user

  @doc """
  Broadcasts user updates to all campaigns the user is associated with.
  Returns the user with preloaded associations.
  """
  def broadcast_user_update(%User{} = user) do
    # Preload associations and image data for complete user representation
    user =
      user
      |> Repo.preload([
        :campaigns,
        :player_campaigns,
        :image_positions,
        :current_campaign
      ])

    # Get serialized user data using the view
    serialized_user = ShotElixirWeb.Api.V2.UserView.render("show.json", %{user: user})

    # Broadcast to all campaigns the user owns (as gamemaster)
    Enum.each(user.campaigns, fn campaign ->
      Phoenix.PubSub.broadcast(
        ShotElixir.PubSub,
        "campaign:#{campaign.id}",
        {:campaign_broadcast, %{"user" => serialized_user}}
      )
    end)

    # Broadcast to all campaigns the user is a member of (as player)
    Enum.each(user.player_campaigns, fn campaign ->
      Phoenix.PubSub.broadcast(
        ShotElixir.PubSub,
        "campaign:#{campaign.id}",
        {:campaign_broadcast, %{"user" => serialized_user}}
      )
    end)

    user
  end

  def delete_user(%User{} = user) do
    user
    |> Ecto.Changeset.change(active: false)
    |> Repo.update()
  end

  def change_user(%User{} = user, attrs \\ %{}) do
    User.changeset(user, attrs)
  end

  @lockout_duration_seconds 900

  def authenticate_user(email, password) do
    user = get_user_by_email(email)

    cond do
      user && account_currently_locked?(user) ->
        Bcrypt.no_user_verify()
        {:error, :invalid_credentials}

      user && User.verify_password(user, password) ->
        if user.failed_attempts > 0 or not is_nil(user.locked_at) do
          unlock_user(user)
        else
          {:ok, user}
        end

      user ->
        increment_failed_attempts(user)
        {:error, :invalid_credentials}

      true ->
        # Prevent timing attacks
        Bcrypt.no_user_verify()
        {:error, :invalid_credentials}
    end
  end

  defp account_currently_locked?(%User{locked_at: nil}), do: false

  defp account_currently_locked?(%User{locked_at: locked_at}) do
    NaiveDateTime.diff(NaiveDateTime.utc_now(), locked_at, :second) < @lockout_duration_seconds
  end

  def set_current_campaign(%User{} = user, campaign_id) do
    result =
      user
      |> Ecto.Changeset.change(current_campaign_id: campaign_id)
      |> Repo.update()

    # Track campaign activation milestone
    case result do
      {:ok, updated_user} when not is_nil(campaign_id) ->
        # Only track if this is the first time activating a campaign
        progress = ShotElixir.Onboarding.ensure_onboarding_progress!(updated_user)

        if progress.first_campaign_activated_at == nil do
          ShotElixir.Onboarding.update_progress(
            progress,
            %{first_campaign_activated_at: DateTime.utc_now()}
          )
        end

        {:ok, updated_user}

      result ->
        result
    end
  end

  def lock_user(%User{} = user) do
    user
    |> Ecto.Changeset.change(locked_at: NaiveDateTime.utc_now())
    |> Repo.update()
  end

  def unlock_user(%User{} = user) do
    user
    |> Ecto.Changeset.change(locked_at: nil, failed_attempts: 0)
    |> Repo.update()
  end

  def increment_failed_attempts(%User{} = user) do
    attempts = user.failed_attempts + 1

    changes =
      if attempts >= 5 do
        %{failed_attempts: attempts, locked_at: NaiveDateTime.utc_now()}
      else
        %{failed_attempts: attempts}
      end

    user
    |> Ecto.Changeset.change(changes)
    |> Repo.update()
  end

  def generate_auth_token(user) do
    ShotElixir.Guardian.encode_and_sign(user)
  end

  def validate_token(token) do
    with {:ok, claims} <- ShotElixir.Guardian.decode_and_verify(token),
         {:ok, verified_user} <- ShotElixir.Guardian.resource_from_claims(claims) do
      case get_user(verified_user.id) do
        nil -> {:error, :user_not_found}
        user -> {:ok, user}
      end
    end
  end

  def generate_confirmation_token(%User{} = user) do
    token = :crypto.strong_rand_bytes(32) |> Base.url_encode64()

    user
    |> User.confirmation_changeset(%{
      confirmation_token: token,
      confirmation_sent_at: NaiveDateTime.utc_now()
    })
    |> Repo.update()
  end

  def generate_reset_password_token(%User{} = user) do
    token = :crypto.strong_rand_bytes(32) |> Base.url_encode64()

    user
    |> Ecto.Changeset.change(
      reset_password_token: token,
      reset_password_sent_at: NaiveDateTime.utc_now()
    )
    |> Repo.update()
  end

  def get_user_by_reset_password_token(token) when is_binary(token) do
    Repo.get_by(User, reset_password_token: token)
  end

  def reset_password(%User{} = user, password) do
    user
    |> User.password_changeset(%{password: password})
    |> Ecto.Changeset.change(
      reset_password_token: nil,
      reset_password_sent_at: nil
    )
    |> Repo.update()
  end

  @doc """
  Changes the user's password after verifying the current password.
  Returns {:ok, user} on success, {:error, :invalid_current_password} if current password is wrong,
  or {:error, changeset} if new password validation fails.
  """
  def change_password(%User{} = user, current_password, new_password) do
    if User.verify_password(user, current_password) do
      user
      |> User.password_changeset(%{password: new_password})
      |> Repo.update()
    else
      {:error, :invalid_current_password}
    end
  end

  # OTP Passwordless Login Functions
  @otp_expiry_minutes 10

  @doc """
  Generates a 6-digit OTP code and magic link token for passwordless login.
  Both are stored in reset_password_token as "code|magic_token".
  Returns {:ok, user, otp_code, magic_token} on success.
  """
  def generate_otp_code(%User{} = user) do
    # Generate cryptographically secure 6-digit code
    otp_code =
      :crypto.strong_rand_bytes(4)
      |> :binary.decode_unsigned()
      |> rem(1_000_000)
      |> Integer.to_string()
      |> String.pad_leading(6, "0")

    # Generate cryptographically secure magic link token
    magic_token = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

    # Store both in reset_password_token field
    case user
         |> Ecto.Changeset.change(
           reset_password_token: "#{otp_code}|#{magic_token}",
           reset_password_sent_at: NaiveDateTime.utc_now()
         )
         |> Repo.update() do
      {:ok, updated_user} ->
        {:ok, updated_user, otp_code, magic_token}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Verifies an OTP code for the given email.
  Returns {:ok, user} if valid, {:error, reason} otherwise.
  """
  def verify_otp_code(email, code) when is_binary(email) and is_binary(code) do
    case get_user_by_email(email) do
      nil ->
        {:error, :invalid_code}

      user ->
        verify_otp_for_user(user, code)
    end
  end

  defp verify_otp_for_user(user, code) do
    case user.reset_password_token do
      nil ->
        {:error, :invalid_code}

      token_data ->
        case String.split(token_data, "|") do
          [stored_code, _magic_token] ->
            cond do
              otp_expired?(user.reset_password_sent_at) ->
                {:error, :expired}

              # Use constant-time comparison to prevent timing attacks
              not Plug.Crypto.secure_compare(stored_code, code) ->
                {:error, :invalid_code}

              true ->
                {:ok, user}
            end

          _ ->
            {:error, :invalid_code}
        end
    end
  end

  @doc """
  Verifies a magic link token.
  Returns {:ok, user} if valid, {:error, reason} otherwise.
  """
  def verify_magic_token(token) when is_binary(token) do
    # Find user by matching the magic token portion
    query =
      from u in User,
        where: fragment("split_part(?, '|', 2) = ?", u.reset_password_token, ^token)

    case Repo.one(query) do
      nil ->
        {:error, :invalid_token}

      user ->
        if otp_expired?(user.reset_password_sent_at) do
          {:error, :expired}
        else
          {:ok, user}
        end
    end
  end

  @doc """
  Clears the OTP code after successful verification.
  """
  def clear_otp_code(%User{} = user) do
    user
    |> Ecto.Changeset.change(
      reset_password_token: nil,
      reset_password_sent_at: nil
    )
    |> Repo.update()
  end

  defp otp_expired?(nil), do: true

  defp otp_expired?(sent_at) do
    expires_at = NaiveDateTime.add(sent_at, @otp_expiry_minutes * 60, :second)
    NaiveDateTime.compare(NaiveDateTime.utc_now(), expires_at) == :gt
  end

  # Discord Account Linking Functions

  @doc """
  Links a Discord account to a Chi War user.
  Returns {:ok, user} on success, {:error, changeset} on failure.
  """
  def link_discord(%User{} = user, discord_id, discord_username \\ nil)
      when is_integer(discord_id) do
    user
    |> User.discord_changeset(%{discord_id: discord_id, discord_username: discord_username})
    |> Repo.update()
  end

  @doc """
  Unlinks a Discord account from a Chi War user.
  Returns {:ok, user} on success, {:error, changeset} on failure.
  """
  def unlink_discord(%User{} = user) do
    user
    |> User.discord_changeset(%{discord_id: nil, discord_username: nil})
    |> Repo.update()
  end

  @doc """
  Gets a user by their Discord ID.
  Returns nil if no user is linked to that Discord account.
  """
  def get_user_by_discord_id(discord_id) when is_integer(discord_id) do
    Repo.get_by(User, discord_id: discord_id)
  end

  def get_user_by_discord_id(_), do: nil

  @doc """
  Sets the current character for a user (typically via Discord).
  Validates that the character belongs to the user before setting.
  Returns {:ok, user} on success, {:error, changeset} on failure.
  """
  def set_current_character(%User{} = user, character_id) do
    alias ShotElixir.Characters.Character

    cond do
      is_nil(character_id) ->
        user
        |> User.discord_changeset(%{current_character_id: nil})
        |> Repo.update()

      Repo.exists?(
        from c in Character,
          where: c.id == ^character_id and c.user_id == ^user.id
      ) ->
        user
        |> User.discord_changeset(%{current_character_id: character_id})
        |> Repo.update()

      true ->
        changeset =
          user
          |> User.discord_changeset(%{})
          |> Ecto.Changeset.add_error(
            :current_character_id,
            "does not belong to this user or does not exist"
          )

        {:error, changeset}
    end
  end

  @doc """
  Gets a user by Discord ID with current character preloaded.
  Returns nil if no user is linked to that Discord account.
  """
  def get_user_with_current_character(discord_id) when is_integer(discord_id) do
    User
    |> Repo.get_by(discord_id: discord_id)
    |> case do
      nil -> nil
      user -> Repo.preload(user, [:current_character, :current_campaign, :characters])
    end
  end

  def get_user_with_current_character(_), do: nil

  # CLI Authorization Functions

  alias ShotElixir.Accounts.CliAuthorizationCode
  alias ShotElixir.Accounts.CliSession

  @cli_auth_expiry_seconds 600

  @doc """
  Creates a new CLI authorization code.
  Returns {:ok, code_record} on success.
  """
  def create_cli_auth_code do
    code =
      :crypto.strong_rand_bytes(16)
      |> Base.encode16()
      |> String.downcase()

    expires_at = DateTime.add(DateTime.utc_now(), @cli_auth_expiry_seconds, :second)

    %CliAuthorizationCode{}
    |> CliAuthorizationCode.changeset(%{code: code, expires_at: expires_at})
    |> Repo.insert()
  end

  @doc """
  Gets a CLI authorization code by code string.
  Returns nil if not found or expired.
  """
  def get_cli_auth_code(code) when is_binary(code) do
    from(c in CliAuthorizationCode,
      where: c.code == ^code and c.expires_at > ^DateTime.utc_now()
    )
    |> Repo.one()
  end

  def get_cli_auth_code(_), do: nil

  @doc """
  Approves a CLI authorization code for a user.
  Returns {:ok, code_record} on success, {:error, reason} on failure.
  """
  def approve_cli_auth_code(code, %User{} = user) when is_binary(code) do
    case get_cli_auth_code(code) do
      nil ->
        {:error, :not_found}

      %CliAuthorizationCode{approved: true} ->
        {:error, :already_approved}

      auth_code ->
        auth_code
        |> CliAuthorizationCode.changeset(%{approved: true, user_id: user.id})
        |> Repo.update()
    end
  end

  @doc """
  Polls a CLI authorization code to check if it's been approved.
  Returns {:approved, user} if approved, {:pending, expires_in} if still waiting,
  {:error, :expired} if code doesn't exist or has expired.
  """
  def poll_cli_auth_code(code) when is_binary(code) do
    case get_cli_auth_code(code) do
      nil ->
        {:error, :expired}

      %CliAuthorizationCode{approved: false, expires_at: expires_at} ->
        expires_in = DateTime.diff(expires_at, DateTime.utc_now())
        {:pending, expires_in}

      %CliAuthorizationCode{approved: true, user_id: user_id} ->
        case get_user(user_id) do
          nil -> {:error, :expired}
          user -> {:approved, user}
        end
    end
  end

  def poll_cli_auth_code(_), do: {:error, :expired}

  # CLI Session Functions

  @doc """
  Creates a new CLI session record.
  Called when a CLI authorization code is approved and a token is issued.
  """
  def create_cli_session(%User{} = user, attrs \\ %{}) do
    %CliSession{user_id: user.id}
    |> CliSession.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Lists all CLI sessions for a user, ordered by most recent first.
  """
  def list_cli_sessions(%User{id: user_id}) do
    from(s in CliSession,
      where: s.user_id == ^user_id,
      order_by: [desc: s.inserted_at]
    )
    |> Repo.all()
  end

  @doc """
  Gets a single CLI session by ID for a user.
  Returns nil if not found or doesn't belong to user.
  """
  def get_cli_session(%User{id: user_id}, session_id) do
    from(s in CliSession,
      where: s.id == ^session_id and s.user_id == ^user_id
    )
    |> Repo.one()
  end

  defp parse_positive_int(nil, default, _max), do: default

  defp parse_positive_int(value, default, max) when is_integer(value) do
    if value > 0, do: min(value, max), else: default
  end

  defp parse_positive_int(value, default, max) when is_binary(value) do
    case Integer.parse(value) do
      {parsed, ""} when parsed > 0 -> min(parsed, max)
      _ -> default
    end
  end

  defp parse_positive_int(_, default, _max), do: default
end
