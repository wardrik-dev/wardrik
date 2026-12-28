from typing import Any

import pytest

from wardrik import ToolContext, Wardrik
from wardrik.testing import ConfirmOutcome, DeniedOutcome, OkOutcome, call_tool

from .test_handler import SECRET, post


def build() -> tuple[Wardrik, Any]:
    wardrik = Wardrik("http://127.0.0.1:1", token="wdk_secret", name="shop")

    @wardrik.policy("crm/delete_*", "crm/unsubscribe_*")
    def subscriber_deletion(subscriber_ids: list[int], context: ToolContext) -> None:
        if len(subscriber_ids) > 1_000:
            context.deny(f"{context.name} deletes at most 1,000 subscribers at once.")
        if len(subscriber_ids) > 1:
            context.confirm(
                f"You are about to delete {len(subscriber_ids)} subscribers. Are you sure?",
                phrase="DO IT!",
            )

    @wardrik.tool(read_only=True)
    def lookup(number: str) -> str:
        """Finds an order."""
        return number

    return wardrik, subscriber_deletion


def held(arguments: dict[str, Any]) -> dict[str, Any]:
    return {
        "jsonrpc": "2.0",
        "id": 1,
        "method": "tools/call",
        "params": {
            "name": "subscriber_deletion",
            "arguments": arguments,
            "_meta": {"tool": "crm/delete_subscriber"},
        },
    }


def test_lists_the_patterns_it_decides_in_its_meta() -> None:
    wardrik, _ = build()
    listing_request = {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}
    _, listing = post(wardrik.handler(secret=SECRET), listing_request)
    policy = next(
        each for each in listing["result"]["tools"] if each["name"] == "subscriber_deletion"
    )
    assert policy["_meta"] == {"policy": ["crm/delete_*", "crm/unsubscribe_*"]}
    assert policy["inputSchema"] == {"type": "object"}


def test_sets_the_message_and_phrase_refuses_or_keeps_the_ask() -> None:
    wardrik, _ = build()
    handler = wardrik.handler(secret=SECRET)

    _, asked = post(handler, held({"subscriber_ids": [1, 2, 3, 4], "list": "news"}))
    _, refused = post(handler, held({"subscriber_ids": list(range(1_001))}))
    _, kept = post(handler, held({"subscriber_ids": [1]}))

    assert asked["result"]["_meta"] == {
        "confirmation": "You are about to delete 4 subscribers. Are you sure?",
        "phrase": "DO IT!",
    }
    assert refused["result"]["isError"] is True
    assert refused["result"]["content"][0]["text"] == (
        "crm/delete_subscriber deletes at most 1,000 subscribers at once."
    )
    assert "isError" not in kept["result"]


def test_tests_a_policy_with_the_held_call_and_its_phrase() -> None:
    _, subscriber_deletion = build()
    held_call = {"name": "crm/delete_subscriber"}

    assert call_tool(
        subscriber_deletion, context=held_call, subscriber_ids=[1, 2]
    ) == ConfirmOutcome(
        message="You are about to delete 2 subscribers. Are you sure?", phrase="DO IT!"
    )
    assert call_tool(
        subscriber_deletion, context=held_call, subscriber_ids=list(range(1_001))
    ) == DeniedOutcome(reason="crm/delete_subscriber deletes at most 1,000 subscribers at once.")
    assert call_tool(subscriber_deletion, subscriber_ids=[1], list="news") == OkOutcome(value=None)


def test_needs_a_pattern() -> None:
    wardrik = Wardrik("http://127.0.0.1:1", token="wdk_secret", name="shop")
    with pytest.raises(ValueError, match="at least one pattern"):
        wardrik.policy()(lambda: None)
