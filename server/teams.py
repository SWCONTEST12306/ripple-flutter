"""Team operations run inside the connection service's authenticated transaction."""
from datetime import date
import secrets
import unicodedata
from typing import Annotated, Literal

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field, field_validator

if __package__:
    from .meetings import MEETING_SCHEMA, run_meeting
else:
    from meetings import MEETING_SCHEMA, run_meeting

TEAM_SCHEMA = """
CREATE TABLE IF NOT EXISTS teams (
  id TEXT PRIMARY KEY, name TEXT NOT NULL,
  owner TEXT NOT NULL REFERENCES users(id) ON DELETE RESTRICT
);
CREATE TABLE IF NOT EXISTS members (
  id TEXT PRIMARY KEY, team TEXT NOT NULL REFERENCES teams(id) ON DELETE CASCADE,
  user TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  pending TEXT REFERENCES links(id) ON DELETE CASCADE, UNIQUE(team,user)
);
CREATE INDEX IF NOT EXISTS member_user ON members(user);
CREATE TABLE IF NOT EXISTS tasks (
  id TEXT PRIMARY KEY, team TEXT NOT NULL REFERENCES teams(id) ON DELETE CASCADE,
  creator TEXT REFERENCES members(id) ON DELETE SET NULL,
  title TEXT NOT NULL, note TEXT NOT NULL, due TEXT, version INTEGER NOT NULL DEFAULT 1
);
CREATE INDEX IF NOT EXISTS task_team ON tasks(team);
CREATE TABLE IF NOT EXISTS assignments (
  task TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
  member TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE,
  status TEXT NOT NULL DEFAULT 'todo' CHECK(status IN ('todo','doing','done')),
  PRIMARY KEY(task,member)
);
CREATE TRIGGER IF NOT EXISTS member_departure BEFORE DELETE ON members BEGIN
  UPDATE tasks SET version=version+1
    WHERE id IN (SELECT task FROM assignments WHERE member=OLD.id);
END;
""" + MEETING_SCHEMA

Key = Annotated[str, Field(pattern=r"^[a-f0-9]{32}$")]
Status = Literal["todo", "doing", "done"]


class Command(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True, strict=True)


class ListTeams(Command):
    op: Literal["list", "agenda"]


class Create(Command):
    op: Literal["create"]
    name: str = Field(min_length=1, max_length=32)


class Reply(Command):
    op: Literal["accept", "decline"]
    member: Key


class InTeam(Command):
    team: Key


class Manage(InTeam):
    op: Literal["detail", "leave", "dissolve"]


class Invite(InTeam):
    op: Literal["invite"]
    peer: str = Field(pattern=r"^[a-f0-9]{16}$")


class Remove(InTeam):
    op: Literal["remove", "revoke"]
    member: Key


class TaskFields(InTeam):
    title: str = Field(min_length=1, max_length=64)
    note: str = Field(default="", max_length=300)
    due: str | None = None
    assignees: list[Key] = Field(min_length=1, max_length=32)

    @field_validator("due")
    @classmethod
    def valid_date(cls, value):
        if value is not None and date.fromisoformat(value).isoformat() != value:
            raise ValueError("Invalid date")
        return value


class AddTask(TaskFields):
    op: Literal["task_create"]


class ExistingTask(InTeam):
    task: Key
    version: int = Field(gt=0, le=2**63-1)


class EditTask(TaskFields, ExistingTask):
    op: Literal["task_edit"]


class DeleteTask(ExistingTask):
    op: Literal["task_delete"]


class Progress(ExistingTask):
    op: Literal["progress"]
    previous: Status
    status: Status


class MeetingCommand(ExistingTask):
    pass


class ReadMeeting(MeetingCommand):
    op: Literal["meeting"]


class StartMeeting(MeetingCommand):
    op: Literal["start_meeting"]
    begin: int
    until: int
    offset: int = Field(ge=-720, le=840)
    duration: Literal[30, 60, 90, 120]


class RoundCommand(MeetingCommand):
    meeting: Key
    revision: int = Field(gt=0)


class Reschedule(RoundCommand):
    op: Literal["reschedule"]
    begin: int
    until: int
    offset: int = Field(ge=-720, le=840)
    reason: Literal["conflict", "delay", "change", "deadline"]
    delay: Literal[0, 15, 30, 60, 90, 120] = 0


class SlotScore(Command):
    slot: int
    score: int = Field(ge=0, le=100)
    energy: int = Field(ge=0, le=100)
    minutes: int = Field(ge=0, le=144000)


class Availability(RoundCommand):
    op: Literal["availability"]
    slots: list[int] = Field(max_length=48)
    scores: list[SlotScore] = Field(default_factory=list, max_length=48)


class Vote(RoundCommand):
    op: Literal["vote"]
    slot: int


class CancelMeeting(RoundCommand):
    op: Literal["cancel_meeting"]


TeamCommand = Annotated[
    ListTeams | Create | Reply | Manage | Invite | Remove | AddTask | EditTask | DeleteTask | Progress
    | ReadMeeting | StartMeeting | Reschedule | Availability | Vote | CancelMeeting,
    Field(discriminator="op"),
]


def key():
    return secrets.token_hex(16)


def check(condition, detail="team_stale", code=409):
    if not condition:
        raise HTTPException(code, detail)


def check_label(text):
    check(all(unicodedata.category(c) not in {"Cc", "Cf", "Cs"} for c in text),
          "team_label", 422)


def rows(db, sql, *params):
    return [dict(row) for row in db.execute(sql, params)]


def overview(db, uid):
    teams = rows(db, """
        SELECT t.id,t.name,t.owner,u.name AS leader,m.id AS member,m.pending IS NOT NULL AS invited
        FROM members m JOIN teams t ON t.id=m.team JOIN users u ON u.id=t.owner
        WHERE m.user=? ORDER BY m.rowid DESC
    """, uid)
    return {"teams": teams}


def detail(db, uid, team):
    current = db.execute("""
        SELECT t.id,t.name,t.owner,m.id AS me FROM teams t JOIN members m ON t.id=m.team
        WHERE t.id=? AND m.user=? AND m.pending IS NULL
    """, (team, uid)).fetchone()
    check(current, "team_access", 403)
    result = dict(current)
    owner = current["owner"] == uid
    members = rows(db, """
        SELECT m.id,m.user,u.name,m.pending IS NOT NULL AS invited
        FROM members m JOIN users u ON u.id=m.user WHERE m.team=? AND (m.pending IS NULL OR ?)
        ORDER BY m.rowid
    """, team, owner)
    result["members"] = members
    if owner:
        result["partners"] = rows(db, """
            SELECT u.id,u.name FROM links l JOIN users u
            ON u.id=CASE WHEN l.sender=? THEN l.recipient ELSE l.sender END
            WHERE l.accepted=1 AND (l.sender=? OR l.recipient=?)
            AND NOT EXISTS(SELECT 1 FROM members WHERE team=? AND user=u.id)
            ORDER BY u.name,u.id
        """, uid, uid, uid, team)
    tasks = rows(db, """
        SELECT id,title,note,due,creator,version FROM tasks WHERE team=?
        ORDER BY due IS NULL,due,rowid DESC
    """, team)
    by_id = {task["id"]: task for task in tasks}
    for task in tasks:
        task["progress"] = {}
    for task, member, status in db.execute("""
        SELECT a.task,a.member,a.status FROM assignments a JOIN tasks t ON t.id=a.task
        WHERE t.team=?
    """, (team,)):
        by_id[task]["progress"][member] = status
    for row in db.execute("""
        SELECT m.task,m.confirmed,m.duration,r.meeting AS changing FROM meetings m
        JOIN tasks t ON m.task=t.id LEFT JOIN reschedules r ON r.meeting=m.id
        WHERE t.team=?
    """, (team,)):
        item = by_id[row["task"]]
        if row["confirmed"] is not None or current["me"] in item["progress"]:
            item["meeting"] = {"confirmed": row["confirmed"], "duration": row["duration"]}
            if row["changing"]:
                item["meeting"]["changing"] = True
    result["tasks"] = tasks
    return {"detail": result}


def update_task(db, cmd, me, owner):
    if isinstance(cmd, ExistingTask):
        task = cmd.task
        old = db.execute("SELECT creator,version FROM tasks WHERE id=? AND team=?",
                         (task, cmd.team)).fetchone()
        check(old and old["version"] == cmd.version)
        if isinstance(cmd, Progress):
            # A teammate's progress update must not invalidate mine.
            check(db.execute("""
                UPDATE assignments SET status=? WHERE task=? AND member=? AND status=?
            """, (cmd.status, task, me, cmd.previous)).rowcount)
            return
        check(owner or old["creator"] == me, "team_permission", 403)
        if isinstance(cmd, DeleteTask):
            db.execute("DELETE FROM tasks WHERE id=?", (task,))
            return

    check_label(cmd.title)
    selected = set(cmd.assignees)
    active = {row[0] for row in db.execute(
        "SELECT id FROM members WHERE team=? AND pending IS NULL", (cmd.team,))}
    check(len(selected) == len(cmd.assignees) and selected <= active, "team_assignees")
    if isinstance(cmd, AddTask):
        count = db.execute("SELECT count(*) FROM tasks WHERE team=?", (cmd.team,)).fetchone()[0]
        check(count < 200, "task_limit")
        task = key()
        db.execute("INSERT INTO tasks(id,team,creator,title,note,due) VALUES(?,?,?,?,?,?)",
                   (task, cmd.team, me, cmd.title, cmd.note, cmd.due))
    else:
        db.execute("UPDATE tasks SET title=?,note=?,due=?,version=version+1 WHERE id=?",
                   (cmd.title, cmd.note, cmd.due, task))
        previous = {row[0] for row in db.execute(
            "SELECT member FROM assignments WHERE task=?", (task,))}
        db.executemany("DELETE FROM assignments WHERE task=? AND member=?",
                       [(task, member) for member in previous - selected])
        selected -= previous
    db.executemany("INSERT INTO assignments(task,member) VALUES(?,?)",
                   [(task, member) for member in selected])


def run_team(db, uid, cmd, now):
    if isinstance(cmd, ListTeams):
        if cmd.op == "agenda":
            agenda = rows(db, """
                SELECT t.team,g.name AS team_name,t.id AS task,t.title,t.due,m.id,m.confirmed,m.duration,
                       r.reason,r.delay,r.starter=member.id AS mine,
                       EXISTS(SELECT 1 FROM replies x WHERE x.meeting=m.id AND x.member=member.id) AS replied,
                       (SELECT group_concat(h.slot) FROM meeting_history h WHERE h.meeting=m.id) AS prior
                FROM members member JOIN assignments a ON a.member=member.id
                JOIN tasks t ON t.id=a.task JOIN teams g ON g.id=t.team JOIN meetings m ON m.task=t.id
                LEFT JOIN reschedules r ON r.meeting=m.id
                WHERE member.user=? AND member.pending IS NULL AND m.confirmed IS NOT NULL
                  AND (m.confirmed + m.duration > ? OR r.meeting IS NOT NULL)
                  AND EXISTS(SELECT 1 FROM assignments x WHERE x.task=t.id AND x.status<>'done')
                ORDER BY r.meeting IS NULL,m.confirmed
            """, uid, now // 60)
            for item in agenda:
                previous = item.pop("prior")
                item["history"] = [int(t) for t in previous.split(",")] if previous else []
            return {"agenda": agenda}
        return overview(db, uid)
    if isinstance(cmd, Create):
        check_label(cmd.name)
        team = key()
        db.execute("INSERT INTO teams VALUES(?,?,?)", (team, cmd.name, uid))
        db.execute("INSERT INTO members VALUES(?,?,?,NULL)", (key(), team, uid))
        return detail(db, uid, team)
    if isinstance(cmd, Reply):
        invite = db.execute("SELECT team FROM members WHERE id=? AND user=? AND pending IS NOT NULL",
                            (cmd.member, uid)).fetchone()
        check(invite)
        if cmd.op == "decline":
            db.execute("DELETE FROM members WHERE id=?", (cmd.member,))
            return overview(db, uid)
        db.execute("UPDATE members SET pending=NULL WHERE id=?", (cmd.member,))
        return detail(db, uid, invite[0])

    team = cmd.team
    if cmd.op == "detail":
        return detail(db, uid, team)
    membership = db.execute("""
        SELECT m.id,t.owner FROM members m JOIN teams t ON t.id=m.team
        WHERE team=? AND user=? AND pending IS NULL
    """, (team, uid)).fetchone()
    check(membership, "team_access", 403)
    me, leader = membership
    owner = uid == leader
    if isinstance(cmd, MeetingCommand):
        return run_meeting(db, cmd, me, now)
    if cmd.op in {"invite", "remove", "revoke", "dissolve"}:
        check(owner, "team_permission", 403)
    if cmd.op == "dissolve":
        db.execute("DELETE FROM teams WHERE id=?", (team,))
        return overview(db, uid)
    if cmd.op == "leave":
        check(not owner, "team_owner")
        db.execute("DELETE FROM members WHERE id=?", (me,))
        return overview(db, uid)
    if isinstance(cmd, Invite):
        link = db.execute("""
            SELECT id FROM links WHERE accepted=1 AND
            ((sender=? AND recipient=?) OR (sender=? AND recipient=?))
        """, (uid, cmd.peer, cmd.peer, uid)).fetchone()
        check(link, "team_partner")
        count = db.execute("SELECT count(*) FROM members WHERE team=?", (team,)).fetchone()[0]
        check(count < 32, "member_limit")
        check(db.execute("INSERT OR IGNORE INTO members VALUES(?,?,?,?)",
                         (key(), team, cmd.peer, link[0])).rowcount)
    elif isinstance(cmd, Remove):
        check(db.execute("""
            DELETE FROM members WHERE team=? AND id=? AND user<>? AND (pending IS NOT NULL)=?
        """, (team, cmd.member, uid, cmd.op == "revoke")).rowcount)
    else:
        update_task(db, cmd, me, owner)
    return detail(db, uid, team)
