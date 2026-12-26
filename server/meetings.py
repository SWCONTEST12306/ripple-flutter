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
CREATE TABLE IF NOT EXISTS reschedules (
  meeting TEXT PRIMARY KEY REFERENCES meetings(id) ON DELETE CASCADE,
  starter TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE,
  begin INTEGER NOT NULL, until INTEGER NOT NULL, reason TEXT NOT NULL, delay INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS meeting_history (
  meeting TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
  slot INTEGER NOT NULL, PRIMARY KEY(meeting,slot)
);
CREATE TABLE IF NOT EXISTS replies (
  meeting TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
  member TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE,
  slots TEXT NOT NULL, vote INTEGER, PRIMARY KEY(meeting,member)
);
CREATE TABLE IF NOT EXISTS slot_scores (
  meeting TEXT NOT NULL, member TEXT NOT NULL, slot INTEGER NOT NULL,
  score INTEGER NOT NULL, energy INTEGER NOT NULL, minutes INTEGER NOT NULL,
  PRIMARY KEY(meeting,member,slot),
  FOREIGN KEY(meeting,member) REFERENCES replies(meeting,member) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS meeting_costs (
  meeting TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
  member TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE,
  minutes INTEGER NOT NULL, PRIMARY KEY(meeting,member)
);
CREATE TRIGGER IF NOT EXISTS meeting_removed_assignee AFTER DELETE ON assignments BEGIN
  DELETE FROM meetings WHERE task=OLD.task;
END;
CREATE TRIGGER IF NOT EXISTS meeting_added_assignee AFTER INSERT ON assignments BEGIN
  DELETE FROM meetings WHERE task=NEW.task;
END;
-- Local energy estimates depend on the title. Keep any existing booking
-- while requiring fresh input for an open poll or a pending reschedule.
CREATE TRIGGER IF NOT EXISTS meeting_title_v4 AFTER UPDATE OF title ON tasks
WHEN OLD.title IS NOT NEW.title AND OLD.due IS NEW.due BEGIN
  UPDATE meetings SET revision=revision+1 WHERE task=NEW.id AND
    (confirmed IS NULL OR id IN (SELECT meeting FROM reschedules));
  DELETE FROM replies WHERE meeting IN (SELECT id FROM meetings WHERE task=NEW.id);
END;
-- Replace the V3 trigger which discarded a confirmed booking on deadline edits.
DROP TRIGGER IF EXISTS meeting_changed_due;
CREATE TRIGGER IF NOT EXISTS meeting_due_v43 AFTER UPDATE OF due ON tasks
WHEN OLD.due IS NOT NEW.due BEGIN
  DELETE FROM meetings WHERE task=NEW.id AND confirmed IS NULL;
  DELETE FROM replies WHERE meeting IN (SELECT id FROM meetings WHERE task=NEW.id);
  DELETE FROM reschedules WHERE meeting IN (SELECT id FROM meetings WHERE task=NEW.id);
  UPDATE meetings SET revision=revision+1 WHERE task=NEW.id;
END;
"""


def require(value, reason="round_stale"):
    if not value:
        raise HTTPException(409, reason)


def rank_options(db, team, people, options, ratings):
    """Balance overall fit, the least comfortable member and repeated moves."""
    if not options or any((member, slot) not in ratings for member in people for slot in options):
        return []
    history = dict(db.execute("""
        SELECT member, sum(minutes) FROM meeting_costs WHERE meeting IN (
            SELECT c.meeting FROM meeting_costs c JOIN meetings m ON c.meeting=m.id
            JOIN tasks t ON t.id=m.task WHERE t.team=?
            GROUP BY c.meeting ORDER BY max(c.rowid) DESC LIMIT 5
        ) GROUP BY member
    """, (team,)))
    least = min(history.get(member, 0) for member in people)
    result = []
    for slot in options:
        rows = [ratings[member, slot] for member in people]
        scores = [row["score"] for row in rows]
        moving = [row for row in rows if row["minutes"]]
        # Discount asking a previously burdened member to move again.
        repeat = max((history.get(row["member"], 0) - least for row in moving), default=0)
        penalty = min(12, repeat / 10)
        fit = 0.65 * sum(scores) / len(scores) + 0.35 * min(scores)
        result.append({
            "slot": slot, "score": max(0, round(fit - penalty)),
            "energy": round(sum(row["energy"] for row in rows) / len(rows)),
            "people": len(moving), "minutes": sum(row["minutes"] for row in rows),
            "fairness": round(penalty),
        })
    return sorted(result, key=lambda r: (-r["score"], r["people"], r["minutes"], r["slot"]))


def read_round(db, team, task, me, people, now):
    row = db.execute("SELECT * FROM meetings WHERE task=?", (task,)).fetchone()
    if not row:
        return None
    meeting = dict(row)
    meeting["ranking_enabled"] = True
    meeting["can_reschedule"] = True
    meeting["history"] = [r[0] for r in db.execute(
        "SELECT slot FROM meeting_history WHERE meeting=? ORDER BY rowid DESC", (row["id"],))]
    move = db.execute("SELECT * FROM reschedules WHERE meeting=?", (row["id"],)).fetchone()
    if move:
        # The original booking stays in meetings until the last vote commits.
        meeting.update(original=row["confirmed"], confirmed=None, begin=move["begin"],
                       until=move["until"], reason=move["reason"], delay=move["delay"],
                       starter=move["starter"])
    if meeting["confirmed"] is not None:
        cost = db.execute("SELECT minutes FROM meeting_costs WHERE meeting=? AND member=?",
                          (row["id"], me)).fetchone()
        meeting["my_minutes"] = cost[0] if cost else 0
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
            WHERE b.task=? AND m.task<>b.task AND m.confirmed < ? AND m.confirmed+m.duration > ?
        """, (task, meeting["until"], meeting["begin"]))
        for start, end in busy:
            common = {t for t in common if t >= end or t + row["duration"] <= start}
    votes = {member: t for member, t in votes.items() if t in common}
    meeting.update(responded=sorted(slots), mine=sorted(slots.get(me, [])),
                   options=sorted(t for t in common if t > now), votes=votes)
    ratings = {(r["member"], r["slot"]): r for r in db.execute(
        "SELECT member,slot,score,energy,minutes FROM slot_scores WHERE meeting=?", (row["id"],))}
    meeting["my_scores"] = [
        {k: r[k] for k in ("slot", "score", "energy", "minutes")}
        for (member, _), r in ratings.items() if member == me
    ]
    meeting["ranking"] = rank_options(db, team, people, meeting["options"], ratings)
    return meeting


def check_window(cmd, task, now, duration):
    first = cmd.begin + cmd.offset
    last = cmd.until + cmd.offset
    require(now < cmd.until <= now + 366 * 1440 and
            now - 1440 < cmd.begin <= cmd.until - duration and
            first // 1440 == (last - 1) // 1440 and first % 30 == last % 30 == 0 and
            cmd.begin + ((cmd.until - cmd.begin - duration) // 30) * 30 > now,
            "round_window")
    day = datetime.fromtimestamp(first * 60, timezone.utc).date().isoformat()
    require(task["due"] is None or day <= task["due"], "round_due")


def start_round(db, cmd, task, now):
    check_window(cmd, task, now, cmd.duration)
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
        LEFT JOIN reschedules r ON r.meeting=m.id
        WHERE a.task=? AND a.task<>b.task AND (m.confirmed IS NULL OR r.meeting IS NOT NULL)
          AND coalesce(r.begin,m.begin) < ? AND coalesce(r.until,m.until) > ?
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
        return read_round(db, cmd.team, cmd.task, me, people, now)

    current = snapshot()
    if cmd.op == "meeting":
        return {"meeting": current}
    if cmd.op == "start_meeting":
        require(not current)
        start_round(db, cmd, task, now)
        return {"meeting": snapshot()}

    require(current and cmd.meeting == current["id"] and cmd.revision == current["revision"])
    if cmd.op == "reschedule":
        original = current["confirmed"]
        require(original is not None and original + current["duration"] > now)
        require((cmd.reason == "delay") == (cmd.delay > 0), "round_window")
        check_window(cmd, task, now, current["duration"])
        require(any(t > now and t != original and (not cmd.delay or t >= original+cmd.delay)
                    for t in range(cmd.begin, cmd.until-current["duration"]+1, 30)), "round_window")
        db.execute("INSERT INTO reschedules VALUES(?,?,?,?,?,?)",
                   (cmd.meeting, me, cmd.begin, cmd.until, cmd.reason, cmd.delay))
        db.execute("UPDATE meetings SET revision=revision+1 WHERE id=?", (cmd.meeting,))
        return {"meeting": snapshot()}
    if cmd.op == "cancel_meeting":
        if current.get("original") is not None:
            db.execute("DELETE FROM reschedules WHERE meeting=?", (cmd.meeting,))
            db.execute("DELETE FROM replies WHERE meeting=?", (cmd.meeting,))
            db.execute("UPDATE meetings SET revision=revision+1 WHERE id=?", (cmd.meeting,))
            return {"meeting": snapshot()}
        db.execute("DELETE FROM meetings WHERE id=?", (cmd.meeting,))
        return {"meeting": None}
    require(current["confirmed"] is None)
    require(current["until"] - current["duration"] > now, "round_window")
    if cmd.op == "availability":
        choices = sorted(set(cmd.slots))
        require(len(choices) == len(cmd.slots) and all(
            t != current.get("original") and
            (not current.get("delay") or t >= current["original"]+current["delay"]) and
            now < t and current["begin"] <= t <= current["until"] - current["duration"]
            and (t - current["begin"]) % 30 == 0 for t in choices), "round_window")
        scores = sorted((item.model_dump() for item in cmd.scores), key=lambda r: r["slot"])
        require(not scores or [r["slot"] for r in scores] == choices, "round_option")
        prior = sorted(current["my_scores"], key=lambda r: r["slot"])
        if me in current["responded"] and (choices != current["mine"] or prior != scores):
            db.execute("UPDATE replies SET vote=NULL WHERE meeting=?", (cmd.meeting,))
            db.execute("UPDATE meetings SET revision=revision+1 WHERE id=?", (cmd.meeting,))
        db.execute("""
            INSERT INTO replies(meeting,member,slots) VALUES(?,?,?)
            ON CONFLICT(meeting,member) DO UPDATE SET slots=excluded.slots
        """, (cmd.meeting, me, json.dumps(choices)))
        db.execute("DELETE FROM slot_scores WHERE meeting=? AND member=?", (cmd.meeting, me))
        db.executemany("INSERT INTO slot_scores VALUES(?,?,?,?,?,?)", [
            (cmd.meeting, me, r["slot"], r["score"], r["energy"], r["minutes"]) for r in scores
        ])
    elif cmd.op == "vote":
        require(cmd.slot in current["options"], "round_option")
        db.execute("UPDATE replies SET vote=? WHERE meeting=? AND member=?",
                   (cmd.slot, cmd.meeting, me))
        current["votes"][me] = cmd.slot
        if len(current["votes"]) == len(people) and set(current["votes"].values()) == {cmd.slot}:
            if current.get("original") is not None:
                db.execute("INSERT OR IGNORE INTO meeting_history VALUES(?,?)",
                           (cmd.meeting, current["original"]))
                db.execute("DELETE FROM reschedules WHERE meeting=?", (cmd.meeting,))
                db.execute("DELETE FROM meeting_costs WHERE meeting=?", (cmd.meeting,))
            db.execute("UPDATE meetings SET confirmed=?,begin=?,until=?,revision=revision+1 WHERE id=?",
                       (cmd.slot, current["begin"], current["until"], cmd.meeting))
            db.execute("""
                INSERT INTO meeting_costs SELECT meeting,member,minutes FROM slot_scores
                WHERE meeting=? AND slot=?
            """, (cmd.meeting, cmd.slot))
            db.execute("DELETE FROM replies WHERE meeting=?", (cmd.meeting,))
            invalidate_conflicting_votes(db, cmd.task, cmd.slot, cmd.slot + current["duration"])
    return {"meeting": snapshot()}
