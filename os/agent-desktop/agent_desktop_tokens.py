"""websockify token plugin for agent-desktop: viewer links that expire.

--token-source "<dir>:<vnc-port>". Each file <dir>/<token> holds an expiry time
(Unix seconds). A token is accepted only before its expiry.
"""
import os
import re
import time

from websockify.token_plugins import BasePlugin

TOKEN = re.compile(r"^[A-Za-z0-9_-]{16,64}$")


class ExpiringTokens(BasePlugin):
    def __init__(self, src):
        super().__init__(src)
        self.dir, self.port = src.rsplit(":", 1)

    def lookup(self, token):
        if not token or not TOKEN.match(token):
            return None
        try:
            with open(os.path.join(self.dir, token)) as f:
                expires = int(f.read().strip())
        except (OSError, ValueError):
            return None
        if time.time() >= expires:
            return None
        return ["127.0.0.1", self.port]


if __name__ == "__main__":  # self-check: valid, expired, unknown, malformed
    import tempfile
    d = tempfile.mkdtemp()
    open(os.path.join(d, "a" * 20), "w").write(str(int(time.time()) + 60))
    open(os.path.join(d, "b" * 20), "w").write(str(int(time.time()) - 1))
    p = ExpiringTokens(d + ":5920")
    assert p.lookup("a" * 20) == ["127.0.0.1", "5920"]
    assert p.lookup("b" * 20) is None
    assert p.lookup("c" * 20) is None
    assert p.lookup("../etc/passwd") is None
    print("ok")
