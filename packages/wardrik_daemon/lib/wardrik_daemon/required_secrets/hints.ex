defmodule WardrikDaemon.RequiredSecrets.Hints do
  @moduledoc """
  What to ask for, and where to get one, for the secrets of model providers, judges,
  `web_search` and Slack. For any other secret, `wardrik vault setup` shows where the deployment uses it.
  """

  alias WardrikDaemon.RequiredSecrets.Secret

  @hints %{
    "ANTHROPIC_API_KEY" => %{
      ask: "An Anthropic API key, for Claude models.",
      link: "https://console.anthropic.com/settings/keys"
    },
    "OPENAI_API_KEY" => %{
      ask: "An OpenAI API key, for OpenAI models.",
      link: "https://platform.openai.com/api-keys"
    },
    "OPENROUTER_API_KEY" => %{
      ask: "An OpenRouter API key, for the models it serves.",
      link: "https://openrouter.ai/keys"
    },
    "GOOGLE_API_KEY" => %{
      ask: "A Google AI Studio API key, for Gemini models.",
      link: "https://aistudio.google.com/apikey"
    },
    "GROQ_API_KEY" => %{
      ask: "A Groq API key, for the models it serves.",
      link: "https://console.groq.com/keys"
    },
    "ZAI_API_KEY" => %{
      ask: "A Z.ai API key, for GLM models.",
      link: "https://z.ai/manage-apikey/apikey-list"
    },
    "ZAI_CODER_API_KEY" => %{
      ask: "A Z.ai API key, for GLM models on the coding endpoint.",
      link: "https://z.ai/manage-apikey/apikey-list"
    },
    "ZAI_CODING_PLAN_API_KEY" => %{
      ask: "A Z.ai API key with a GLM Coding Plan, for GLM models.",
      link: "https://z.ai/manage-apikey/apikey-list"
    },
    "TYPESAFE_API_KEY" => %{
      ask: "A TypeSafe API key, for judges.",
      link: "https://console.typesafe.ai/keys"
    },
    "BRAVE_API_KEY" => %{
      ask: "A Brave Search API key, for web_search.",
      link: "https://brave.com/search/api/"
    },
    "SPRITES_TOKEN" => %{
      ask: "A Sprites access token, for computers. `fly tokens create sprites` makes one.",
      link: "https://docs.fly.io/sprites"
    },
    "SLACK_BOT_TOKEN" => %{
      ask: "Your Slack app's bot token, xoxb-..., from its OAuth & Permissions page.",
      link: "https://api.slack.com/apps"
    },
    "SLACK_SIGNING_SECRET" => %{
      ask: "Your Slack app's signing secret, from its Basic Information page.",
      link: "https://api.slack.com/apps"
    }
  }

  @doc "Returns `secret` with the ask and link known for its name, if any."
  @spec describe(Secret.t()) :: Secret.t()
  def describe(%Secret{name: name} = secret) do
    case Map.fetch(@hints, name) do
      {:ok, hint} -> %{secret | ask: hint.ask, link: hint.link}
      :error -> secret
    end
  end
end
