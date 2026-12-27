defmodule Wardrik.HTTPHostsTest do
  use ExUnit.Case, async: true

  alias Wardrik.HTTPHosts

  test "allows https anywhere, and http at private addresses and cluster services" do
    for url <- [
          "https://shop.example.com/tools",
          "http://localhost:3000/tools",
          "http://127.0.0.1:3000/tools",
          "http://[::1]:3000/tools",
          "http://10.1.2.3/tools",
          "http://172.20.0.5/tools",
          "http://192.168.1.10/tools",
          "http://[fd12:3456::1]/tools",
          "http://shop.default.svc/tools",
          "http://shop.default.svc.cluster.local:8080/tools"
        ] do
      assert {:ok, ^url} = HTTPHosts.check(url, [])
    end
  end

  test "refuses http at a public address, and names http_hosts" do
    for url <- ["http://8.8.8.8/tools", "http://172.32.0.1/tools", "http://[2001:db8::1]/tools"] do
      assert {:error, message} = HTTPHosts.check(url, [])
      assert message =~ "Use https, or add"
      assert message =~ "to http_hosts"
    end
  end

  test "allows http at a host that a pattern names, and a *. pattern matches subdomains alone" do
    patterns = ["tools.example.com", "*.corp.example"]

    assert {:ok, _url} = HTTPHosts.check("http://tools.example.com/tools", patterns)
    assert {:ok, _url} = HTTPHosts.check("http://shop.eu.corp.example/tools", patterns)
    assert {:ok, _url} = HTTPHosts.check("http://SHOP.CORP.EXAMPLE/tools", patterns)
    assert {:error, _message} = HTTPHosts.check("http://corp.example/tools", patterns)
    assert {:error, _message} = HTTPHosts.check("http://www.example.com/tools", patterns)
  end

  test "refuses a URL that isn't http or https" do
    assert {:error, message} = HTTPHosts.check("ftp://10.0.0.1/tools", [])
    assert message =~ "isn't an http or https URL"
    assert {:error, _message} = HTTPHosts.check("http:///tools", [])
  end
end
