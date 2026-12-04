import io
import json

import pytest

from client import build_body, clean_name, endpoint_from_env, ask


def test_token_wins_over_key():
    e = endpoint_from_env({"ANTHROPIC_AUTH_TOKEN": "t", "ANTHROPIC_API_KEY": "k"})
    assert e.headers["authorization"] == "Bearer t" and "x-api-key" not in e.headers


def test_key_alone():
    assert endpoint_from_env({"ANTHROPIC_API_KEY": "k"}).headers["x-api-key"] == "k"


def test_no_credentials():
    assert endpoint_from_env({}) is None


def test_empty_credentials_are_none():
    assert endpoint_from_env({"ANTHROPIC_AUTH_TOKEN": "", "ANTHROPIC_API_KEY": ""}) is None


def test_default_url_and_model():
    e = endpoint_from_env({"ANTHROPIC_API_KEY": "k"})
    assert (e.url, e.model, e.headers["anthropic-version"]) == (
        "https://api.anthropic.com/v1/messages", "claude-haiku-5-5", "2023-06-01")


def test_gateway_url_trailing_slash_and_model():
    e = endpoint_from_env({"ANTHROPIC_AUTH_TOKEN": "t", "ANTHROPIC_BASE_URL": "https://gw.example/api/anthropic/",
                           "ANTHROPIC_DEFAULT_HAIKU_MODEL": "claude-haiku-4-5"})
    assert (e.url, e.model) == ("https://gw.example/api/anthropic/v1/messages", "claude-haiku-4-5")


def test_missing_ca_file_ignored():
    assert endpoint_from_env({"ANTHROPIC_API_KEY": "k", "NODE_EXTRA_CA_CERTS": "/nope.crt"}).ca_file is None


def test_existing_ca_file_kept(tmp_path):
    ca = tmp_path / "ca.crt"
    ca.write_text("")
    assert endpoint_from_env({"ANTHROPIC_API_KEY": "k", "NODE_EXTRA_CA_CERTS": str(ca)}).ca_file == str(ca)


def test_huge_prompt_is_cut():
    body = build_body(None, "x" * 50_000)
    assert len(json.dumps(body)) < 3000 and body["max_tokens"] == 30


def test_current_name_is_sent():
    assert "Tab bar fix" in json.dumps(build_body("Tab bar fix", "hi"))


@pytest.mark.parametrize("raw,want", [
    ('"Tab bar fix"', "Tab bar fix"),
    ("Tab bar fix.\nMore text", "Tab bar fix"),
    ("  `Picker rewrite`  ", "Picker rewrite"),
    ("\n\nName on line three", "Name on line three"),
    ("", None),
    ("\n \n", None),
    ('""', None),
    ("Here is a name:\nFix tab bar", "Fix tab bar"),
    ("**Fixing Tab Bar**", "Fixing Tab Bar"),
    ("`Kitty watcher`  .", "Kitty watcher"),
    ("Tab\x1b[31m bar\x07 fix", "Tab[31m bar fix"),
    ("Name:", None),
])
def test_clean_name(raw, want):
    assert clean_name(raw) == want


def test_clean_name_cut_to_60():
    assert len(clean_name("word " * 40)) <= 60


def test_ask_posts_and_parses():
    seen = {}

    def fake(req, timeout, context=None):
        seen.update(url=req.full_url, headers=dict(req.header_items()), body=json.loads(req.data), timeout=timeout)
        return io.BytesIO(json.dumps({"content": [{"type": "text", "text": "Picker rewrite"}]}).encode())

    e = endpoint_from_env({"ANTHROPIC_AUTH_TOKEN": "t"})
    assert ask(e, None, "rewrite the picker", urlopen=fake) == "Picker rewrite"
    assert seen["timeout"] == 2.0 and seen["body"]["model"] == "claude-haiku-5-5"
    assert seen["headers"]["Authorization"] == "Bearer t" and seen["url"] == "https://api.anthropic.com/v1/messages"
