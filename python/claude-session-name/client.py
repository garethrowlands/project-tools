"""Ask a small model for a session name, through the same inference service
and credentials the Claude Code session itself uses (from its environment).

ssl and urllib are imported only when a call is made, so a prompt the hook
doesn't check stays fast.
"""

import json
import os
from collections.abc import Mapping
from dataclasses import dataclass

DEFAULT_BASE_URL = "https://api.anthropic.com"
DEFAULT_MODEL = "claude-haiku-5-5"
API_VERSION = "2023-06-01"
PROMPT_LIMIT = 2000
NAME_LIMIT = 60
TIMEOUT = 2.0


@dataclass
class Endpoint:
    url: str
    headers: dict[str, str]
    model: str
    ca_file: str | None


def endpoint_from_env(env: Mapping[str, str]) -> Endpoint | None:
    """Where and how to call the model; None without credentials.

    A bearer token (a gateway such as claudek's) wins over an API key: Claude
    Code sessions on a gateway have both set, and the gateway rejects the key.
    """
    headers = {"anthropic-version": API_VERSION, "content-type": "application/json"}
    if env.get("ANTHROPIC_AUTH_TOKEN"):
        headers["authorization"] = f"Bearer {env['ANTHROPIC_AUTH_TOKEN']}"
    elif env.get("ANTHROPIC_API_KEY"):
        headers["x-api-key"] = env["ANTHROPIC_API_KEY"]
    else:
        return None
    base = (env.get("ANTHROPIC_BASE_URL") or DEFAULT_BASE_URL).rstrip("/")
    ca = env.get("NODE_EXTRA_CA_CERTS")
    return Endpoint(
        url=f"{base}/v1/messages",
        headers=headers,
        model=env.get("ANTHROPIC_DEFAULT_HAIKU_MODEL") or DEFAULT_MODEL,
        ca_file=ca if ca and os.path.isfile(ca) else None,
    )


def build_body(current: str | None, prompt: str) -> dict:
    """The Messages request, without the model (ask fills that in)."""
    text = (
        f"Current session name: {current or '(none)'}\n"
        f"Latest prompt in the session:\n{prompt[:PROMPT_LIMIT]}\n\n"
        "Reply with only a 3-5 word name for what this coding session is about now. "
        "If the current name still fits, reply with it unchanged."
    )
    return {"max_tokens": 30, "messages": [{"role": "user", "content": text}]}


_WRAPPING = " \t\"'`*_."


def clean_name(text: str) -> str | None:
    """The model's reply as a one-line name, or None if there is none.

    Control characters are dropped (the name ends up in the terminal title),
    quotes, markdown emphasis and a trailing full stop are stripped, and a
    preamble line such as "Here is a name:" is skipped.
    """
    for line in text.splitlines():
        line = "".join(c for c in line if c >= " " and c != "\x7f")
        name = line.strip(_WRAPPING)
        if name and not name.endswith(":"):
            return name[:NAME_LIMIT].rstrip()
    return None


def ask(endpoint: Endpoint, current: str | None, prompt: str, timeout: float = TIMEOUT,
        urlopen=None) -> str | None:
    """The model's name for the session; raises on any network or reply error."""
    import ssl
    import urllib.request

    body = {"model": endpoint.model, **build_body(current, prompt)}
    req = urllib.request.Request(endpoint.url, data=json.dumps(body).encode(),
                                 headers=endpoint.headers, method="POST")
    context = ssl.create_default_context()
    if endpoint.ca_file:
        context.load_verify_locations(endpoint.ca_file)
    with (urlopen or urllib.request.urlopen)(req, timeout=timeout, context=context) as r:
        reply = json.load(r)
    return clean_name(reply["content"][0]["text"])
