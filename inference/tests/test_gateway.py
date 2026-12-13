import hashlib
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from inference.gateway import app


# Synthetic credential used only by in-process CPU tests.
TOKEN = "synthetic-gateway-test-token"


async def request(path, *authorization):
    messages = []

    async def receive():
        return {"type": "http.request", "body": b"", "more_body": False}

    async def send(message):
        messages.append(message)

    await app(
        {
            "type": "http",
            "http_version": "1.1",
            "method": "GET",
            "scheme": "http",
            "path": path,
            "query_string": b"",
            "headers": [(b"authorization", value.encode("ascii")) for value in authorization],
        },
        receive,
        send,
    )
    return messages[0]["status"], dict(messages[0]["headers"]), json.loads(messages[1]["body"])


class GatewayTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        directory = self.enterContext(tempfile.TemporaryDirectory())
        self.digest = Path(directory) / "token.sha256"
        self.digest.write_text(hashlib.sha256(TOKEN.encode()).hexdigest() + "\n", encoding="ascii")
        self.enterContext(patch.dict(os.environ, {"RESPEAK_TOKEN_DIGEST_FILE": str(self.digest)}))

    async def test_authenticated_routes(self):
        async with app.router.lifespan_context(app):
            token = f"Bearer {TOKEN}"
            self.assertEqual((await request("/health/live", token))[::2], (200, {"status": "live"}))
            self.assertEqual(
                (await request("/health/ready", token))[::2],
                (503, {"status": "unavailable", "reason": "no_models_ready"}),
            )
            self.assertEqual((await request("/v1/models", token))[::2], (200, {"object": "list", "data": []}))

    async def test_routes_require_credentials(self):
        async with app.router.lifespan_context(app):
            for path in ("/health/live", "/health/ready", "/v1/models"):
                for values in ((), ("Bearer invalid",), (f"Basic {TOKEN}",), (f"Bearer {TOKEN}", "Bearer invalid")):
                    with self.subTest(path=path, count=len(values)):
                        status, headers, body = await request(path, *values)
                        self.assertEqual(status, 401)
                        self.assertEqual(headers[b"www-authenticate"], b"Bearer")
                        self.assertEqual(body, {"detail": "Unauthorized"})

    async def test_missing_digest_configuration_fails_startup(self):
        del os.environ["RESPEAK_TOKEN_DIGEST_FILE"]
        with self.assertRaisesRegex(RuntimeError, "is required"):
            async with app.router.lifespan_context(app):
                self.fail("Gateway started without digest configuration")

    async def test_missing_digest_file_fails_startup(self):
        self.digest.unlink()
        with self.assertRaisesRegex(RuntimeError, "Could not read"):
            async with app.router.lifespan_context(app):
                self.fail("Gateway started without a digest file")

    async def test_invalid_digest_fails_startup(self):
        for value in ("", "x" * 64, "a" * 63, "a" * 65, "a" * 64 + "\n\n"):
            with self.subTest(length=len(value)):
                self.digest.write_text(value, encoding="ascii")
                with self.assertRaisesRegex(RuntimeError, "64 hexadecimal"):
                    async with app.router.lifespan_context(app):
                        self.fail("Gateway started with a malformed digest")
