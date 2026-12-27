"""Calling a tool in a test, without a server."""

from __future__ import annotations

import asyncio

import pytest

from wardrik import ToolContext, Wardrik
from wardrik.testing import ConfirmOutcome, DeniedOutcome, OkOutcome, call_tool, call_tool_async

wardrik = Wardrik("http://localhost", token="wdk_secret")
refunds: list[tuple[str, object, str | None]] = []


seen: list[str] = []


def record_call(context: ToolContext) -> None:
    seen.append(context.id or "none")


def refund_limits(order_id: str, amount: float, context: ToolContext) -> None:
    if amount > 5000:
        context.deny("Refunds over $5,000 aren't allowed.")
    if amount > 500:
        context.confirm(f"Refund ${amount:g} on {order_id}?")


@wardrik.tool(before=[record_call, refund_limits])
def refund(order_id: str, amount: float, context: ToolContext) -> dict[str, str]:
    refunds.append((order_id, context.metadata.get("account"), context.user))
    return {"refunded": order_id}


def test_says_what_a_call_came_to() -> None:
    assert call_tool(refund, order_id="A1", amount=600) == ConfirmOutcome(
        message="Refund $600 on A1?"
    )
    assert call_tool(refund, confirmed=True, order_id="A1", amount=6000) == DeniedOutcome(
        reason="Refunds over $5,000 aren't allowed."
    )
    assert refunds == []
    assert seen == ["call_test", "call_test"]

    confirmed = call_tool(
        refund,
        confirmed=True,
        context={"user": "acme/@cust_42", "metadata": {"account": "acct_7"}},
        order_id="A1",
        amount=600,
    )
    assert confirmed == OkOutcome(value={"refunded": "A1"})
    assert refunds == [("A1", "acct_7", "acme/@cust_42")]
    assert call_tool(refund, order_id="A1", amount="lots").status == "failed"


def test_calls_a_tool_from_async_code() -> None:
    outcome = asyncio.run(call_tool_async(refund, order_id="A1", amount=20))
    assert outcome.status == "ok"


def test_refuses_a_function_that_isnt_a_tool() -> None:
    with pytest.raises(TypeError, match="isn't a tool"):
        call_tool(refund_limits, order_id="A1", amount=1)


@wardrik.tool(read_only=True)
def read_email(sender: str, context: ToolContext) -> str:
    if sender == "customer":
        context.label("outside")
    return "An email."


def test_gives_the_labels_a_call_put_on_its_result() -> None:
    assert call_tool(read_email, sender="customer") == OkOutcome(
        value="An email.", labels=("outside",)
    )
    assert call_tool(read_email, sender="team").labels == ()
