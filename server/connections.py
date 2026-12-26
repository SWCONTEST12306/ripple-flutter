"""Ripple connection service. No itinerary data is accepted."""
from collections import defaultdict, deque
from contextlib import closing
from hashlib import sha256
from pathlib import Path
import os
import secrets
import sqlite3
import threading
import time
import unicodedata

from fastapi import FastAPI, Header, HTTPException, Request, Response
from pydantic import BaseModel, ConfigDict, Field

if __package__:
    from .teams import TEAM_SCHEMA, TeamCommand, run_team
else:
    from teams import TEAM_SCHEMA, TeamCommand, run_team

TTL = 600
ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"
SCHEMA = """
PRAGMA journal_mode=WAL;
CREATE TABLE IF NOT EXISTS users (
  id TEXT PRIMARY KEY, name TEXT NOT NULL, token TEXT NOT NULL UNIQUE
);
CREATE TABLE IF NOT EXISTS invites (
  owner TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  code TEXT UNIQUE NOT NULL, expires INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS links (
  id TEXT PRIMARY KEY,
  sender TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  recipient TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  accepted INTEGER NOT NULL DEFAULT 0,
  CHECK (sender <> recipient)
);
CREATE UNIQUE INDEX IF NOT EXISTS pair ON links(
  min(sender, recipient), max(sender, recipient)
);
CREATE INDEX IF NOT EXISTS by_sender ON links(sender);
CREATE INDEX IF NOT EXISTS by_recipient ON links(recipient);
"""


class Payload(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class Profile(Payload):
    name: str = Field(min_length=1, max_length=24)


class Invitation(Payload):
    code: str = Field(pattern=r"^[A-Z2-9]{10}$")


class Link(Payload):
    id: str = Field(pattern=r"^[a-f0-9]{32}$")


def digest(value: str) -> str:
    return sha256(value.encode()).hexdigest()


def create_app(path: Path, clock=time.time):
    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
    path.parent.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(path)) as db:
        db.executescript(SCHEMA + TEAM_SCHEMA)

    attempts = defaultdict(deque)
    lock = threading.Lock()

    def throttle(request: Request, action: str):
        key = (request.client.host if request.client else "", action)
        now = time.monotonic()
        with lock:
            for old in list(attempts):
                if attempts[old][-1] <= now - 60:
                    del attempts[old]
            bucket = attempts[key]
            while bucket and bucket[0] <= now - 60:
                bucket.popleft()
            if len(bucket) >= 30:
                raise HTTPException(429, "slow_down")
            bucket.append(now)

    def run(action, auth="", data=None):
        with closing(sqlite3.connect(path, timeout=5)) as db, db:
            db.row_factory = sqlite3.Row
            db.execute("PRAGMA foreign_keys=ON")
            reading = action == "state" or (action == "teams" and data.op in {"list", "detail", "meeting", "agenda"})
            db.execute("BEGIN" if reading else "BEGIN IMMEDIATE")
            now = int(clock())
            if action == "register":
                if any(unicodedata.category(c) in {"Cc", "Cf", "Cs"} for c in data.name):
                    raise HTTPException(422, "name")
                uid, token = secrets.token_hex(8), secrets.token_urlsafe(32)
                db.execute("INSERT INTO users VALUES(?,?,?)", (uid, data.name, digest(token)))
                return {"token": token, "id": uid, "name": data.name}
            user = db.execute("SELECT id,name FROM users WHERE token=?",
                              (digest(auth.removeprefix("Bearer ")),)).fetchone()
            if not auth.startswith("Bearer ") or not user:
                raise HTTPException(401, "session")
            uid = user["id"]
            if action == "teams":
                return run_team(db, uid, data, now)
            if action == "invite":
                code = "".join(secrets.choice(ALPHABET) for _ in range(10))
                db.execute("DELETE FROM invites WHERE owner=? OR expires<=?", (uid, now))
                db.execute("INSERT INTO invites VALUES(?,?,?)", (uid, digest(code), now + TTL))
                return {"code": code, "ttl": TTL}
            if action == "revoke":
                db.execute("DELETE FROM invites WHERE owner=?", (uid,))
            elif action == "request":
                invite = db.execute("SELECT owner FROM invites WHERE code=? AND expires>?",
                                    (digest(data.code), now)).fetchone()
                if not invite:
                    raise HTTPException(410, "invite")
                peer = invite[0]
                if peer == uid:
                    raise HTTPException(409, "self")
                try:
                    db.execute("INSERT INTO links(id,sender,recipient) VALUES(?,?,?)",
                               (secrets.token_hex(16), uid, peer))
                except sqlite3.IntegrityError:
                    raise HTTPException(409, "duplicate") from None
                db.execute("DELETE FROM invites WHERE owner=?", (peer,))
            elif action == "accept":
                if not db.execute("UPDATE links SET accepted=1 WHERE id=? AND recipient=? AND accepted=0",
                                  (data.id, uid)).rowcount:
                    raise HTTPException(409, "stale")
            elif action == "remove":
                if not db.execute("DELETE FROM links WHERE id=? AND (sender=? OR recipient=?)",
                                  (data.id, uid, uid)).rowcount:
                    raise HTTPException(409, "stale")
            elif action == "delete":
                if db.execute("SELECT 1 FROM teams WHERE owner=?", (uid,)).fetchone():
                    raise HTTPException(409, "team_owner")
                db.execute("DELETE FROM users WHERE id=?", (uid,))
                return {"deleted": True}
            links = db.execute("""
                SELECT l.id,u.name,u.id AS peer,
                  CASE WHEN l.accepted THEN 'connected'
                       WHEN l.sender=? THEN 'outgoing' ELSE 'incoming' END AS status
                FROM links l JOIN users u ON u.id=CASE WHEN l.sender=? THEN l.recipient ELSE l.sender END
                WHERE l.sender=? OR l.recipient=? ORDER BY l.rowid DESC
            """, (uid, uid, uid, uid))
            invite = db.execute("SELECT expires FROM invites WHERE owner=? AND expires>?", (uid, now)).fetchone()
            pending = db.execute("SELECT count(*) FROM members WHERE user=? AND pending IS NOT NULL",
                                 (uid,)).fetchone()[0]
            return {"team_invites": pending, "id": uid, "name": user["name"], "links": [dict(row) for row in links],
                    "ttl": invite[0] - now if invite else 0}

    @app.middleware("http")
    async def no_cache(request: Request, call_next):
        if int(request.headers.get("content-length", "0")) > (8192 if request.url.path == "/v1/teams" else 2048):
            return Response(status_code=413)
        response = await call_next(request)
        response.headers["Cache-Control"] = "no-store"
        return response

    @app.post("/v1/register")
    def register(profile: Profile, request: Request):
        throttle(request, "register")
        return run("register", data=profile)

    @app.post("/v1/request")
    def connect(invite: Invitation, request: Request, authorization: str = Header(default="")):
        throttle(request, "request")
        return run("request", authorization, invite)

    @app.post("/v1/accept")
    def accept(link: Link, authorization: str = Header(default="")):
        return run("accept", authorization, link)

    @app.post("/v1/remove")
    def remove(link: Link, authorization: str = Header(default="")):
        return run("remove", authorization, link)

    @app.post("/v1/teams")
    def teams(command: TeamCommand, authorization: str = Header(default="")):
        return run("teams", authorization, command)

    def endpoint(action):
        def handle(authorization: str = Header(default="")):
            return run(action, authorization)
        return handle

    for action in ("state", "invite", "revoke", "delete"):
        app.post("/v1/" + action)(endpoint(action))
    return app


def factory():
    return create_app(Path(os.getenv("RIPPLE_DB", "data/connections.sqlite3")))
