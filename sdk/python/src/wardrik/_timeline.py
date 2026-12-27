"""How both clients read a conversation one page at a time."""

from __future__ import annotations

from typing import NotRequired, TypedDict

TIMELINE_LIMIT = 20
"""The items that a page of a timeline holds when `limit` is left out."""


class TimelinePageParams(TypedDict):
    """What `each_timeline_page` and `load_ui_messages` take."""

    limit: NotRequired[int]
    """The most items in each page. Defaults to 20."""

    before: NotRequired[str]
    """Start from the page before the item with this ID, to read older items."""
