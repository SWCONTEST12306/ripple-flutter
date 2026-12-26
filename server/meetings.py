"""One availability round per shared task. Instants are UTC epoch minutes."""
from datetime import datetime, timezone
import json
import secrets

from fastapi import HTTPException

MEETING_SCHEMA = """
CREATE TABLE IF NOT EXISTS meetings (
  id TEXT PRIMARY KEY, task TEXT UNIQUE NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
  begin INTEGER NOT NULL, until INTEGER NOT NULL, duration INTEGER NOT NULL,
  revision INTEGER NOT NULL DEFAULT 1, confirmed INTEGER
);
CREATE TABLE IF NOT EXISTS replies (
  meeting TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
  member TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE,
  slots TEXT NOT NULL, vote INTEGER, PRIMARY KEY(meeting,member)
);
CREATE TRIGGER IF NOT EXISTS meeting_removed_assignee AFTER DELETE ON assignments BEGIN
  DELETE FROM meetings WHERE task=OLD.task;
END;
CREATE TRIGGER IF NOT EXISTS meeting_added_assignee AFTER INSERT ON assignments BEGIN
  DELETE FROM meetings WHERE task=NEW.task;
END;
CREATE TRIGGER IF NOT EXISTS meeting_changed_due AFTER UPDATE OF due ON tasks
WHEN OLD.due IS NOT NEW.due BEGIN
  DELETE FROM meetings WHERE task=NEW.id;
END;
"""


def require(value, reason="round_stale"):
    if not value:
        raise HTTPException(409, reason)


def read_round(db, task, me, people, now):
    row = db.execute("SELECT * FROM meetings WHERE task=?", (task,)).fetchone()
    if not row:
        return None
    meeting = dict(row)
    if meeting["confirmed"] is not None:
        return meeting
    responses = db.execute("SELECT member,slots,vote FROM replies WHERE meeting=?", (row["id"],))
    slots = {}
    votes = {}
    for member, choices, vote in responses:
        slots[member] = set(json.loads(choices))
        if vote is not None and vote > now:
            votes[member] = vote
    # Only disclose my own selection and the intersection once everyone replied.
    common = set.intersection(*slots.values()) if slots.keys() == people else set()
    # Re-evaluate on each read and within the serialized voting transaction:
    # a different team may have confirmed a slot after replies were submitted.
    if common:
        busy = db.execute("""
            SELECT DISTINCT m.confirmed,m.confirmed+m.duration
            FROM meetings m JOIN assignments a ON a.task=m.task
            JOIN members other ON other.id=a.member JOIN members mine ON mine.user=other.user
            JOIN assignments b ON b.member=mine.id
            WHERE b.task=? AND m.confirmed < ? AND m.confirmed+m.duration > ?
        """, (task, row["until"], row["begin"]))
        for start, end in busy:
            common = {t for t in common if t >= end or t + row["duration"] <= start}
    votes = {member: t for member, t in votes.items() if t in common}
    meeting.update(responded=sorted(slots), mine=sorted(slots.get(me, [])),
                   options=sorted(t for t in common if t > now), votes=votes)
    return meeting


def start_round(db, cmd, task, now):
    first = cmd.begin + cmd.offset
    last = cmd.until + cmd.offset
    require(now < cmd.until <= now + 366 * 1440 and
            now - 1440 < cmd.begin <= cmd.until - cmd.duration and
            first // 1440 == (last - 1) // 1440 and first % 30 == last % 30 == 0 and
            cmd.begin + ((cmd.until - cmd.begin - cmd.duration) // 30) * 30 > now,
            "round_window")
    day = datetime.fromtimestamp(first * 60, timezone.utc).date().isoformat()
    require(task["due"] is None or day <= task["due"], "round_due")
    db.execute("INSERT INTO meetings(id,task,begin,until,duration) VALUES(?,?,?,?,?)",
               (secrets.token_hex(16), cmd.task, cmd.begin, cmd.until, cmd.duration))


def invalidate_conflicting_votes(db, task, start, end):
    # A hidden vote must not become consent again if this booking is cancelled.
    # Find other rounds with a shared user, even across different teams.
    affected = db.execute("""
        SELECT DISTINCT m.id, m.duration
        FROM assignments a JOIN members mine ON mine.id=a.member
        JOIN members other ON other.user=mine.user
        JOIN assignments b ON b.member=other.id JOIN meetings m ON m.task=b.task
        WHERE a.task=? AND m.confirmed IS NULL AND m.begin < ? AND m.until > ?
    """, (task, end, start)).fetchall()
    for meeting, duration in affected:
        changed = db.execute("""
            UPDATE replies SET vote=NULL WHERE meeting=? AND vote < ? AND vote + ? > ?
        """, (meeting, end, duration, start))
        if changed.rowcount:
            db.execute("UPDATE meetings SET revision=revision+1 WHERE id=?", (meeting,))


def run_meeting(db, cmd, me, now_seconds):
    now = now_seconds // 60
    task = db.execute("SELECT version,due FROM tasks WHERE team=? AND id=?",
                      (cmd.team, cmd.task)).fetchone()
    require(task and task["version"] == cmd.version, "team_stale")
    people = {r[0] for r in db.execute("SELECT member FROM assignments WHERE task=?", (cmd.task,))}
    if me not in people or len(people) < 2:
        raise HTTPException(403, "round_access")

    def snapshot():
        return read_round(db, cmd.task, me, people, now)

    current = snapshot()
    if cmd.op == "meeting":
        return {"meeting": current}
    if cmd.op == "start_meeting":
        require(not current)
        start_round(db, cmd, task, now)
        return {"meeting": snapshot()}

    require(current and cmd.meeting == current["id"] and cmd.revision == current["revision"])
    if cmd.op == "cancel_meeting":
        db.execute("DELETE FROM meetings WHERE id=?", (cmd.meeting,))
        return {"meeting": None}
    require(current["confirmed"] is None)
    require(current["until"] - current["duration"] > now, "round_window")
    if cmd.op == "availability":
        choices = sorted(set(cmd.slots))
        require(len(choices) == len(cmd.slots) and all(
            now < t and current["begin"] <= t <= current["until"] - current["duration"]
            and (t - current["begin"]) % 30 == 0 for t in choices), "round_window")
        if me in current["responded"] and choices != current["mine"]:
            db.execute("UPDATE replies SET vote=NULL WHERE meeting=?", (cmd.meeting,))
            db.execute("UPDATE meetings SET revision=revision+1 WHERE id=?", (cmd.meeting,))
        db.execute("""
            INSERT INTO replies(meeting,member,slots) VALUES(?,?,?)
            ON CONFLICT(meeting,member) DO UPDATE SET slots=excluded.slots
        """, (cmd.meeting, me, json.dumps(choices)))
    elif cmd.op == "vote":
        require(cmd.slot in current["options"], "round_option")
        db.execute("UPDATE replies SET vote=? WHERE meeting=? AND member=?",
                   (cmd.slot, cmd.meeting, me))
        current["votes"][me] = cmd.slot
        if len(current["votes"]) == len(people) and set(current["votes"].values()) == {cmd.slot}:
            db.execute("UPDATE meetings SET confirmed=?,revision=revision+1 WHERE id=?",
                       (cmd.slot, cmd.meeting))
            db.execute("DELETE FROM replies WHERE meeting=?", (cmd.meeting,))
            invalidate_conflicting_votes(db, cmd.task, cmd.slot, cmd.slot + current["duration"])
    return {"meeting": snapshot()}
