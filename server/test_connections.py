import json
from http.client import HTTPConnection
from pathlib import Path
import socket
import sqlite3
from contextlib import closing
import tempfile
import threading
import time
import unittest

import uvicorn

from connections import create_app, digest, SCHEMA, TTL


class ConnectionsTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / "test.db"
        self.now = 100000
        self.start_server()
        self.addCleanup(self.stop_server)
        self.a = self.post("register", name="小明")
        self.b = self.post("register", name="小明")

    def start_server(self):
        listener = socket.socket()
        listener.bind(("127.0.0.1", 0))
        self.port = listener.getsockname()[1]
        app = create_app(self.path, clock=lambda: self.now)
        self.server = uvicorn.Server(uvicorn.Config(app, access_log=False, log_level="warning"))
        self.thread = threading.Thread(target=self.server.run, kwargs={"sockets": [listener]}, daemon=True)
        self.thread.start()
        for _ in range(100):
            if self.server.started:
                return
            time.sleep(0.05)
        self.fail("Server did not start")

    def stop_server(self):
        self.server.should_exit = True
        self.thread.join(5)
        self.assertFalse(self.thread.is_alive())

    def post(self, action, user=None, expected=200, **payload):
        http = HTTPConnection("127.0.0.1", self.port, timeout=4)
        try:
            headers = {"Content-Type": "application/json"}
            if user:
                headers["Authorization"] = "Bearer " + user["token"]
            http.request("POST", "/v1/" + action, json.dumps(payload), headers)
            response = http.getresponse()
            body = json.loads(response.read())
            self.assertEqual(response.status, expected, body)
            return body
        finally:
            http.close()

    def make_team(self):
        self.c = self.post("register", name="丙")
        self.team = self.post("teams", self.a, op="create", name="涟漪")["detail"]["id"]
        code = self.post("invite", self.a)["code"]
        self.link = self.post("request", self.b, code=code)["links"][0]["id"]
        self.in_team(self.a, "invite", 409, peer=self.b["id"])
        self.post("accept", self.a, id=self.link)
        self.in_team(self.a, "invite", peer=self.b["id"])
        return self.post("teams", self.b, op="list")["teams"][0]["member"]

    def in_team(self, who, op="detail", expected=200, **kwargs):
        return self.post("teams", who, expected, op=op, team=self.team, **kwargs)

    def test_upgrade_from_connection_only_database(self):
        self.stop_server()
        self.path = self.path.with_name("v1.db")
        with closing(sqlite3.connect(self.path)) as db, db:
            db.executescript(SCHEMA)
            for user in (self.a, self.b):
                db.execute("INSERT INTO users VALUES(?,?,?)",
                           (user["id"], user["name"], digest(user["token"])))
            db.execute("INSERT INTO links VALUES(?,?,?,1)",
                       ("a" * 32, self.a["id"], self.b["id"]))
        self.start_server()
        self.assertEqual(self.post("state", self.a)["links"][0]["peer"], self.b["id"])
        self.team = self.post("teams", self.a, op="create", name="涟漪")["detail"]["id"]
        self.in_team(self.a, "invite", peer=self.b["id"])
        old = self.post("teams", self.b, op="list")["teams"][0]["member"]
        self.in_team(self.a, "revoke", member=old)
        self.post("teams", self.b, 409, op="accept", member=old)
        self.in_team(self.a, "invite", peer=self.b["id"])
        new = self.post("teams", self.b, op="list")["teams"][0]["member"]
        self.post("teams", self.b, op="accept", member=new)
        self.in_team(self.a, "remove", 409, member=old)
        self.in_team(self.a, "remove", member=new)
        self.in_team(self.b, expected=403)
        self.assertEqual(self.post("state", self.b)["links"][0]["status"], "connected")

    def test_team_consent_and_link_lifecycle(self):
        self.post("teams", expected=401, op="list")
        self.post("teams", self.a, 422, op="create", name=" ")
        invitation = self.make_team()
        self.assertEqual(self.post("state", self.b)["team_invites"], 1)
        self.in_team(self.b, expected=403)
        self.in_team(self.c, expected=403)
        self.post("teams", self.c, 409, op="accept", member=invitation)
        self.post("teams", self.b, op="decline", member=invitation)
        self.in_team(self.a, "invite", peer=self.b["id"])
        self.post("teams", self.b, 409, op="accept", member=invitation)
        self.post("remove", self.a, id=self.link)
        self.assertFalse(self.post("teams", self.b, op="list")["teams"])
        self.assertEqual(len(self.in_team(self.a)["detail"]["members"]), 1)
        self.post("delete", self.a, 409)
        self.in_team(self.a, "leave", 409)
        self.in_team(self.a, "dissolve")
        self.post("delete", self.a)

    def test_shared_task_permissions_progress_and_restart(self):
        invitation = self.make_team()
        a = self.in_team(self.a)["detail"]["me"]
        b = invitation
        fields = dict(title="提交作品", due="2027-01-20", assignees=[a, b])
        self.in_team(self.a, "task_create", 409, **fields)
        self.post("teams", self.b, op="accept", member=invitation)
        self.in_team(self.a, "revoke", 409, member=invitation)
        self.in_team(self.b, "dissolve", 403)
        self.in_team(self.b, "invite", 403, peer=self.c["id"])
        self.post("remove", self.a, id=self.link)
        self.in_team(self.b, "task_create", 422, **dict(fields, due="2027-02-29"))
        self.in_team(self.a, "task_create", 422, **fields, itinerary=[])
        self.in_team(self.a, "task_create", 409, **dict(fields, assignees=[a, a]))
        task = self.in_team(self.a, "task_create", **fields)["detail"]["tasks"][0]
        ref = dict(task=task["id"], version=1)
        self.in_team(self.b, "task_edit", 403, **fields, **ref)
        self.in_team(self.b, "task_delete", 403, **ref)
        self.in_team(self.c, "progress", 403, **ref, previous="todo", status="done")
        self.in_team(self.b, "progress", **ref, previous="todo", status="done")
        self.in_team(self.b, "progress", 409, **ref, previous="todo", status="doing")
        self.in_team(self.a, "progress", **ref, previous="todo", status="doing")
        self.in_team(self.a, "task_edit", **fields, **ref, note="检查附件")
        self.in_team(self.a, "task_delete", 409, **ref)
        self.stop_server()
        self.start_server()
        saved = self.in_team(self.b)["detail"]["tasks"][0]
        self.assertEqual(saved["progress"], {a: "doing", b: "done"})
        self.assertEqual(saved["note"], "检查附件")
        self.in_team(self.a, "task_edit", **dict(fields, assignees=[b]), task=task["id"], version=2)
        self.in_team(self.a, "progress", 409, task=task["id"], version=3, previous="todo", status="done")
        self.in_team(self.b, "leave")
        self.in_team(self.b, expected=403)
        saved = self.in_team(self.a)["detail"]["tasks"][0]
        self.assertEqual(saved["progress"], {})
        self.assertEqual(saved["version"], 4)
        self.in_team(self.a, "task_delete", task=task["id"], version=4)
        self.assertFalse(self.in_team(self.a)["detail"]["tasks"])

    def test_cross_team_isolation_and_deletion(self):
        b = self.make_team()
        self.post("teams", self.b, op="accept", member=b)
        other = self.post("teams", self.a, op="create", name="另一组")["detail"]
        self.in_team(self.b, "task_create", 409, title="跨组", assignees=[other["me"]])
        task = self.in_team(self.b, "task_create", title="搭建", assignees=[b])["detail"]["tasks"][0]
        self.post("teams", self.a, 409, op="task_delete", team=other["id"], task=task["id"], version=1)
        self.post("delete", self.b)
        saved = self.in_team(self.a)["detail"]["tasks"][0]
        self.assertIsNone(saved["creator"])
        self.assertFalse(saved["progress"])
        self.in_team(self.a, "dissolve")
        self.in_team(self.a, expected=403)

    def start_meeting(self):
        b = self.make_team()
        self.post("teams", self.b, op="accept", member=b)
        a = self.in_team(self.a)["detail"]["me"]
        self.participants = [a, b]
        return self.new_round()

    def new_round(self):
        task = self.in_team(self.a, "task_create", title="排练",
                            assignees=self.participants)["detail"]["tasks"][0]
        ref = {"task": task["id"], "version": 1}
        meeting = self.in_team(self.a, "start_meeting", **ref, begin=1980, until=2220,
                               offset=0, duration=60)["meeting"]
        return dict(ref, meeting=meeting["id"], revision=1)

    def test_availability_privacy_votes_and_stale_edits(self):
        ref = self.start_meeting()
        task = dict(task=ref["task"], version=1)
        self.in_team(self.a, "availability", 422, **ref, slots=[1980], title="private")
        self.in_team(self.a, "availability", 409, **ref, slots=[1981])
        self.in_team(self.a, "availability", 409, **ref, slots=[2190])
        self.in_team(self.a, "availability", **ref, slots=[1980, 2010, 2040])
        other = self.in_team(self.b, "meeting", **task)["meeting"]
        self.assertEqual(other["mine"], [])
        self.assertEqual(other["options"], [])
        self.assertNotIn("2010", json.dumps(other))
        self.in_team(self.b, "vote", 409, **ref, slot=1980)
        result = self.in_team(self.b, "availability", **ref, slots=[1980, 2040, 2100])
        self.assertEqual(result["meeting"]["options"], [1980, 2040])
        self.in_team(self.a, "vote", 409, **ref, slot=2100)
        self.in_team(self.a, "vote", **ref, slot=1980)
        split = self.in_team(self.b, "vote", **ref, slot=2040)["meeting"]
        self.assertIsNone(split["confirmed"])
        none = self.in_team(self.a, "availability", **ref, slots=[])["meeting"]
        self.assertEqual(none["votes"], {})
        self.assertEqual(none["options"], [])
        self.in_team(self.b, "vote", 409, **ref, slot=2040)
        ref["revision"] = 2
        self.in_team(self.a, "availability", **ref, slots=[2040])
        ref["revision"] = 3
        self.in_team(self.a, "vote", **ref, slot=2040)
        self.stop_server()
        self.start_server()
        final = self.in_team(self.b, "vote", **ref, slot=2040)["meeting"]
        self.assertEqual(final["confirmed"], 2040)
        self.assertNotIn("mine", final)
        self.assertEqual(self.in_team(self.a)["detail"]["tasks"][0]["meeting"]["confirmed"], 2040)
        self.in_team(self.a, "cancel_meeting", 409, **ref)
        ref["revision"] = final["revision"]
        self.in_team(self.a, "availability", 409, **ref, slots=[])
        self.in_team(self.a, "cancel_meeting", **ref)
        self.assertIsNone(self.in_team(self.b, "meeting", **task)["meeting"])

    def test_task_rename_invalidates_scores_and_votes_before_confirmation(self):
        ref = self.start_meeting()
        scores = [dict(slot=1980, score=88, energy=82, minutes=0)]
        for who in (self.a, self.b):
            self.in_team(who, "availability", **ref, slots=[1980], scores=scores)
        self.in_team(self.a, "vote", **ref, slot=1980)
        self.in_team(self.a, "task_edit", task=ref["task"], version=1,
                     title="体能训练", assignees=self.participants)
        view = self.in_team(self.b, "meeting", task=ref["task"], version=2)["meeting"]
        self.assertEqual(view["ranking"], [])
        self.assertEqual(view["responded"], [])
        self.assertEqual(view["my_scores"], [])
        self.assertEqual(view["votes"], {})
        ref.update(version=2, revision=view["revision"])
        self.in_team(self.b, "vote", 409, **ref, slot=1980)
        for who in (self.a, self.b):
            self.in_team(who, "availability", **ref, slots=[1980], scores=scores)
        vote = self.in_team(self.b, "vote", **ref, slot=1980)["meeting"]
        self.assertIsNone(vote["confirmed"])
        final = self.in_team(self.a, "vote", **ref, slot=1980)["meeting"]
        self.assertEqual(final["confirmed"], 1980)

    def test_round_access_and_invalidation(self):
        ref = self.start_meeting()
        task = dict(task=ref["task"], version=1)
        code = self.post("invite", self.a)["code"]
        link = self.post("request", self.c, code=code)["links"][0]
        self.post("accept", self.a, id=link["id"])
        self.in_team(self.a, "invite", peer=self.c["id"])
        member = self.post("teams", self.c, op="list")["teams"][0]["member"]
        self.post("teams", self.c, op="accept", member=member)
        self.in_team(self.c, "meeting", 403, **task)
        self.in_team(self.c, "availability", 403, **ref, slots=[1980])
        self.in_team(self.c, "cancel_meeting", 403, **ref)
        self.in_team(self.a, "task_edit", **task, title="彩排", assignees=self.participants, due="1970-01-02")
        task["version"] = 2
        self.assertIsNone(self.in_team(self.a, "meeting", **task)["meeting"])
        self.in_team(self.a, "start_meeting", 409, **task, begin=3000, until=3150, duration=60, offset=0)
        self.in_team(self.a, "start_meeting", 409, **task, begin=1500, until=1650, duration=60, offset=0)
        self.in_team(self.a, "start_meeting", **task, begin=1980, until=2220, duration=60, offset=0)
        self.in_team(self.b, "leave")
        self.assertNotIn("meeting", self.in_team(self.a)["detail"]["tasks"][0])

    def test_round_prevents_double_booking_and_past_votes(self):
        first = self.start_meeting()
        second = self.new_round()
        for ref in (first, second):
            for who in (self.a, self.b):
                self.in_team(who, "availability", **ref, slots=[1980, 2010, 2040])
            self.in_team(self.a, "vote", **ref, slot=1980)
        self.in_team(self.b, "vote", **first, slot=1980)
        available = self.in_team(self.b, "meeting", task=second["task"], version=1)["meeting"]
        self.assertEqual(available["options"], [2040])
        self.assertFalse(available["votes"])
        self.in_team(self.b, "vote", 409, **second, slot=1980)
        self.assertGreater(available["revision"], second["revision"])
        second["revision"] = available["revision"]
        self.now = 2010 * 60
        self.in_team(self.a, "vote", 409, **second, slot=2010)
        for who in (self.a, self.b):
            result = self.in_team(who, "vote", **second, slot=2040)
        self.assertEqual(result["meeting"]["confirmed"], 2040)

    def test_cancelling_a_booking_does_not_revive_an_invalidated_vote(self):
        first = self.start_meeting()
        second = self.new_round()
        for ref in (first, second):
            for who in (self.a, self.b):
                self.in_team(who, "availability", **ref, slots=[1980, 2010, 2040])
        self.in_team(self.a, "vote", **second, slot=2010)
        self.in_team(self.a, "vote", **first, slot=1980)
        locked = self.in_team(self.b, "vote", **first, slot=1980)["meeting"]
        first["revision"] = locked["revision"]
        self.in_team(self.b, "cancel_meeting", **first)
        other = self.in_team(self.a, "meeting", task=second["task"], version=1)["meeting"]
        self.assertIn(2010, other["options"])
        self.assertEqual(other["votes"], {})
        self.in_team(self.a, "vote", 409, **second, slot=2010)
        second["revision"] = other["revision"]
        result = self.in_team(self.b, "vote", **second, slot=2010)["meeting"]
        self.assertIsNone(result["confirmed"])
        result = self.in_team(self.a, "vote", **second, slot=2010)["meeting"]
        self.assertEqual(result["confirmed"], 2010)

    def test_private_ratings_compatibility_and_vote_reset(self):
        ref = self.start_meeting()
        slots = [1980, 2040]
        scores = [dict(slot=t, score=s, energy=s, minutes=0) for t, s in zip(slots, (35, 90))]
        for bad in ([scores[0]], [scores[1]] * 2):
            self.in_team(self.a, "availability", 409, **ref, slots=slots, scores=bad)
        for bad in (dict(score=101), dict(minutes=-1), dict(title="私事")):
            self.in_team(self.a, "availability", 422, **ref, slots=[1980],
                         scores=[dict(scores[0], **bad)])
        self.in_team(self.a, "availability", **ref, slots=slots, scores=scores)
        legacy = self.in_team(self.b, "availability", **ref, slots=slots)["meeting"]
        self.assertEqual(legacy["options"], slots)
        self.assertEqual(legacy["ranking"], [])
        self.assertEqual(legacy["my_scores"], [])
        own = [dict(r, score=75, energy=80) for r in scores]
        view = self.in_team(self.b, "availability", **ref, slots=slots, scores=own)["meeting"]
        self.assertEqual(view["ranking"][0]["slot"], 2040)
        self.assertEqual(view["ranking"][0]["energy"], 85)
        self.assertEqual(view["my_scores"], own)
        self.assertNotIn(self.participants[0], json.dumps(view["ranking"]))
        ref["revision"] = view["revision"]
        self.in_team(self.b, "vote", **ref, slot=2040)
        scores[1]["minutes"] = 120
        updated = self.in_team(self.a, "availability", **ref, slots=slots, scores=scores)["meeting"]
        self.assertFalse(updated["votes"])
        self.assertEqual(updated["ranking"][0]["people"], 1)
        self.in_team(self.b, "vote", 409, **ref, slot=2040)

    def test_rank_avoids_repeated_moves_and_drops_cancelled_costs(self):
        first = self.start_meeting()
        def rated(who, ref, slots, costs):
            scores = [dict(slot=t, score=80, energy=75, minutes=c) for t,c in zip(slots,costs)]
            return self.in_team(who, "availability", **ref, slots=slots, scores=scores)["meeting"]
        rated(self.a, first, [1980], [90])
        rated(self.b, first, [1980], [0])
        self.in_team(self.b, "vote", **first, slot=1980)
        locked = self.in_team(self.a, "vote", **first, slot=1980)["meeting"]
        self.assertEqual(locked["my_minutes"], 90)
        self.assertNotIn("my_scores", locked)
        self.stop_server()
        self.start_server()
        second = self.new_round()
        rated(self.a, second, [2040, 2100], [30, 0])
        view = rated(self.b, second, [2040, 2100], [0, 30])
        self.assertEqual(view["ranking"][0]["slot"], 2100)
        self.assertEqual(view["ranking"][1]["fairness"], 9)
        first["revision"] = locked["revision"]
        self.in_team(self.a, "cancel_meeting", **first)
        view = self.in_team(self.a, "meeting", task=second["task"], version=1)["meeting"]
        self.assertEqual(view["ranking"][0]["slot"], 2040)
        self.assertEqual(view["ranking"][0]["fairness"], 0)

    def locked_meeting(self):
        ref = self.start_meeting()
        for who in (self.a, self.b):
            self.in_team(who, "availability", **ref, slots=[1980])
        for who in (self.a, self.b):
            final = self.in_team(who, "vote", **ref, slot=1980)["meeting"]
        return dict(ref, revision=final["revision"])

    def test_reschedule_preserves_original_until_consensus(self):
        ref = self.locked_meeting()
        request = dict(ref, begin=1980, until=2220, offset=0, reason="delay", delay=60)
        self.in_team(self.c, "reschedule", 403, **request)
        self.in_team(self.a, "reschedule", 422, **request, notification="private")
        moving = self.in_team(self.a, "reschedule", **request)["meeting"]
        self.in_team(self.b, "reschedule", 409, **request)
        self.in_team(self.b, "cancel_meeting", 409, **ref)
        self.assertEqual(moving["original"], 1980)
        self.assertIsNone(moving["confirmed"])
        self.assertEqual(self.post("teams", self.c, op="agenda")["agenda"], [])
        agenda = self.post("teams", self.b, op="agenda")["agenda"][0]
        self.assertEqual(agenda["reason"], "delay")
        self.assertEqual(agenda["confirmed"], 1980)
        self.assertNotIn("slots", agenda)
        ref["revision"] = moving["revision"]
        self.in_team(self.b, "availability", 409, **ref, slots=[2010])
        for who in (self.a, self.b):
            self.in_team(who, "availability", **ref, slots=[2040])
        self.in_team(self.a, "vote", **ref, slot=2040)
        other = self.new_round()
        for who in (self.a, self.b):
            poll = self.in_team(who, "availability", **other, slots=[1980, 2040])["meeting"]
        self.assertEqual(poll["options"], [2040])
        self.stop_server()
        self.start_server()
        changed = self.in_team(self.b, "vote", **ref, slot=2040)["meeting"]
        self.assertEqual(changed["confirmed"], 2040)
        self.assertEqual(changed["history"], [1980])
        self.assertNotIn("original", changed)
        poll = self.in_team(self.b, "meeting", task=other["task"], version=1)["meeting"]
        self.assertEqual(poll["options"], [1980])
        self.in_team(self.a, "vote", 409, **ref, slot=2040)

    def test_renaming_during_reschedule_preserves_the_original_booking(self):
        ref = self.locked_meeting()
        move = self.in_team(self.a, "reschedule", **ref, begin=1980, until=2220,
                            offset=0, reason="change")["meeting"]
        ref["revision"] = move["revision"]
        self.in_team(self.b, "availability", **ref, slots=[2040])
        self.in_team(self.a, "task_edit", task=ref["task"], version=1,
                     title="练习演讲", assignees=self.participants)
        view = self.in_team(self.b, "meeting", task=ref["task"], version=2)["meeting"]
        self.assertEqual(view["original"], 1980)
        self.assertFalse(view["responded"])
        ref.update(version=2, revision=view["revision"])
        restored = self.in_team(self.b, "cancel_meeting", **ref)["meeting"]
        self.assertEqual(restored["confirmed"], 1980)

    def test_decline_reschedule_and_deadline_change_keep_booking(self):
        ref = self.locked_meeting()
        move = self.in_team(self.a, "reschedule", **ref, begin=1980, until=2220,
                            offset=0, reason="conflict")["meeting"]
        ref["revision"] = move["revision"]
        self.in_team(self.a, "availability", 409, **ref, slots=[1980])
        self.in_team(self.a, "availability", **ref, slots=[2010])
        restored = self.in_team(self.b, "cancel_meeting", **ref)["meeting"]
        self.assertEqual(restored["confirmed"], 1980)
        self.assertEqual(restored["history"], [])
        ref["revision"] = restored["revision"]
        again = self.in_team(self.a, "reschedule", **ref, begin=1980, until=2220,
                             offset=0, reason="change")["meeting"]
        self.assertEqual(again["responded"], [])
        self.in_team(self.a, "task_edit", task=ref["task"], version=1, title="彩排",
                     due="1970-01-02", assignees=self.participants)
        after = self.in_team(self.b, "meeting", task=ref["task"], version=2)["meeting"]
        self.assertEqual(after["confirmed"], 1980)
        self.assertNotIn("reason", after)

    def test_expiry_and_rotation(self):
        code = self.post("invite", self.a)["code"]
        newer = self.post("invite", self.a)["code"]
        self.post("request", self.b, 410, code=code)
        self.now += TTL
        self.post("request", self.b, 410, code=newer)
        self.assertEqual(self.post("state", self.a)["ttl"], 0)

    def test_restart_and_identity_deletion(self):
        self.assertNotEqual(self.a["id"], self.b["id"])
        code = self.post("invite", self.a)["code"]
        outgoing = self.post("request", self.b, code=code)["links"][0]
        self.assertEqual(set(outgoing), {"id", "name", "peer", "status"})
        self.post("accept", self.a, id=outgoing["id"])
        self.stop_server()
        self.start_server()
        for owner in (self.a, self.b):
            self.assertEqual(self.post("state", owner)["links"][0]["status"], "connected")
        self.post("delete", self.a)
        self.post("state", self.a, 401)
        self.assertEqual(self.post("state", self.b)["links"], [])

    def test_validation_and_no_unauthenticated_access(self):
        self.post("register", expected=422, name=" ")
        self.post("register", expected=422, name="小明", itinerary=[])
        for action in ("state", "invite", "delete", "revoke"):
            self.post(action, expected=401)
        for _ in range(30):
            self.post("request", self.a, 410, code="A"*10)
        self.post("request", self.a, 429, code="A"*10)


if __name__ == "__main__":
    unittest.main()
