defmodule WardrikA2UI.Functions do
  @moduledoc """
  The basic catalog's functions, called with arguments that are already resolved.

  The checks (`required`, `regex`, `length`, `numeric` and `email`) return a validation result,
  `%{"valid" => boolean}`, with a `"message"` when the value fails. The others return text or a
  boolean. `formatString` and `@index` read the surface, so `WardrikA2UI.Expression` runs them, and
  `openUrl` runs only when a person clicks.

  Numbers, amounts and dates are written in English, for example `1,234.5`, `$1,234.50` and
  `Jan 16, 2026`.

  `regex` takes the A2UI dialect: patterns of at most 256 characters, without backreferences,
  lookbehind, named groups, `\\p{...}` or inline flags. Instead of the spec's static check for
  patterns that backtrack too much, a match that takes too many steps is refused.
  """

  alias WardrikA2UI.Conversion

  @months ~w(January February March April May June July August September October November December)
  @days ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday)
  @short_months Enum.map(@months, &String.slice(&1, 0, 3))
  @short_days Enum.map(@days, &String.slice(&1, 0, 3))
  @symbols %{"USD" => "$", "EUR" => "€", "GBP" => "£", "JPY" => "¥", "INR" => "₹", "CNY" => "¥"}
  @forbidden ~r/\\[1-9]|\\k<|\(\?<[=!]|\(\?<[A-Za-z]|\\[pP]\{|\\c|\(\?[a-zA-Z^-]+[):]/

  @doc """
  Calls the function `name` with resolved `args`.

      iex> WardrikA2UI.Functions.call("formatNumber", %{"value" => 1234.5, "decimals" => 1})
      {:ok, "1,234.5"}

      iex> WardrikA2UI.Functions.call("required", %{"value" => ""})
      {:ok, %{"valid" => false, "message" => "This field is required."}}
  """
  @spec call(String.t(), map()) :: {:ok, term()} | {:error, String.t()}
  def call("required", %{"value" => value}),
    do: {:ok, check(value not in [nil, "", [], %{}], "This field is required.")}

  def call("email", %{"value" => value}), do: {:ok, check_email(value)}
  def call("length", %{"value" => value} = args), do: {:ok, check_length(value, args)}
  def call("numeric", %{"value" => value} = args), do: {:ok, check_range(value, args)}
  def call("regex", %{"value" => value, "pattern" => pattern}), do: match_pattern(value, pattern)
  def call("formatNumber", %{"value" => value} = args), do: format_number(value, args)
  def call("formatCurrency", %{"value" => value} = args), do: format_currency(value, args)
  def call("formatDate", %{"value" => value, "format" => format}), do: format_date(value, format)
  def call("pluralize", %{"value" => value} = args), do: pluralize(value, args)
  def call("and", %{"values" => values}), do: {:ok, Enum.all?(values, &Conversion.to_boolean/1)}
  def call("or", %{"values" => values}), do: {:ok, Enum.any?(values, &Conversion.to_boolean/1)}
  def call("not", %{"value" => value}), do: {:ok, not Conversion.to_boolean(value)}
  def call(name, _args), do: {:error, "There is no function #{name} with these arguments."}

  defp check(true, _message), do: %{"valid" => true}
  defp check(false, message), do: %{"valid" => false, "message" => message}

  defp check_email(value) when is_binary(value),
    do: check(value =~ ~r/\A[^@\s]+@[^@\s]+\.[^@\s]+\z/, "Enter a valid email address.")

  defp check_email(_value), do: check(false, "Enter a valid email address.")

  defp check_length(value, args) when is_binary(value) do
    size = String.length(value)
    check_bounds(size, args, "characters")
  end

  defp check_length(value, args) when is_list(value) do
    size = length(value)
    check_bounds(size, args, "items")
  end

  defp check_length(_value, args), do: check_bounds(0, args, "characters")

  defp check_range(value, args) do
    case Conversion.to_number(value) do
      nil -> check(false, "Enter a number.")
      number -> check_bounds(number, args, nil)
    end
  end

  defp check_bounds(size, args, unit) do
    min = Map.get(args, "min")
    max = Map.get(args, "max")

    cond do
      is_number(min) and size < min -> check(false, describe_bound("at least", min, unit))
      is_number(max) and size > max -> check(false, describe_bound("at most", max, unit))
      true -> check(true, "")
    end
  end

  defp describe_bound(limit, bound, nil), do: "Enter a number #{limit} #{bound}."
  defp describe_bound(limit, bound, unit), do: "Enter #{limit} #{bound} #{unit}."

  defp match_pattern(value, pattern) when is_binary(value) and is_binary(pattern) do
    with :ok <- allow_pattern(pattern),
         {:ok, compiled} <- compile_pattern(pattern),
         do: run_pattern(value, compiled)
  end

  defp match_pattern(_value, _pattern), do: {:ok, check(false, "The value doesn't match.")}

  defp allow_pattern(pattern) do
    cond do
      String.length(pattern) > 256 -> {:error, "The pattern is longer than 256 characters."}
      pattern =~ @forbidden -> {:error, "The pattern uses syntax that A2UI doesn't allow."}
      true -> :ok
    end
  end

  defp compile_pattern(pattern) do
    case :re.compile(pattern, [:unicode, :dollar_endonly]) do
      {:ok, compiled} -> {:ok, compiled}
      {:error, _reason} -> {:error, "The pattern can't be read."}
    end
  end

  defp run_pattern(value, compiled) do
    options = [
      :report_errors,
      {:match_limit, 100_000},
      {:match_limit_recursion, 10_000},
      {:capture, :none}
    ]

    if String.length(value) > 4096,
      do: {:ok, check(false, "The value doesn't match.")},
      else: match_value(value, compiled, options)
  end

  defp match_value(value, compiled, options) do
    value
    |> :re.run(compiled, options)
    |> read_match()
  end

  defp read_match(:match), do: {:ok, check(true, "")}
  defp read_match(:nomatch), do: {:ok, check(false, "The value doesn't match.")}
  defp read_match({:error, _limit}), do: {:error, "The pattern takes too long to match."}

  defp format_number(value, args) do
    with {:ok, number} <- read_number(value) do
      decimals = Map.get_lazy(args, "decimals", fn -> choose_decimals(number) end)
      grouping = Map.get(args, "grouping", true)
      {:ok, write_number(number, decimals, grouping)}
    end
  end

  defp format_currency(value, %{"currency" => currency} = args) do
    with {:ok, number} <- read_number(value) do
      decimals = Map.get_lazy(args, "decimals", fn -> choose_currency_decimals(currency) end)
      grouping = Map.get(args, "grouping", true)
      amount = abs(number)
      digits = write_number(amount, decimals, grouping)
      sign = if number < 0, do: "-", else: ""
      {:ok, sign <> write_currency(currency, digits)}
    end
  end

  defp format_currency(_value, _args), do: {:error, "formatCurrency needs a currency."}

  defp write_currency(currency, digits) do
    case Map.fetch(@symbols, currency) do
      {:ok, symbol} -> symbol <> digits
      :error -> "#{currency} #{digits}"
    end
  end

  defp choose_currency_decimals("JPY"), do: 0
  defp choose_currency_decimals(_currency), do: 2

  defp choose_decimals(number) when is_integer(number), do: 0
  defp choose_decimals(_number), do: 2

  defp read_number(value) do
    case Conversion.to_number(value) do
      nil -> {:error, "The value isn't a number."}
      number -> {:ok, number}
    end
  end

  defp write_number(number, decimals, grouping) do
    places = count_places(decimals)

    amount =
      number
      |> abs()
      |> :erlang.float()

    text = :erlang.float_to_binary(amount, decimals: places)
    [whole | fraction] = String.split(text, ".")
    grouped = group_digits(whole, Conversion.to_boolean(grouping))
    sign = if number < 0, do: "-", else: ""
    Enum.join([sign <> grouped | fraction], ".")
  end

  defp count_places(decimals) do
    case Conversion.to_number(decimals) do
      nil -> 0
      number -> trunc(number)
    end
  end

  defp group_digits(whole, false), do: whole

  defp group_digits(digits, true) do
    digits
    |> String.reverse()
    |> String.graphemes()
    |> Enum.chunk_every(3)
    |> Enum.map_join(",", &Enum.join/1)
    |> String.reverse()
  end

  defp pluralize(value, args) do
    with {:ok, number} <- read_number(value) do
      category = choose_category(number, args)
      fallback = Map.get(args, "other", "")
      {:ok, Map.get(args, category, fallback)}
    end
  end

  defp choose_category(0, %{"zero" => _zero}), do: "zero"
  defp choose_category(1, %{"one" => _one}), do: "one"
  defp choose_category(2, %{"two" => _two}), do: "two"
  defp choose_category(1, _args), do: "one"
  defp choose_category(_number, _args), do: "other"

  defp format_date(value, format) when is_binary(format) do
    with {:ok, at} <- read_date(value),
         do: {:ok, write_date(at, format)}
  end

  defp format_date(_value, _format), do: {:error, "formatDate needs a format."}

  defp read_date(value) when is_integer(value), do: DateTime.from_unix(value, :millisecond)

  defp read_date(value) when is_binary(value) do
    with {:error, _reason} <- read_datetime(value),
         {:error, _reason} <- read_day(value),
         do: {:error, "The value isn't a date."}
  end

  defp read_date(_value), do: {:error, "The value isn't a date."}

  defp read_datetime(value) do
    case DateTime.from_iso8601(value) do
      {:ok, at, _offset} -> {:ok, at}
      {:error, reason} -> {:error, reason}
    end
  end

  defp read_day(value) do
    with {:ok, day} <- Date.from_iso8601(value),
         do: DateTime.new(day, ~T[00:00:00])
  end

  defp write_date(at, format) do
    ~r/yyyy|yy|MMMM|MMM|MM|M|dd|d|EEEE|E|HH|H|hh|h|mm|ss|a|'[^']*'/
    |> Regex.split(format, include_captures: true)
    |> Enum.map_join(&write_token(&1, at))
  end

  defp write_token("yyyy", at), do: Integer.to_string(at.year)
  defp write_token("yy", at), do: pad(rem(at.year, 100))
  defp write_token("MMMM", at), do: Enum.at(@months, at.month - 1)
  defp write_token("MMM", at), do: Enum.at(@short_months, at.month - 1)
  defp write_token("MM", at), do: pad(at.month)
  defp write_token("M", at), do: Integer.to_string(at.month)
  defp write_token("dd", at), do: pad(at.day)
  defp write_token("d", at), do: Integer.to_string(at.day)
  defp write_token("EEEE", at), do: name_day(@days, at)
  defp write_token("E", at), do: name_day(@short_days, at)
  defp write_token("HH", at), do: pad(at.hour)
  defp write_token("H", at), do: Integer.to_string(at.hour)
  defp write_token("hh", at), do: write_twelve_hour(at, &pad/1)
  defp write_token("h", at), do: write_twelve_hour(at, &Integer.to_string/1)
  defp write_token("mm", at), do: pad(at.minute)
  defp write_token("ss", at), do: pad(at.second)
  defp write_token("a", %{hour: hour}) when hour < 12, do: "AM"
  defp write_token("a", _at), do: "PM"
  defp write_token("'" <> quoted, _at), do: String.trim_trailing(quoted, "'")
  defp write_token(text, _at), do: text

  defp write_twelve_hour(at, write) do
    at.hour
    |> to_twelve_hour()
    |> write.()
  end

  defp name_day(names, at) do
    day = Date.day_of_week(at)
    Enum.at(names, day - 1)
  end

  defp to_twelve_hour(hour) when rem(hour, 12) == 0, do: 12
  defp to_twelve_hour(hour), do: rem(hour, 12)

  defp pad(number) do
    number
    |> Integer.to_string()
    |> String.pad_leading(2, "0")
  end
end
