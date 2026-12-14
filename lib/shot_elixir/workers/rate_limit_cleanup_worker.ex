defmodule ShotElixir.Workers.RateLimitCleanupWorker do
  @moduledoc """
  Oban worker to periodically prune expired ETS entries from RateLimiter and Invitations.
  Prevents unbounded ETS memory growth over long server uptimes.
  """

  use Oban.Worker, queue: :default, max_attempts: 3

  require Logger
  alias ShotElixir.{RateLimiter, Invitations}

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Logger.debug("Running ETS rate limit cleanup")
    RateLimiter.cleanup()
    Invitations.cleanup_rate_limits()
    :ok
  end
end
