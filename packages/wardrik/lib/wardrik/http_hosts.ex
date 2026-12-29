defmodule Wardrik.HTTPHosts do
  @moduledoc """
  Decides whether a URL may use plain `http`. Settings that carry a URL the daemon posts to, such
  as a tool worker's, read it at start.

  `Wardrik.Workers` introduces tool workers, and `Wardrik.Egress` decides which URLs Wardrik may
  reach at all. [Run Wardrik](running-wardrik.md) lists where options go.

  A URL may use `http` in these cases:

    1. Its host is `localhost`, or ends in `.svc` or `.cluster.local`. Services in the same
       cluster have names that end this way.
    2. Its host is a private or loopback address, or resolves only to such addresses:
       `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `127.0.0.0/8`, `::1` and `fc00::/7`.
    3. Its host matches a pattern of the `:http_hosts` option. A pattern is a host, such
       as `tools.internal`, or a host that starts with `*.`, such as `*.corp.example`. The pattern
       `*.corp.example` matches every host that ends in `.corp.example`.

  Every other `http` URL is refused, with a message that says to use `https` or to add the host to
  `http_hosts`. An `https` URL is always allowed.

      Wardrik.HTTPHosts.check("http://tools.internal/wardrik/tools", ["tools.internal"])
      #=> {:ok, "http://tools.internal/wardrik/tools"}
  """

  @cluster_suffixes [".svc", ".cluster.local"]

  @doc """
  Returns `{:ok, url}` if `url` may be posted to, given the host `patterns` of `http_hosts`.
  Returns `{:error, message}` with what to change otherwise.
  """
  @spec check(String.t(), [String.t()]) :: {:ok, String.t()} | {:error, String.t()}
  def check(url, patterns) do
    url
    |> URI.parse()
    |> check_uri(url, patterns)
  end

  defp check_uri(%URI{scheme: "https", host: host}, url, _patterns) when host not in [nil, ""],
    do: {:ok, url}

  defp check_uri(%URI{scheme: "http", host: host}, url, patterns) when host not in [nil, ""] do
    host = String.downcase(host)

    if allow?(host, patterns),
      do: {:ok, url},
      else:
        {:error,
         "#{url} uses http, and #{host} isn't a private address. " <>
           "Use https, or add #{host} to http_hosts."}
  end

  defp check_uri(_uri, url, _patterns),
    do: {:error, "#{url} isn't an http or https URL with a host."}

  defp allow?(host, patterns) do
    host == "localhost" or String.ends_with?(host, @cluster_suffixes) or
      Enum.any?(patterns, &match_pattern?(host, &1)) or private_host?(host)
  end

  defp match_pattern?(host, "*." <> suffix),
    do: String.ends_with?(host, "." <> String.downcase(suffix))

  defp match_pattern?(host, pattern), do: host == String.downcase(pattern)

  defp private_host?(host) do
    address = String.to_charlist(host)

    case :inet.parse_address(address) do
      {:ok, ip} -> private?(ip)
      {:error, :einval} -> resolve_private?(address)
    end
  end

  defp resolve_private?(address) do
    resolved =
      for family <- [:inet, :inet6],
          {:ok, ips} <- [:inet.getaddrs(address, family)],
          ip <- ips,
          do: ip

    resolved != [] and Enum.all?(resolved, &private?/1)
  end

  defp private?({10, _b, _c, _d}), do: true
  defp private?({172, b, _c, _d}) when b in 16..31, do: true
  defp private?({192, 168, _c, _d}), do: true
  defp private?({127, _b, _c, _d}), do: true
  defp private?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp private?({first, _b, _c, _d, _e, _f, _g, _h}) when first in 0xFC00..0xFDFF, do: true
  defp private?(_ip), do: false
end
