"""Conversation IDs."""

import base64
import secrets


def new_conversation_id() -> str:
    """Return an ID for a new conversation: `conv_` and 16 random characters.

    To start the conversation, send its first message with this ID.
    """
    return "conv_" + base64.b32encode(secrets.token_bytes(10)).decode().lower()
